import SwiftUI

struct FloatingCapsule: View {
    @Binding var urlText: String
    @Binding var isVideoDetected: Bool
    
    // Dynamic Navigation State
    var canGoBack: Bool = false
    var canGoForward: Bool = false
    
    var onEditingChanged: (Bool) -> Void = { _ in }
    var onBack: () -> Void
    var onForward: () -> Void
    var onReload: () -> Void
    var onBookmarks: () -> Void
    var onCast: () -> Void
    
    @FocusState private var isFocused: Bool
    
    var body: some View {
        HStack(spacing: 12) {
            
            // 1. Navigation Island
            HStack(spacing: 0) {
                IconButton(icon: "chevron.left", action: onBack)
                    .frame(width: 44)
                    .foregroundStyle(canGoBack ? Color.primary : Color.secondary.opacity(0.3))
                    .disabled(!canGoBack)
                
                if canGoForward {
                    Divider()
                        .frame(height: 20)
                        .background(Color.secondary.opacity(0.3))
                        .transition(.scale.combined(with: .opacity))
                    
                    IconButton(icon: "chevron.right", action: onForward)
                        .frame(width: 44)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(height: 54)
            .glassCapsuleStyle()
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: canGoForward)
            
            // 2. Address Island (URL)
            HStack(spacing: 8) {
                Image(systemName: "lock.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 16)
                
                TextField("Search", text: $urlText, onEditingChanged: onEditingChanged)
                    .font(LiquidTheme.Fonts.navText)
                    .focused($isFocused)
                    .submitLabel(.go)
                    .frame(maxWidth: .infinity)
                
                IconButton(icon: "arrow.clockwise", action: onReload)
                    .frame(width: 40)
                    .padding(.trailing, 4)
            }
            .frame(height: 54)
            .glassCapsuleStyle()
            
            // 3. Menu Island
            Button(action: onBookmarks) {
                Image(systemName: "square.on.square") // Tab-like icon
                    .font(.system(size: 20))
                    .foregroundStyle(.primary)
                    .frame(width: 54, height: 54)
                    .glassCircleStyle()
            }
        }
        .padding(.horizontal, LiquidTheme.capsulePadding)
        .padding(.bottom, LiquidTheme.capsulePadding)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: canGoForward)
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
                .foregroundStyle(Color.black) // Enforce black tint
                .frame(maxHeight: .infinity) // Fill height for tap area
        }
    }
}
