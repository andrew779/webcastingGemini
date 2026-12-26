import Foundation
import Combine

final class CastingManager: ObservableObject {
    static let shared = CastingManager(background: systemBackgroundRun())
    @Published private(set) var discoveredDevices: [CastDevice] = []
    @Published private(set) var connectedDevice: CastDevice?
    @Published private(set) var discoveryError: String?
    /// A device answered the search and is being checked for a player.
    @Published private(set) var examining = false
    @Published private(set) var title = ""
    @Published private(set) var position = 0
    @Published private(set) var duration = 0
    @Published private(set) var hasPosition = false
    @Published private(set) var seekAllowed = true
    @Published private(set) var busy = false
    @Published private(set) var preparation: Int?
    /// The TV stopped answering, but it may still be playing.
    @Published private(set) var reconnecting = false
    /// The TV reads through this device, so a locked screen would cut it off.
    @Published private(set) var keepsAwake = false
    private var relaying = false
    private var compatibilityIssue: String?
    private var streamURL: URL?
    private var seekURL: URL?
    private var streamOffset = 0
    private var streamDuration = 0
    /// Where a new video should begin, until the TV has been told.
    private var startPosition: Int?
    /// Where a jump in a relayed episode should land, until that was checked.
    private var landing: Int?
    /// Where the viewer wants to be, until the TV can be told. Shown at once.
    private var wanted: Int?
    private var dispatch: Task<Void,Never>?
    /// The target of the last jump, and for how many more reports of the TV other
    /// positions are ignored: it can name the old one, or a wrong one, at first.
    private var arriving: (target: Int, reports: Int)?
    /// The TV has reported its state since the last command.
    private var confirmed = false
    /// The TV has moved within a relayed episode by itself.
    private var seeksNatively = false
    /// The TV was seen playing on, so a position that stands still is a fault.
    private var hasAdvanced = false
    @Published var useRelay: Bool { didSet { defaults.set(useRelay, forKey: Self.relayKey) } }
    private static let relayKey = "playback.useRelay"
    /// What the TV was told to load through the relay.
    private var relayed: (url: URL, command: DLNACommand)?
    private var inBackground = false
    private var progress = CastProgress()
    /// When the TV was last asked for its state. The app does so every second,
    /// unless it is suspended.
    private var polled: ContinuousClock.Instant?
    /// Set from leaving the app until the TV is known to read again. Without a
    /// background run, iOS suspends the relay within seconds. The TV then plays on
    /// from its buffer, pauses by itself and does not reconnect when the app is back.
    private var absence: (playing: Bool, position: Int, left: Date, returned: ContinuousClock.Instant?)?
    @Published var error: String?

    var isCasting: Bool { connectedDevice.map { $0.state != .connected } ?? false }
    var isPlaying: Bool { connectedDevice?.state == .playing }
    var canSeek: Bool { seekAllowed && hasPosition && duration > 0 }
    private let service: DLNAService
    private let relay: VideoProxyServer
    private let defaults: UserDefaults
    private let background: BackgroundRun?
    private let pollInterval: Duration
    private var poll: Task<Void,Never>?
    private var operation: Task<Void,Never>?
    private var revision = UUID()

    init(service: DLNAService = .shared, relay: VideoProxyServer = .shared, defaults: UserDefaults = .standard, background: BackgroundRun? = nil, pollInterval: Duration = .seconds(1)) {
        self.service = service
        self.relay = relay
        self.defaults = defaults
        self.background = background
        self.pollInterval = pollInterval
        useRelay = defaults.bool(forKey: Self.relayKey)
        service.$discoveredDevices.assign(to: &$discoveredDevices)
        service.$discoveryError.assign(to: &$discoveryError)
        service.$examining.assign(to: &$examining)
        background?.onEnd = { [weak self] in self?.backgroundRunEnded() }
    }

    func startScanning() { service.startDiscovery() }
    func stopScanning() { service.stopDiscovery() }

