import SwiftUI
import AppKit

/// Original outline SVGs from @icon-park/svg 1.4.2 (Apache-2.0).
struct IconParkIcon: View {
    let name: String
    var size: CGFloat = 21
    private static let images: [String: NSImage] = {
        var images: [String: NSImage] = [:]
        for name in ["Timer", "Setting", "ChartHistogram", "More", "Sport", "Edit", "HamburgerButton"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "Icons"),
               let image = NSImage(contentsOf: url) {
                image.isTemplate = true
                images[name] = image
            }
        }
        return images
    }()
    var body: some View {
        if let image = Self.images[name] {
            Image(nsImage: image).renderingMode(.template).resizable().aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        }
    }
}
