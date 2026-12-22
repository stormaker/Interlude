import SwiftUI

/// The glyph fill is system material, with a translucent tint and reflected edge light.
/// All layers share one layout proposal so long counters scale together.
struct FrostedDigits: View {
    let value: String
    private var glyph: some View {
        Text(value)
            .font(.system(size: 54, weight: .medium, design: .rounded))
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
    }
    var body: some View {
        glyph.foregroundStyle(.ultraThinMaterial)
            .overlay {
                glyph.foregroundStyle(LinearGradient(
                    colors: [.primary.opacity(0.64), .primary.opacity(0.36), .primary.opacity(0.56)],
                    startPoint: .top, endPoint: .bottom))
            }
            .shadow(color: .white.opacity(0.28), radius: 0.3, x: -0.2, y: -0.3)
            .shadow(color: .black.opacity(0.12), radius: 0.5, x: 0.3, y: 0.5)
    }
}