    func connect(to device: CastDevice) {
        guard !isCasting, !busy else { return }
        invalidate()
        service.remember(device)
        connectedDevice = device
        connectedDevice?.state = .connected
        error = nil
        // A renderer can keep playing after the sender exits. Selecting it
        // should restore controls without replacing or restarting the stream.
        let token = revision
        operation = Task {
            guard !Task.isCancelled, let info = try? await service.send(.transport, to: device),
                  revision == token, !Task.isCancelled else { return }
            switch info["CurrentTransportState"] {
            case "PLAYING": connectedDevice?.state = .playing
            case "PAUSED_PLAYBACK": connectedDevice?.state = .paused
            case "TRANSITIONING", "LG_TRANSITIONING": connectedDevice?.state = .buffering
            default: return
            }
            title = String(localized: "Playing on TV")
            watch(device, token: token)
        }
    }

    private func invalidate() {
        preparation = nil
        revision = UUID()
        poll?.cancel()
        operation?.cancel()
        busy = false
    }

    private func forgetJump() {
        dispatch?.cancel()
        wanted = nil
        arriving = nil
    }

    private func reset() {
        invalidate()
        forgetJump()
        background?.finish(success: error == nil)
        if let streamURL { relay.removeStream(streamURL) }
        if let seekURL { relay.removeStream(seekURL) }
        seekURL = nil
        streamOffset = 0
        streamDuration = 0
        startPosition = nil
        landing = nil
        seeksNatively = false
        hasAdvanced = false
        streamURL = nil
        relayed = nil
        absence = nil
        reconnecting = false
        relaying = false
        keepsAwake = false
        compatibilityIssue = nil
        connectedDevice?.state = .connected
        position = 0
        duration = 0
        hasPosition = false
        seekAllowed = true
        title = ""
    }

    func disconnect() {
        guard isCasting else { reset(); connectedDevice = nil; return }
        perform(.stop, disconnect: true)
    }

    func cast(_ video: DetectedVideo, relay viaRelay: Bool = false) {
        guard connectedDevice != nil, !busy else { return }
        let replacing = isCasting
        CastManager.shared.stopCasting()
        reset()
        title = video.displayTitle
        if video.startTime >= 1 { startPosition = Int(video.startTime) }
        connectedDevice?.state = .connecting
        if viaRelay { keepRunning() }
        let mime = video.quality == "HLS" ? "application/vnd.apple.mpegurl" : (video.quality == "MP4" ? "video/mp4" : nil)
        let length = video.metadata?.duration.flatMap { (0..<8640000).contains($0) ? Int($0) : nil }
        perform(.load(video.url, title: title, mime: mime, duration: length), replacing: replacing, relayVideo: viaRelay ? video : nil)
    }

    /// Asks iOS to let the relay go on once the app has left the screen.
    private func keepRunning() {
        guard let background, !inBackground, !background.isActive else { return }
        progress = CastProgress()
        background.start(title: title, detail: runDetail)
    }

    private var runDetail: String {
        let name = connectedDevice?.name ?? ""
        switch connectedDevice?.state {
        case .playing: return String(format: String(localized: "Playing on %@"), name)
        case .paused: return String(format: String(localized: "Paused on %@"), name)
        default: return String(format: String(localized: "Connecting to %@"), name)
        }
    }

    /// From here on, it is as if the app had been left without a background run.
    private func backgroundRunEnded() {
        guard inBackground, relaying, isCasting else { return }
        absence = (connectedDevice?.state != .paused, position, .now, nil)
    }

    func appLeft(at time: Date = .now) {
        inBackground = true
        guard relaying, isCasting else { return }
        absence = (connectedDevice?.state != .paused || absence?.playing == true, position, time, nil)
    }

    /// Also called when the app was only covered briefly, as by Control Center.
    func appReturned(at time: ContinuousClock.Instant = .now) {
        guard inBackground else { return }
        inBackground = false
        // The relay was never interrupted. Some devices suspend a locked app even
        // during a background run, but then the TV was not asked for a while.
        if background?.isActive == true, let polled, time - polled < .seconds(15) {
            absence = nil
            return
        }
        relay.restart()
        guard let left = absence?.left else { return }
        absence?.returned = .now
        // Nobody expects the TV to start by itself after such a long time.
        if left.timeIntervalSinceNow < -1800 { absence?.playing = false }
        if absence?.playing == true { keepRunning() }
    }

