import SwiftUI
import AVKit

struct PlaybackDock: View {
    @ObservedObject private var dlna = CastingManager.shared
    @ObservedObject private var player = CastManager.shared
    @Binding var expanded: Bool
    let compact: Bool
    let limited: Bool
    @State private var scrubber = Scrubber()
    @GestureState private var touching = false
    @State private var fullScreen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var remote: Bool { dlna.isCasting }
    private var playing: Bool { remote ? dlna.isPlaying : player.running }
    private var busy: Bool { remote && dlna.busy }
    private var open: Bool { expanded && !limited }
    private var elapsed: Double { remote ? Double(dlna.position) : player.elapsed }
    private var shown: Double { scrubber.preview ?? elapsed }
    private var duration: Double { remote ? Double(dlna.duration) : player.total }
    private var seekable: Bool { remote ? dlna.canSeek : player.seekable }
    private var title: String { remote ? dlna.title : player.title }

    private var route: String {
        if remote { return "DLNA  ·  " + String((dlna.connectedDevice?.name ?? String(localized: "TV")).prefix(while: { $0 != "(" })) }
        if let name = player.airPlayOutput { return "AirPlay  ·  \(name)" }
        return player.externalPlayback ? "AirPlay" : String(localized: "Video player")
    }

    private var status: String {
        if remote {
            if let percent = dlna.preparation {
                return String(format: String(localized: "Preparing TV stream %d%%"), percent)
            }
            if dlna.reconnecting { return String(localized: "Reconnecting to TV") }
            if dlna.connectedDevice?.state == .connecting { return String(localized: "Connecting") }
            if dlna.connectedDevice?.state == .buffering || (playing && dlna.position == 0 && dlna.duration == 0) { return String(localized: "Loading") }
        } else if let issue = player.issue { return issue }
        else if player.waiting { return String(localized: "Buffering") }
        return playing ? String(localized: "Playing") : String(localized: "Paused")
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                if !remote, let av = player.player {
                    Button { fullScreen = true } label: {
                        HiddenPlayerView(player: av).allowsHitTesting(false)
                            .frame(width: compact ? 64 : 96, height: compact ? 40 : 54)
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                            .overlay(Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.caption.bold()).shadow(radius: 3))
                    }.buttonStyle(.plain).accessibilityLabel(String(localized: "Full screen"))
                } else if !compact {
                    Image(systemName: "tv.fill").font(.title3).foregroundStyle(LiquidTheme.accent)
                        .frame(width: 46, height: 46).panel()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline).lineLimit(1)
                    HStack(spacing: 6) {
                        Circle().fill(playing ? LiquidTheme.mint : LiquidTheme.accent).frame(width: 6, height: 6)
                        Text(route).lineLimit(1)
                        Text(status).lineLimit(1).layoutPriority(1)
                    }.font(.caption).foregroundStyle(LiquidTheme.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !open { playButton }
                if !remote && !compact { RoutePickerView().frame(width: 44, height: 44) }
                if !limited {
                    IconButton(open ? "chevron.down" : "chevron.up", open ? String(localized: "Collapse controls") : String(localized: "Expand controls")) {
                        expanded.toggle()
                    }
                }
            }
            if open {
                HStack(spacing: 10) {
                    Text(remote && !dlna.hasPosition ? "--:--" : clock(shown))
                    Slider(value: Binding(get: {
                        min(shown, max(1, duration))
                    }, set: { scrubber.move(to: $0) }), in: 0...max(1, duration))
                    // Slider's own end event is unreliable: iOS 27 sends it with
                    // every movement, and iOS 26 never does for a drag that begins
                    // beside the thumb. So the drag ends here, once the finger is
                    // gone and the thumb has come to rest.
                    .simultaneousGesture(DragGesture(minimumDistance: 0).updating($touching) { _, state, _ in state = true })
                    .task(id: [scrubber.preview, touching ? 1 : 0]) {
                        guard scrubber.preview != nil, !touching else { return }
                        try? await Task.sleep(for: .milliseconds(300))
                        if !Task.isCancelled { release() }
                    }
                    .disabled(!seekable).accessibilityLabel(String(localized: "Playback position"))
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: skip(15)
                        case .decrement: skip(-15)
                        @unknown default: break
                        }
                    }
                    .accessibilityValue(clock(shown))
                    Text(duration > 0 ? clock(duration) : "--:--")
                }.font(.caption.monospacedDigit()).foregroundStyle(LiquidTheme.muted)
                HStack(spacing: compact ? 10 : 22) {
                    IconButton("stop.fill", String(localized: "Stop playback")) {
                        if remote { dlna.stop() } else { player.stopCasting() }
                    }
                    IconButton("gobackward.15", String(localized: "Back 15 seconds")) { skip(-15) }.disabled(!seekable)
                    playButton
                    IconButton("goforward.15", String(localized: "Forward 15 seconds")) { skip(15) }.disabled(!seekable)
                    if remote {
                        IconButton("tv.slash", String(localized: "Stop and disconnect TV")) { dlna.disconnect() }
                    } else if compact {
                        RoutePickerView().frame(width: 44, height: 44)
                    } else {
                        IconButton("arrow.up.left.and.arrow.down.right", String(localized: "Full screen")) { fullScreen = true }
                    }
                }.font(.title3)
            }
        }
        .padding(.horizontal, compact ? 14 : 26).padding(.vertical, open ? 12 : 7)
        .background(LiquidTheme.surface)
        .overlay(alignment: .top) { Divider() }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: open)
        .onChange(of: title) { _, _ in scrubber.cancel() }
        .fullScreenCover(isPresented: $fullScreen) {
            if let av = player.player {
                ZStack(alignment: .topTrailing) {
                    Color.black.ignoresSafeArea()
                    VideoPlayer(player: av)
                    IconButton("xmark.circle.fill", String(localized: "Exit full screen")) { fullScreen = false }.padding()
                }.preferredColorScheme(.dark)
            }
        }
    }

    private var playButton: some View {
        Button {
            if remote { playing ? dlna.pause() : dlna.play() }
            else if playing { player.player?.pause() }
            else {
                if duration > 0 && elapsed >= duration - 0.1 { seek(0) }
                player.player?.play()
            }
            if !remote { player.updatePlaybackState() }
        } label: {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .foregroundStyle(LiquidTheme.background).frame(width: 44, height: 44)
                .background(LiquidTheme.accent, in: Circle())
        }
        .buttonStyle(.plain).disabled(busy)
        .accessibilityLabel(playing ? String(localized: "Pause") : String(localized: "Play"))
    }

    private func clock(_ value: Double) -> String {
        let seconds = Int(value)
        let formatted = DLNACommand.clock(seconds)
        return seconds < 3600 ? String(formatted.dropFirst(3)) : formatted
    }

    private func release() {
        if let target = scrubber.finish() { seek(target) }
    }

    private func skip(_ seconds: Double) {
        if remote { dlna.skip(Int(seconds)) } else { seek(elapsed + seconds) }
    }

    private func seek(_ target: Double) {
        let time = min(duration, max(0, target))
        if remote { dlna.seek(Int(time)) }
        else { player.player?.seek(to: CMTime(seconds: time, preferredTimescale: 600)) }
    }
}
