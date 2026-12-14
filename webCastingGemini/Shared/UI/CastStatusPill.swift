import SwiftUI

struct CastStatusPill: View {
    @ObservedObject private var dlna = CastingManager.shared
    @ObservedObject private var player = CastManager.shared
    let count: Int
    let compact: Bool
    let open: () -> Void

    private var label: String {
        if let name = dlna.connectedDevice?.name { return String(name.prefix(while: { $0 != "(" })) }
        if player.externalPlayback || player.airPlayOutput != nil { return "AirPlay" }
        return String(localized: "Cast")
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 7) {
                Image(systemName: "airplayvideo")
                if !compact { Text(label).lineLimit(1).frame(maxWidth: dlna.connectedDevice == nil ? nil : 140) }
                if count > 0 {
                    Text("\(count)").font(.caption.bold()).foregroundStyle(Color.white)
                        .padding(.horizontal, 6).frame(minHeight: 20).background(.black.opacity(0.25), in: Capsule())
                }
            }
            .font(.subheadline.bold()).padding(.horizontal, compact ? 10 : 16)
            .frame(minWidth: 44, minHeight: 40).background(LiquidTheme.purple, in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(String(localized: "\(label), video count \(count)"))
        .help(String(localized: "Choose a video and playback device")).keyboardShortcut("k", modifiers: .command)
    }
}
