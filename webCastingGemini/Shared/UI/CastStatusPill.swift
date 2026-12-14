import SwiftUI

struct CastStatusPill: View {
    @ObservedObject var castManager = CastManager.shared
    @ObservedObject var castingManager = CastingManager.shared
    
    var showDevicePicker: () -> Void
    
    var body: some View {
        Button(action: showDevicePicker) {
            HStack(spacing: 8) {
                // Icon
                if let _ = castingManager.connectedDevice {
                    Image(systemName: "tv.fill")
                        .foregroundStyle(.white)
                        .font(.caption.bold())
                } else if castManager.isCasting {
                    Image(systemName: "airplayvideo")
                        .foregroundStyle(.white)
                        .font(.caption.bold())
                } else {
                    // Ready State
                    Image(systemName: "tv.badge.wifi")
                        .foregroundStyle(LiquidTheme.Colors.accent)
                        .font(.caption.bold())
                }
                
                // Text
                if let device = castingManager.connectedDevice {
                    Text(castingManager.isCasting ? "DLNA · \(device.name)" : "Selected · \(device.name)")
                        .font(LiquidTheme.Fonts.caption)
                        .foregroundStyle(.white)
                } else if castManager.isCasting {
                     Text(castManager.airPlayOutput.map { "AirPlay · \($0)" } ?? (castManager.externalPlayback ? "AirPlay Active" : "Playback Controls"))
                        .lineLimit(1)
                        .font(LiquidTheme.Fonts.caption)
                        .foregroundStyle(.white)
                } else {
                    Text("Ready to Cast")
                        .font(LiquidTheme.Fonts.caption)
                        .foregroundStyle(Color.black.opacity(0.8)) // Darker for readability
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background {
                if castingManager.connectedDevice != nil || castManager.isCasting {
                    LiquidTheme.Colors.accentGradient
                } else {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .overlay(
                            Capsule().strokeBorder(LiquidTheme.Colors.accent.opacity(0.3), lineWidth: 1)
                        )
                }
            }
            .clipShape(Capsule())
            .shadow(color: LiquidTheme.Colors.accent.opacity(0.2), radius: 8, x: 0, y: 4)
        }
        .buttonStyle(ScaleButtonStyle())
        .padding(.bottom, 8) // Added margin from floating bar
    }
}

struct ScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .animation(.spring(), value: configuration.isPressed)
    }
}
