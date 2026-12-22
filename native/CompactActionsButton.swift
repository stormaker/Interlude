import AppKit
import SwiftUI

/// Use a native image-only button so NSMenu does not squeeze the SVG label or add an arrow.
struct CompactActionsButton: NSViewRepresentable {
    @ObservedObject var model: InterludeModel
    func makeCoordinator() -> Coordinator { Coordinator(model: model) }
    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(frame: NSRect(x: 0, y: 0, width: 26, height: 26))
        button.isBordered = false
        button.bezelStyle = .inline
        button.imagePosition = .imageOnly
        button.contentTintColor = .secondaryLabelColor
        if let url = Bundle.main.url(forResource: "More", withExtension: "svg", subdirectory: "Icons"),
           let image = NSImage(contentsOf: url) {
            image.size = NSSize(width: 16, height: 16)
            image.isTemplate = true
            button.image = image
        }
        button.toolTip = model.tr("更多")
        button.setAccessibilityLabel(model.tr("更多"))
        button.target = context.coordinator
        button.action = #selector(Coordinator.openMenu(_:))
        return button
    }
    func updateNSView(_ nsView: NSButton, context: Context) {
        context.coordinator.model = model
        nsView.toolTip = model.tr("更多")
        nsView.setAccessibilityLabel(model.tr("更多"))
    }
    final class Coordinator: NSObject {
        var model: InterludeModel
        init(model: InterludeModel) { self.model = model }
        @objc func openMenu(_ sender: NSButton) {
            let menu = NSMenu()
            for (title, action) in [("休息 5 分鐘", #selector(quickBreak)), ("設定", #selector(settings)), ("極簡模式", #selector(minimal)), ("收起視窗", #selector(hide)), ("退出 Interlude", #selector(quit))] {
                let item = NSMenuItem(title: model.tr(title), action: action, keyEquivalent: "")
                item.target = self
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: sender.bounds.maxX, y: sender.bounds.minY - 5), in: sender)
        }
        @objc private func quickBreak() { model.startQuickBreak() }
        @objc private func settings() { model.selectedTab = 2 }
        @objc private func minimal() { model.setMinimal(true) }
        @objc private func hide() { model.onHide?() }
        @objc private func quit() { NSApp.terminate(nil) }
    }
}
