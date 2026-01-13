import SwiftUI

// MARK: - Design System
enum LiquidTheme {
    // MARK: - Materials
    static let glassEffect: Material = .ultraThin
    static let sheetMaterial: Material = .regular
    
    // MARK: - Dimensions
    static let capsuleHeight: CGFloat = 60
    static let capsulePadding: CGFloat = 20
    static let cornerRadiusHuge: CGFloat = 40
    static let cornerRadiusMedium: CGFloat = 20
    static let cornerRadiusSmall: CGFloat = 12
    
    // MARK: - Typography
    struct Fonts {
        static let navTitle = Font.system(size: 20, weight: .bold, design: .rounded)
        static let navText = Font.system(size: 16, weight: .medium, design: .rounded)
        static let heroTitle = Font.system(size: 32, weight: .bold, design: .rounded)
        static let body = Font.system(size: 17, weight: .regular, design: .rounded)
        static let caption = Font.system(size: 14, weight: .medium, design: .rounded)
        static let caption2 = Font.system(size: 12, weight: .medium, design: .rounded)
        static let button = Font.system(size: 17, weight: .semibold, design: .rounded)
    }
    
    // MARK: - Colors
    struct Colors {
        static let primary = Color.blue
        static let secondary = Color.gray
        static let accent = Color(red: 0.55, green: 0.36, blue: 0.96) // #8b5cf6
        
        static let backgroundGradient = LinearGradient(
            colors: [
                Color(red: 0.94, green: 0.96, blue: 1.0), // Blue-ish
                Color(red: 0.98, green: 0.96, blue: 1.0), // Purple-ish
                Color(red: 0.99, green: 0.95, blue: 0.97) // Pink-ish
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        
        static let accentGradient = LinearGradient(
            colors: [
                Color(red: 0.55, green: 0.36, blue: 0.96),
                Color(red: 0.65, green: 0.55, blue: 0.98)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        
        static let glassBorder = Color.white.opacity(0.4)
        static let glassShadow = Color.purple.opacity(0.15)
    }
    
    // MARK: - Components
    struct GlassCard: ViewModifier {
        func body(content: Content) -> some View {
            content
                .background(.ultraThinMaterial)
                .background(Color.white.opacity(0.2))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(Colors.glassBorder, lineWidth: 1.5)
                )
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .shadow(color: Colors.glassShadow, radius: 15, x: 0, y: 8)
        }
    }
    
    struct GlassButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .padding()
                .background(.ultraThinMaterial)
                .background(Color.white.opacity(0.1))
                .clipShape(Capsule())
                .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
                .animation(.spring(response: 0.3, dampingFraction: 0.6), value: configuration.isPressed)
        }
    }
}

extension View {
    func glassCardStyle() -> some View {
        modifier(LiquidTheme.GlassCard())
    }
    
    func glassCapsuleStyle() -> some View {
        self
            .background(.ultraThinMaterial)
            .background(Color.white.opacity(0.1)) // Reduced opacity
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(LiquidTheme.Colors.glassBorder, lineWidth: 1)
            )
            .shadow(color: LiquidTheme.Colors.glassShadow, radius: 10, x: 0, y: 5)
    }
    
    func glassCircleStyle() -> some View {
        self
            .background(.ultraThinMaterial)
            .background(Color.white.opacity(0.1)) // Reduced opacity
            .clipShape(Circle())
            .overlay(
                Circle()
                    .strokeBorder(LiquidTheme.Colors.glassBorder, lineWidth: 1)
            )
            .shadow(color: LiquidTheme.Colors.glassShadow, radius: 10, x: 0, y: 5)
    }
}

// MARK: - Color Extension
extension Color {
    static let brandPrimary = Color.blue // Replace with specific hex if needed
}