    /// The TV paused or gave up and has no way to go on reading.
    private var cutOff: Bool {
        guard absence?.returned != nil, connectedDevice?.state == .paused, let relayed else { return false }
        return !relay.isServing(relayed.url)
    }

    func play() {
        absence?.playing = true
        if relaying { keepRunning() }
        if !busy, cutOff, reopen(at: position, paused: false) { return }
        perform(.play)
    }
    func pause() {
        absence?.playing = false
        perform(.pause)
    }
    func stop() { perform(.stop) }
    func seek(_ seconds: Int) {
        guard canSeek else { return }
        aim(at: seconds)
        if ready { sendJump() } else { dispatchJump() }
    }

    /// Moves on from where the viewer already asked to be. Every jump makes the TV
    /// load again, so presses in quick succession become a single one.
    func skip(_ seconds: Int) {
        guard canSeek else { return }
        aim(at: position + seconds)
        dispatchJump(after: pollInterval * 0.4)
    }

    private func aim(at seconds: Int) {
        let target = min(duration, max(0, seconds))
        wanted = target
        position = target
        startPosition = nil
        landing = nil
    }

    /// An LG refuses to seek while it is still loading after the last jump.
    private var ready: Bool { !busy && confirmed && (isPlaying || connectedDevice?.state == .paused) }

    private func dispatchJump(after delay: Duration = .zero) {
        dispatch?.cancel()
        dispatch = Task {
            try? await Task.sleep(for: delay)
            // Up to 15 seconds, not counting the time a command takes.
            var patience = 150
            while !Task.isCancelled, busy || (!ready && patience > 0) {
                if !busy { patience -= 1 }
                try? await Task.sleep(for: pollInterval / 10)
            }
            if !Task.isCancelled { sendJump() }
        }
    }

    private func sendJump() {
        guard let target = wanted else { return }
        wanted = nil
        if seekURL != nil || cutOff, reopen(at: target) { return }
        arriving = (target, 4)
        perform(.seek(target))
    }

    /// Loads a relayed video again to continue at `target`. A TV that cannot seek
    /// gets only the rest of the episode as a new stream: the app keeps the full
    /// timeline, but the TV shows just the remaining part.
    private func reopen(at target: Int, paused: Bool? = nil) -> Bool {
        let paused = paused ?? (connectedDevice?.state == .paused)
        landing = nil
        if let relayed, seekURL == nil, seeksNatively || absence != nil {
            forgetJump()
            startPosition = target
            position = target
            connectedDevice?.state = .connecting
            perform(relayed.command, replacing: true, pauseAfterLoad: paused)
            return true
        }
        guard let streamURL, let (url, offset, remaining) = relay.restartStream(streamURL, at: target) else { return false }
        forgetJump()
        if let seekURL { relay.removeStream(seekURL) }
        seekURL = url
        streamOffset = offset
        position = offset
        connectedDevice?.state = .connecting
        perform(.load(url, title: title, mime: "video/mp2t", duration: remaining), replacing: true, pauseAfterLoad: paused)
        return true
    }

    private static let seekUnsupported = ["401", "710", "731"]

    /// LG webOS can answer 501, 701 or 710 while it is still changing state,
    /// although it goes on to play. Giving up would take the stream away from it.
    private func send(_ command: DLNACommand, to device: CastDevice, token: UUID) async throws {
        let codes: Set<String>
        switch command {
        case _ where streamURL != nil: codes = ["501", "701", "710"]
        case .seek, .pause: codes = ["501", "701"]
        default: codes = []
        }
        var retries = 3
        while true {
            do { try await service.send(command, to: device); return }
            catch DLNAError.fault(let code) where retries > 0 && codes.contains(code) {
                retries -= 1
                try? await Task.sleep(for: pollInterval)
                guard revision == token else { return }
            }
        }
    }

