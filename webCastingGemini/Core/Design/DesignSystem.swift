import SwiftUI

enum LiquidTheme {
    static let background = Color(red: 0.052, green: 0.058, blue: 0.09)
    static let surface = Color(red: 0.094, green: 0.10, blue: 0.146)
    static let raised = Color.white.opacity(0.075)
    static let stroke = Color.white.opacity(0.105)
    static let accent = Color(red: 0.72, green: 0.65, blue: 1)
    static let mint = Color(red: 0.42, green: 0.9, blue: 0.78)
    static let muted = Color(red: 0.69, green: 0.70, blue: 0.78)
    static let purple = LinearGradient(colors: [Color(red: 0.44, green: 0.29, blue: 0.93),
                                                Color(red: 0.32, green: 0.25, blue: 0.82)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
}

extension View {
    func panel(_ fill: Color = LiquidTheme.raised, corner: CGFloat = 15) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: corner))
            .overlay(RoundedRectangle(cornerRadius: corner).strokeBorder(LiquidTheme.stroke))
    }
}

struct IconButton: View {
    let name: String
    let label: String
    var action: () -> Void

    init(_ name: String, _ label: String, action: @escaping () -> Void) {
        self.name = name
        self.label = label
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: name).font(.body.weight(.medium))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(label).help(label)
        .hoverEffect(.highlight)
    }
}

struct PanelHeading: View {
    let title: String
    let close: () -> Void
    var body: some View {
        HStack {
            Text(title).font(.title2.bold())
            Spacer()
            IconButton("xmark", String(localized: "Close"), action: close)
        }
    }
}

struct SiteRow: View {
    let title: String
    let url: URL
    var symbol = "clock.arrow.circlepath"
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 13) {
                Image(systemName: symbol).foregroundStyle(LiquidTheme.accent)
                    .frame(width: 38, height: 38).background(LiquidTheme.raised, in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(title.isEmpty ? url.host ?? "" : title).font(.body.weight(.medium)).lineLimit(1)
                    Text(url.host ?? "").font(.caption).foregroundStyle(LiquidTheme.muted).lineLimit(1)
                }
                Spacer(minLength: 2)
                Image(systemName: "arrow.up.right").font(.footnote).foregroundStyle(LiquidTheme.muted)
            }.padding(.vertical, 10).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
