import SwiftUI

// MARK: - Design System
enum LiquidTheme {
    // MARK: - Materials
    static let capsuleMaterial: Material = .ultraThin
    static let sheetMaterial: Material = .regular
    
    // MARK: - Dimensions
    static let capsuleHeight: CGFloat = 60
    static let capsulePadding: CGFloat = 20
    static let cornerRadiusHuge: CGFloat = 40
    static let cornerRadiusMedium: CGFloat = 20
    
    // MARK: - Typography
    struct Fonts {
        static let navTitle = Font.system(size: 20, weight: .bold, design: .rounded)
        static let navText = Font.system(size: 16, weight: .medium, design: .rounded)
        static let heroTitle = Font.system(size: 28, weight: .bold, design: .rounded)
        static let body = Font.system(size: 17, weight: .regular, design: .rounded)
        static let caption = Font.system(size: 13, weight: .medium, design: .rounded)
        static let caption2 = Font.system(size: 11, weight: .medium, design: .rounded)
        static let button = Font.system(size: 17, weight: .semibold, design: .rounded)
    }
    
    // MARK: - Colors
    struct Colors {
        static let primary = Color.blue
        static let secondary = Color.gray
    }
    
    // MARK: - Components
    struct GlassButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .padding()
                .background(.white.opacity(0.1))
                .background(Material.ultraThin)
                .clipShape(Capsule())
                .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
                .animation(.spring(), value: configuration.isPressed)
        }
    }
}

// MARK: - Color Extension
extension Color {
    static let brandPrimary = Color.blue // Replace with specific hex if needed
}