    private func jump(to target: Int, on device: CastDevice, token: UUID) async throws {
        if connectedDevice?.state == .paused {
            do { try await service.send(.seek(target), to: device) }
            catch DLNAError.fault(let code) where !Self.seekUnsupported.contains(code) {
                // LG webOS refuses to seek while paused, so resume just long
                // enough to move.
                guard revision == token else { return }
                try await send(.play, to: device, token: token)
                guard revision == token else { return }
                var failure: Error?
                do { try await send(.seek(target), to: device, token: token) } catch { failure = error }
                guard revision == token else { return }
                try await send(.pause, to: device, token: token)
                if let failure { throw failure }
            }
        } else {
            try await send(.seek(target), to: device, token: token)
        }
        guard revision == token, streamURL != nil else { return }
        seeksNatively = true
        landing = target
    }

    private func explained(_ message: String) -> String {
        guard let compatibilityIssue else { return message }
        return message + "\n" + String(format: String(localized: "LG compatibility mode could not start: %@."), compatibilityIssue)
    }

    private func perform(_ command: DLNACommand, disconnect: Bool = false, replacing: Bool = false, relayVideo: DetectedVideo? = nil, pauseAfterLoad: Bool = false) {
        guard let device = connectedDevice else { return }
        if busy, command.name != "Stop" { return }
        if command.name == "Stop" { forgetJump() }
        invalidate()
        confirmed = false
        let token = revision
        busy = true
        error = nil
        if case .load = command { absence = nil }
        operation = Task {
            var outgoing = command
            var relayURL: URL?
            if let video = relayVideo, case .load(_, let title, let mime, let length) = command {
                do {
                    let url = try await relay.proxiedURL(for: video, receiver: device.host)
                    guard revision == token else { return }
                    relayURL = url
                    relaying = true
                    keepsAwake = true
                    outgoing = .load(url, title: title, mime: mime, duration: length)
                    // LG webOS can accept SetAVTransportURI but reject the playlist
                    // on Play before requesting even one MPEG-TS segment.
                    if url.pathExtension == "m3u8", device.modelName.uppercased().hasPrefix("LG ") || device.name.uppercased().contains("LG WEBOS") {
                        preparation = 0
                        var stream: (URL, Int)?
                        do {
                            stream = try await relay.transportURL(for: url) { [weak self] percent in
                                guard let self, self.revision == token else { return }
                                self.preparation = percent
                            }
                        } catch {
                            // Still offer the playlist, since other LG models may accept it.
                            if revision == token { compatibilityIssue = TransportStream.Failure(error).reason }
                        }
                        guard revision == token else {
                            if let stream { relay.removeStream(stream.0) }
                            return
                        }
                        preparation = nil
                        if let (local, seconds) = stream {
                            streamDuration = seconds
                            streamURL = local
                            relayURL = local
                            outgoing = .load(local, title: title, mime: "video/mp2t", duration: seconds)
                        }
                    }
                    relayed = relayURL.map { ($0, outgoing) }
                } catch {
                    guard revision == token else { return }
                    self.error = String(localized: "Relay unavailable. Check Wi-Fi or turn off relay.")
                    reset()
                    return
                }
            }
            do {
                if relayVideo == nil, relaying, case .load(let url, let title, let mime, let length) = command {
                    let current = try await relay.address(of: url, receiver: device.host)
                    guard revision == token else { return }
                    relayURL = current
                    outgoing = .load(current, title: title, mime: mime, duration: length)
                }
                if replacing {
                    _ = try? await service.send(.stop, to: device)
                    guard revision == token else { return }
                }
                if case .seek(let target) = command {
                    try await jump(to: target, on: device, token: token)
                    guard revision == token else { return }
                } else {
                    try await send(outgoing, to: device, token: token)
                }
                guard revision == token else { return }
                if case .stop = command {
                    reset()
                    if disconnect { connectedDevice = nil }
                    return
                }
                if case .load = command {
                    hasAdvanced = false
                    outgoing = .play
                    try await send(outgoing, to: device, token: token)
                    guard revision == token else { return }
                    connectedDevice?.state = .buffering
                    if pauseAfterLoad {
                        outgoing = .pause
                        do { try await send(.pause, to: device, token: token) }
                        catch {
                            guard revision == token else { return }
                            self.error = error.localizedDescription
                        }
                        guard revision == token else { return }
                    }
                }
            } catch {
                guard revision == token else { return }
                self.error = error.localizedDescription
                arriving = nil
                if case .load = command {
                    if (error as? URLError)?.code == .timedOut {
                        if case .play = outgoing {
                            self.error = String(localized: "The TV timed out starting playback. Keep the app open and try again.")
                        } else {
                            self.error = String(localized: "The TV timed out loading the video address. Check Wi-Fi and try again.")
                        }
                    } else if case DLNAError.fault("501") = error, let relayURL {
                        if relayURL.pathExtension == "m3u8" {
                            self.error = String(localized: "TV rejected the HLS playlist (501). Try a different source or AirPlay.")
                        } else {
                            self.error = String(format: String(localized: "TV could not complete %@ (501). Try another source or AirPlay."), outgoing.name)
                        }
                    } else if case DLNAError.fault("716") = error, let relayURL {
                        switch relay.status(for: relayURL) {
                        case .waiting:
                            self.error = String(localized: "No request reached the relay (716). Check Wi-Fi and keep this app open.")
                        case .http(let status):
                            self.error = String(format: String(localized: "Video source returned HTTP %d (716). Reload the page and play the episode again."), status)
                        case .failed:
                            self.error = String(localized: "Relay could not read the video (716). Reload the page or try another source.")
                        case .requested:
                            self.error = String(localized: "TV contacted the relay but playback did not start (716). Try another source or AirPlay.")
                        case .sent:
                            self.error = String(localized: "Relay sent data but the TV could not play it (716). Try MP4 or AirPlay.")
                        }
                    } else if case DLNAError.fault("716") = error {
                        self.error = String(localized: "The TV couldn’t fetch this video (716). Enable relay in Playback settings and try again.")
                    }
                    self.error = self.error.map(explained)
                    reset()
                    return
                }
                if case .seek(let target) = command, case DLNAError.fault(let code) = error {
                    if streamURL != nil {
                        self.error = nil
                        busy = false
                        if reopen(at: wanted ?? target) { return }
                    }
                    if Self.seekUnsupported.contains(code) { seekAllowed = false }
                }
                if disconnect { reset(); connectedDevice = nil; return }
            }
            busy = false
            watch(device, token: token)
        }
    }

