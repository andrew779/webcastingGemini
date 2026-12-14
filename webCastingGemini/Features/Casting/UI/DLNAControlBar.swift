import SwiftUI

struct DLNAControlBar: View {
    @ObservedObject var manager = CastingManager.shared
    @State private var preview: Double?

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                VStack(alignment: .leading) {
                    Text("DLNA · " + (manager.connectedDevice?.name ?? "TV")).font(.caption)
                    Text(manager.title).lineLimit(1)
                }
                Spacer()
                if manager.busy || manager.connectedDevice?.state == .buffering { ProgressView() }
                Button(action: manager.disconnect) { Image(systemName: "xmark.circle.fill") }
                    .accessibilityLabel("Stop and disconnect")
            }
            HStack {
                Text(manager.hasPosition ? DLNACommand.clock(Int(preview ?? Double(manager.position))) : "--:--")
                Slider(value: Binding(get: { preview ?? Double(min(manager.position, manager.duration)) },
                                      set: { preview = $0 }), in: 0...Double(max(1, manager.duration))) { editing in
                    if !editing, let target = preview {
                        manager.seek(Int(target))
                        preview = nil
                    }
                }
                .disabled(!manager.canSeek)
                Text(manager.duration > 0 ? DLNACommand.clock(manager.duration) : "--:--")
            }.font(.caption.monospacedDigit())
            HStack(spacing: 24) {
                Button(action: manager.stop) { Image(systemName: "stop.fill") }
                Button { manager.seek(manager.position - 15) } label: { Image(systemName: "gobackward.15") }
                    .disabled(!manager.canSeek)
                Button { manager.isPlaying ? manager.pause() : manager.play() } label: {
                    Image(systemName: manager.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.largeTitle)
                }.disabled(manager.busy)
                Button { manager.seek(manager.position + 15) } label: { Image(systemName: "goforward.15") }
                    .disabled(!manager.canSeek)
            }.font(.title2).buttonStyle(.plain)
        }
        .foregroundStyle(.white)
        .tint(.white)
        .padding(16)
        .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal, 20)
    }
}
