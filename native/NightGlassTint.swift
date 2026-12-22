import SwiftUI

/// Charcoal and midnight blue, with a restrained violet reflection like a media player panel.
struct NightGlassTint: View {
    let level: Double
    var body: some View {
        LinearGradient(
            colors: [Color(red: 0.065, green: 0.080, blue: 0.125), Color(red: 0.115, green: 0.130, blue: 0.145)],
            startPoint: .top, endPoint: .bottom)
            .opacity(0.64 + min(9, max(0, level)) / 9 * 0.24)
            .overlay {
                RadialGradient(colors: [Color(red: 0.26, green: 0.22, blue: 0.42).opacity(0.17), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 300)
            }
            .allowsHitTesting(false)
    }
}
