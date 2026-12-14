import SwiftUI



struct VideoDetectionSheet: View {
    @ObservedObject private var dlna = CastingManager.shared
    let videos: [DetectedVideo]
    var onCast: (DetectedVideo) -> Void
    var onCancel: () -> Void
    
    @State private var showDevicePicker = false
    
    @State private var showAll = false

    // Network observations can surface a hidden placeholder before layout.
    // Keep short clips accessible and never hide the only available source.
    private var mainVideos: [DetectedVideo] {
        guard videos.contains(where: { ($0.metadata?.duration ?? 0) >= 60 }) else { return videos }
        return videos.filter { video in
            guard let seconds = video.metadata?.duration else { return true }
            return seconds > 2 || video.primary
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Drag Handle
            Capsule()
                .fill(Color.secondary.opacity(0.3))
                .frame(width: 40, height: 5)
                .padding(.top, 12)
                .padding(.bottom, 12)
            
            // Header
            HStack {
                Text("Detected Videos")
                    .font(LiquidTheme.Fonts.heroTitle)
                    .font(.headline)
                
                Spacer()
                
                HStack(spacing: 16) {
                    // Native AirPlay Picker
                    if dlna.connectedDevice == nil { RoutePickerView().frame(width: 30, height: 30) }
                    
                    // DLNA Connect Button
                    Button(action: { showDevicePicker = true }) {
                        Image(systemName: dlna.connectedDevice != nil ? "tv.fill" : "tv")
                            .font(.title2)
                            .foregroundStyle(dlna.connectedDevice != nil ? .blue : .secondary)
                    }
                    
                    // Close Button
                    Button(action: onCancel) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
            .sheet(isPresented: $showDevicePicker) {
                CastingDevicePicker()
            }
            
            Divider()
                .background(.white.opacity(0.2))
            
            if let device = dlna.connectedDevice {
                Text("DLNA · \(device.name)").font(.headline)
                Button("Disconnect DLNA") { dlna.disconnect() }
            }
            Toggle("Relay through this device", isOn: $dlna.useRelay).padding(.horizontal)
            if videos.isEmpty { Text("Play a video on the page to detect it.").padding() }
            // Unified List
            if mainVideos.count < videos.count {
                Button(showAll ? "Hide short clips" : "Show short clips (\(videos.count - mainVideos.count))") {
                    showAll.toggle()
                }
            }
            List(showAll ? videos : mainVideos) { video in
                Button(action: { if !dlna.busy { onCast(video) } }) {
                    HStack(spacing: 12) {
                        // Info
                        VStack(alignment: .leading, spacing: 4) {
                            Text(video.title)
                                .font(LiquidTheme.Fonts.body)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            
                            Text(video.url.host ?? "Unknown Source")
                                .font(LiquidTheme.Fonts.caption)
                                .foregroundStyle(.secondary)
                            
                            Text(video.url.path)
                                .font(LiquidTheme.Fonts.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            
                            HStack(spacing: 8) {
                                if let duration = video.metadata?.displayDuration {
                                    badge(text: duration,
                                          color: durationColor(for: video.metadata?.duration))
                                }

                                if let res = video.metadata?.displayResolution {
                                    badge(text: res, color: .purple)
                                }

                                if video.quality != "Auto" {
                                    badge(text: video.quality, color: .gray)
                                }

                                if video.url.absoluteString.contains("m3u8") {
                                    badge(text: "HLS", color: .green)
                                } else if video.url.pathExtension == "mp4" {
                                    badge(text: "MP4", color: .blue)
                                }
                            }
                            .padding(.top, 2)
                        }
                        
                        Spacer()
                        
                        // Action Icon
                        Image(systemName: "tv.circle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(LiquidTheme.Colors.primary)
                            .shadow(color: LiquidTheme.Colors.primary.opacity(0.3), radius: 5)
                    }
                    .padding(.vertical, 8)
                }
                .listRowBackground(Color.clear)
                .listRowSeparatorTint(.white.opacity(0.2))
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .frame(maxHeight: 400) // Prevent full screen expansion
        }
        .background(
             LiquidTheme.Colors.backgroundGradient
                .ignoresSafeArea()
        )
        .glassCardStyle()
        .padding(.top, 60) // Show more of the background
        .shadow(color: .black.opacity(0.15), radius: 30, x: 0, y: -10)
    }
    
    /// Short clips (<60s) are almost always ads/teasers; flag them in red so
    /// the user can skip past them at a glance.
    private func durationColor(for seconds: TimeInterval?) -> Color {
        guard let s = seconds else { return .secondary }
        if s < 60 { return .red }
        if s < 300 { return .orange }
        return .green
    }

    func badge(text: String, color: Color) -> some View {
        Text(text)
            .font(LiquidTheme.Fonts.caption2)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.thinMaterial)
            .clipShape(Capsule())
            .overlay(
                Capsule().strokeBorder(color.opacity(0.3), lineWidth: 1)
            )
            .foregroundStyle(color)
    }
}

#Preview {
    ZStack {
        Color.gray.ignoresSafeArea()
        VStack {
            Spacer()
            VideoDetectionSheet(
                videos: [
                    DetectedVideo(title: "Big Buck Bunny", url: URL(string: "http://test")!, quality: "1080p • HLS", isPreferred: true),
                    DetectedVideo(title: "Trailer 1", url: URL(string: "http://test")!, quality: "720p", isPreferred: false),
                    DetectedVideo(title: "Background Loop", url: URL(string: "http://test")!, quality: "Low", isPreferred: false)
                ],
                onCast: { _ in },
                onCancel: {}
            )
        }
    }
}
