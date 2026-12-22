import Foundation
import Combine

final class CastingManager: ObservableObject {
    static let shared = CastingManager()
    @Published private(set) var discoveredDevices: [CastDevice] = []
    @Published private(set) var connectedDevice: CastDevice?
    @Published private(set) var discoveryError: String?
    @Published private(set) var title = ""
    @Published private(set) var position = 0
    @Published private(set) var duration = 0
    @Published private(set) var hasPosition = false
    @Published private(set) var seekAllowed = true
    @Published private(set) var busy = false
    @Published private(set) var preparation: Int?
    private var streamURL: URL?
    private var seekURL: URL?
    private var streamOffset = 0
    private var streamDuration = 0
    @Published var useRelay = false
    @Published var error: String?

    var isCasting: Bool { connectedDevice.map { $0.state != .connected } ?? false }
    var isPlaying: Bool { connectedDevice?.state == .playing }
    var canSeek: Bool { seekAllowed && hasPosition && duration > 0 && !busy }
    private let service: DLNAService
    private var poll: Task<Void,Never>?
    private var operation: Task<Void,Never>?
    private var revision = UUID()

    init(service: DLNAService = .shared) {
        self.service = service
        service.$discoveredDevices.assign(to: &$discoveredDevices)
        service.$discoveryError.assign(to: &$discoveryError)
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
            case "TRANSITIONING": connectedDevice?.state = .buffering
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

    private func reset() {
        invalidate()
        if let streamURL { VideoProxyServer.shared.removeStream(streamURL) }
        if let seekURL { VideoProxyServer.shared.removeStream(seekURL) }
        seekURL = nil
        streamOffset = 0
        streamDuration = 0
        streamURL = nil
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

    func cast(_ video: DetectedVideo, relay: Bool = false) {
        guard connectedDevice != nil, !busy else { return }
        let replacing = isCasting
        CastManager.shared.stopCasting()
        reset()
        title = video.displayTitle
        connectedDevice?.state = .connecting
        let mime = video.quality == "HLS" ? "application/vnd.apple.mpegurl" : (video.quality == "MP4" ? "video/mp4" : nil)
        let length = video.metadata?.duration.flatMap { (0..<8640000).contains($0) ? Int($0) : nil }
        perform(.load(video.url, title: title, mime: mime, duration: length), replacing: replacing, relayVideo: relay ? video : nil)
    }

    func play() { perform(.play) }
    func pause() { perform(.pause) }
    func stop() { perform(.stop) }
    func seek(_ seconds: Int) {
        guard canSeek else { return }
        let target = min(duration, max(0, seconds))
        // Some webOS renderers advertise Seek but reject REL_TIME on raw TS.
        // Reopen at a segment boundary and keep the UI on the full timeline.
        if let streamURL, let (url, offset, remaining) = VideoProxyServer.shared.restartStream(streamURL, at: target) {
            let paused = connectedDevice?.state == .paused
            if let seekURL { VideoProxyServer.shared.removeStream(seekURL) }
            seekURL = url
            streamOffset = offset
            position = offset
            connectedDevice?.state = .connecting
            perform(.load(url, title: title, mime: "video/mp2t", duration: remaining), replacing: true, pauseAfterLoad: paused)
        } else {
            perform(.seek(target))
        }
    }

    private func perform(_ command: DLNACommand, disconnect: Bool = false, replacing: Bool = false, relayVideo: DetectedVideo? = nil, pauseAfterLoad: Bool = false) {
        guard let device = connectedDevice else { return }
        if busy, command.name != "Stop" { return }
        invalidate()
        let token = revision
        busy = true
        error = nil
        operation = Task {
            var outgoing = command
            var relayURL: URL? = seekURL
            if let video = relayVideo, case .load(_, let title, let mime, let length) = command {
                do {
                    let url = try await VideoProxyServer.shared.proxiedURL(for: video, receiver: device.host)
                    guard revision == token else { return }
                    relayURL = url
                    outgoing = .load(url, title: title, mime: mime, duration: length)
                    // LG webOS can accept SetAVTransportURI but reject the playlist
                    // on Play before requesting even one MPEG-TS segment.
                    if url.pathExtension == "m3u8", device.modelName.uppercased().hasPrefix("LG ") || device.name.uppercased().contains("LG WEBOS") {
                        preparation = 0
                        let stream = try? await VideoProxyServer.shared.transportURL(for: url) { [weak self] percent in
                            guard let self, self.revision == token else { return }
                            self.preparation = percent
                        }
                        guard revision == token else {
                            if let stream { VideoProxyServer.shared.removeStream(stream.0) }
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
                } catch {
                    guard revision == token else { return }
                    self.error = String(localized: "Relay unavailable. Check Wi-Fi or turn off relay.")
                    reset()
                    return
                }
            }
            do {
                if replacing {
                    _ = try? await service.send(.stop, to: device)
                    guard revision == token else { return }
                }
                try await service.send(outgoing, to: device)
                guard revision == token else { return }
                if case .stop = command {
                    reset()
                    if disconnect { connectedDevice = nil }
                    return
                }
                if case .load = command {
                    outgoing = .play
                    try await service.send(outgoing, to: device)
                    guard revision == token else { return }
                    connectedDevice?.state = .buffering
                    if pauseAfterLoad {
                        outgoing = .pause
                        do { try await service.send(.pause, to: device) }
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
                        switch VideoProxyServer.shared.status(for: relayURL) {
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
                    reset()
                    return
                }
                if case .seek = command, case DLNAError.fault(let code) = error,
                   ["401","710","731"].contains(code) { seekAllowed = false }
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
            while !Task.isCancelled {
                guard let self, revision == token else { return }
                do {
                    let info = try await service.send(.transport, to: device)
                    guard revision == token else { return }
                    switch info["CurrentTransportState"] {
                    case "PLAYING": connectedDevice?.state = .playing
                    case "PAUSED_PLAYBACK": connectedDevice?.state = .paused
                    case "STOPPED","NO_MEDIA_PRESENT":
                        if connectedDevice?.state != .buffering || attempts >= 3 {
                            if connectedDevice?.state == .buffering { error = String(localized: "Your TV can’t play this video. Try another source.") }
                            reset()
                            return
                        }
                    case "TRANSITIONING": connectedDevice?.state = .buffering
                    default: throw DLNAError.invalidResponse
                    }
                    failures = 0
                    if isPlaying || connectedDevice?.state == .paused {
                        let values = try? await service.send(.position, to: device)
                        guard revision == token else { return }
                        let elapsed = DLNACommand.seconds(values?["RelTime"])
                        hasPosition = elapsed != nil
                        position = streamOffset + (elapsed ?? 0)
                        duration = streamDuration > 0 ? streamDuration : (DLNACommand.seconds(values?["TrackDuration"]) ?? 0)
                        if attempts % 10 == 0, let actions = try? await service.send(.actions, to: device)["Actions"],
                           revision == token, !actions.isEmpty {
                            seekAllowed = streamURL != nil || actions.uppercased().split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == "SEEK" }
                        }
                    }
                } catch {
                    guard revision == token else { return }
                    failures += 1
                    if failures >= 3 {
                        self.error = String(localized: "Connection lost. Your TV may still be playing.")
                        reset()
                        return
                    }
                }
                attempts += 1
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}
