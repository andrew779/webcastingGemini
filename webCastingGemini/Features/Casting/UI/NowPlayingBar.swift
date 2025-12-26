import SwiftUI
import AVFoundation
import Combine

/// A floating bar that appears when casting, providing playback controls
struct NowPlayingBar: View {
    @ObservedObject var castManager: CastManager
    
    @State private var currentTime: Double = 0
    @State private var duration: Double = 1
    @State private var isPlaying: Bool = false
    @State private var isSeeking: Bool = false
    
    private let timer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
    
    var body: some View {
        VStack(spacing: 8) {
            // Header Row: [Spacer] [Close Button]
            HStack {
                Spacer()
                Button(action: { castManager.stopCasting() }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(.white.opacity(0.8))
                        .shadow(radius: 2)
                }
                .buttonStyle(.plain)
            }
            .padding(.bottom, -12) // Pull slider up closer to the close button
            
            // Progress Slider
            HStack(spacing: 8) {
                Text(formatTime(currentTime))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 45, alignment: .trailing)
                
                Slider(value: $currentTime, in: 0...max(duration, 1)) { editing in
                    isSeeking = editing
                    if !editing {
                        // Seek when user releases
                        castManager.player?.seek(to: CMTime(seconds: currentTime, preferredTimescale: 1))
                    }
                }
                .tint(.white)
                
                Text(formatTime(duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 45, alignment: .leading)
            }
            
            // Playback Controls
            HStack(spacing: 24) {
                // Skip Back 15s
                Button(action: { skipBackward() }) {
                    Image(systemName: "gobackward.15")
                        .font(.title2)
                }
                .buttonStyle(.plain)
                
                // Play/Pause
                Button(action: { togglePlayPause() }) {
                    Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 44))
                }
                .buttonStyle(.plain)
                
                // Skip Forward 15s
                Button(action: { skipForward() }) {
                    Image(systemName: "goforward.15")
                        .font(.title2)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 20)
        .onReceive(timer) { _ in
            updatePlaybackState()
        }
        .onAppear {
            updatePlaybackState()
        }
    }
    
    private func updatePlaybackState() {
        guard let player = castManager.player, !isSeeking else { return }
        
        // Update current time
        currentTime = player.currentTime().seconds
        
        // Update duration
        if let item = player.currentItem {
            let dur = item.duration.seconds
            if !dur.isNaN && dur > 0 {
                duration = dur
            }
        }
        
        // Update playing state
        isPlaying = player.rate > 0
    }
    
    private func togglePlayPause() {
        if isPlaying {
            castManager.player?.pause()
        } else {
            castManager.player?.play()
        }
        // Immediate feedback
        isPlaying.toggle()
    }
    
    private func skipBackward() {
        guard let player = castManager.player else { return }
        let newTime = max(0, player.currentTime().seconds - 15)
        player.seek(to: CMTime(seconds: newTime, preferredTimescale: 1))
        currentTime = newTime
    }
    
    private func skipForward() {
        guard let player = castManager.player else { return }
        let newTime = min(duration, player.currentTime().seconds + 15)
        player.seek(to: CMTime(seconds: newTime, preferredTimescale: 1))
        currentTime = newTime
    }
    
    private func formatTime(_ seconds: Double) -> String {
        guard !seconds.isNaN && seconds.isFinite else { return "--:--" }
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

#Preview {
    VStack {
        Spacer()
        NowPlayingBar(castManager: CastManager.shared)
    }
    .background(Color.gray)
}
