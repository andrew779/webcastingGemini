import SwiftUI

struct DLNAControlBar: View {
    @ObservedObject var manager = CastingManager.shared
    
    var body: some View {
        VStack(spacing: 8) {
            // Header
            HStack {
                VStack(alignment: .leading) {
                    Text("Casting to \(manager.connectedDevice?.name ?? "TV")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let title = manager.currentMediaURL?.lastPathComponent {
                        Text(title)
                            .font(.subheadline)
                            .lineLimit(1)
                    }
                }
                
                Spacer()
                
                Button(action: { manager.disconnect() }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
            .padding(.horizontal, 4)
            
            // Controls
            HStack(spacing: 32) {
                Spacer()
                
                Button(action: { manager.stop() }) {
                    Image(systemName: "stop.fill")
                        .font(.title2)
                }
                
                Button(action: {
                    if manager.isPlaying {
                        manager.pause()
                    } else {
                        manager.play()
                    }
                }) {
                    Image(systemName: manager.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 44))
                }
                
                Spacer()
            }
            .padding(.bottom, 4)
        }
        .padding(16)
        .glassCardStyle()
        .padding(.horizontal, 20)
    }
}