    private func watch(_ device: CastDevice, token: UUID) {
        poll = Task { [weak self, service] in
            var attempts = 0
            var failures = 0
            var stops = 0
            var settled = 0
            var still = 0
            var previous: Int?
            var responded = false
            var counted: ContinuousClock.Instant?
            while !Task.isCancelled {
                guard let self, revision == token else { return }
                polled = .now
                // Around a jump the TV is asked more often. The counters below
                // stand for seconds, so they skip the additional rounds.
                let counts = counted.map { $0.duration(to: .now) >= self.pollInterval * 0.9 } ?? true
                if counts { counted = .now }
                let step = counts ? 1 : 0
                var unloaded = false
                do {
                    let info = try await service.send(.transport, to: device)
                    guard revision == token else { return }
                    switch info["CurrentTransportState"] {
                    case "PLAYING": connectedDevice?.state = .playing
                    case "PAUSED_PLAYBACK": connectedDevice?.state = .paused
                    case "STOPPED","NO_MEDIA_PRESENT":
                        // Without the relay, an LG unloads the video after some
                        // minutes. Keep the episode ready, but leave it to the
                        // viewer to start it: the TV may be in other use by now.
                        if let left = absence?.position, background?.isActive != true, connectedDevice?.state != .buffering, position < duration - 10 {
                            unloaded = true
                            // It may have reported 0 already while it was stopping.
                            position = max(position, left)
                            absence?.playing = false
                            connectedDevice?.state = .paused
                            break
                        }
                        // Some TVs report STOPPED until the first data arrives.
                        // Give up sooner once the TV has begun loading.
                        stops += step
                        if connectedDevice?.state != .buffering || stops >= (responded ? 3 : 15) {
                            if connectedDevice?.state == .buffering {
                                error = explained(String(localized: "Your TV can’t play this video. Try another source."))
                            }
                            reset()
                            return
                        }
                    case "TRANSITIONING", "LG_TRANSITIONING":
                        connectedDevice?.state = .buffering
                        responded = true
                        stops = 0
                        still += step
                    default: throw DLNAError.invalidResponse
                    }
                    failures = 0
                    confirmed = true
                    reconnecting = false
                    keepsAwake = relaying && !unloaded
                    if !unloaded, isPlaying || connectedDevice?.state == .paused {
                        let values = try? await service.send(.position, to: device)
                        guard revision == token else { return }
                        let elapsed = DLNACommand.seconds(values?["RelTime"])
                        if let elapsed, let previous, isPlaying, (1...2).contains(elapsed - previous) { hasAdvanced = true }
                        still = isPlaying && elapsed != nil && elapsed == previous ? still + step : 0
                        previous = elapsed
                        hasPosition = elapsed != nil
                        let reported = streamOffset + (elapsed ?? 0)
                        if let (target, reports) = arriving, wanted == nil {
                            if abs(reported - target) <= 6 { position = reported }
                            arriving = reports > step ? (target, reports - step) : nil
                        } else if wanted == nil { position = reported }
                        duration = streamDuration > 0 ? streamDuration : (DLNACommand.seconds(values?["TrackDuration"]) ?? 0)
                        if counts, attempts % 10 == 0, let actions = try? await service.send(.actions, to: device)["Actions"],
                           revision == token, !actions.isEmpty {
                            seekAllowed = streamURL != nil || actions.uppercased().split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == "SEEK" }
                        }
                        // LG webOS guesses the byte position of a distant jump
                        // and can land 37 s away. From nearby it is accurate,
                        // so repeat the jump once, after its position settled.
                        settled = isPlaying ? settled + step : 0
                        if settled >= 2, let target = landing {
                            landing = nil
                            if abs(reported - target) > 6 {
                                let moved = (try? await service.send(.seek(target), to: device)) != nil
                                guard revision == token else { return }
                                if moved { arriving = (target, 4) }
                            }
                        }
                        // TVs only accept Seek once playback has begun. If this
                        // one refuses, the video simply plays from the start.
                        if isPlaying || (streamURL != nil && connectedDevice?.state == .paused), duration > 0, let start = startPosition {
                            startPosition = nil
                            if seekAllowed, start < duration {
                                var moved = true
                                do { try await jump(to: start, on: device, token: token) } catch { moved = false }
                                guard revision == token else { return }
                                if moved {
                                    if wanted == nil { position = start }
                                    arriving = (start, 4)
                                    settled = 0
                                }
                                else {
                                    seeksNatively = false
                                    if reopen(at: start) { return }
                                }
                            }
                        }
                    }
                    if relaying, !unloaded {
                        if isPlaying { progress.play(to: position, of: duration) }
                        background?.update(progress: progress.value, detail: runDetail)
                    }
                    // An LG can stop reading and moving although it reports PLAYING.
                    // Only loading the video again helps, so continue from there.
                    if still >= 12, hasAdvanced, position < duration - 10, reopen(at: position) { return }
                    if let returned = absence?.returned, let url = relayed?.url {
                        // Data can still seem to go out right after returning, so
                        // only later data proves that the TV is reading.
                        if relay.hasSent(url, since: returned + pollInterval * 5) { absence = nil }
                        else if absence?.playing == true, cutOff, hasPosition, position < duration - 10,
                                reopen(at: position, paused: false) { return }
                    }
                } catch {
                    guard revision == token else { return }
                    failures += step
                    // Keep the session and its relayed stream: the TV can go on
                    // reading while its control service is briefly silent.
                    if failures >= 3 { reconnecting = true }
                    if failures >= 20 {
                        keepsAwake = false
                        background?.finish(success: false)
                    }
                }
                attempts += step
                try? await Task.sleep(for: wanted != nil || arriving != nil ? pollInterval / 4 : pollInterval)
            }
        }
    }
}
