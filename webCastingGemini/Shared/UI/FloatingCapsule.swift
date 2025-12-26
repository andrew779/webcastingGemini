import SwiftUI

struct FloatingCapsule: View {
    @Binding var urlText: String
    @Binding var isVideoDetected: Bool
    var onEditingChanged: (Bool) -> Void = { _ in }
    var onBack: () -> Void
    var onForward: () -> Void
    var onReload: () -> Void
    var onBookmarks: () -> Void
    var onCast: () -> Void
    
    @FocusState private var isFocused: Bool
    
    var body: some View {
        HStack(spacing: 12) {
            // Navigation Group
            HStack(spacing: 4) {
                IconButton(icon: "chevron.left", action: onBack)
                IconButton(icon: "chevron.right", action: onForward)
            }
            
            // URL Bar
            TextField("Search or type URL", text: $urlText, onEditingChanged: onEditingChanged)
                .font(LiquidTheme.Fonts.navText)
                .focused($isFocused)
                .submitLabel(.go)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                .background(Color.black.opacity(0.05))
                .clipShape(Capsule())
            
            // Action Group
            IconButton(icon: "book", action: onBookmarks)
            
            if isVideoDetected {
                // Pulse Animation for detection
                Button(action: onCast) {
                    Image(systemName: "tv.badge.wifi.fill") // or sparkles.tv.fill
                        .font(.system(size: 20))
                        .foregroundStyle(.white)
                        .padding(10)
                        .background(Color.blue)
                        .clipShape(Circle())
                        .shadow(color: .blue.opacity(0.5), radius: 5, x: 0, y: 0)
                }
            } else {
                IconButton(icon: "arrow.clockwise", action: onReload)
            }
        }
        .padding(10)
        .background(LiquidTheme.capsuleMaterial)
        .clipShape(Capsule())
        .frame(maxWidth: 600) // Optimization for iPad/Mac
        .shadow(color: .black.opacity(0.15), radius: 15, x: 0, y: 5)
        .padding(.horizontal, LiquidTheme.capsulePadding)
        .padding(.bottom, LiquidTheme.capsulePadding)
    }
}

// Helper for clean buttons
struct IconButton: View {
    let icon: String
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 40, height: 40)
        }
    }
}

#Preview {
    ZStack {
        Color.gray.ignoresSafeArea()
        VStack {
            Spacer()
            FloatingCapsule(
                urlText: .constant("youtube.com"),
                isVideoDetected: .constant(true),
                onBack: {},
                onForward: {},
                onReload: {},
                onBookmarks: {},
                onCast: {}
            )
        }
    }
}
