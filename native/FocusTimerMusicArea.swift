import SwiftUI
import AppKit

/// The timer and its inset control form a single hover region to avoid flicker.
struct FocusTimerMusicArea: View {
    @ObservedObject var model: InterludeModel
    @ObservedObject var music: FocusMusic
    @ViewState<Bool> private var hovering = false
    private var canControl: Bool { model.phase == "focus" && model.status == "running" }
    private var label: String { music.isPlaying ? "暫停音樂" : "播放音樂" }
    var body: some View {
        VStack(spacing: 0) {
            Text(model.timeText).font(.system(size: 72, weight: .light, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
                .frame(maxWidth: .infinity, minHeight: 104).padding(.horizontal, 24)
            ZStack {
                HStack(spacing: 10) {
                    ForEach(0..<4) { index in
                        let count = model.records.filter { $0.status == "completed" && Calendar.current.isDateInToday($0.started) }.count
                        Circle().fill(index < count % 4 || count > 0 && count % 4 == 0 ? model.skin.color.opacity(0.65) : model.skin.color.opacity(0.13)).frame(width: 7, height: 7)
                    }
                }.opacity(hovering ? 0 : 1).allowsHitTesting(false)
                Button {
                    music.togglePlayback()
                    if let error = music.playbackError { model.errorMessage = error }
                } label: {
                    Image(systemName: music.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 28, height: 28)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .foregroundStyle(model.skin.color)
                .disabled(!hovering || !canControl)
                .help(model.tr(canControl ? label : "專注開始後可播放音樂"))
                .accessibilityLabel(model.tr(label))
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
                .accessibilityHidden(!hovering)
            }.frame(maxWidth: .infinity).frame(height: 28).padding(.top, 8).padding(.bottom, 19)
        }
            .contentShape(Rectangle())
            .background(TimerHoverRegion { inside in
                withAnimation(.easeInOut(duration: 0.16)) { hovering = inside }
            })
            .onDisappear { hovering = false }
    }
}


/// Track the whole area even while the borderless panel is not the active window.
private struct TimerHoverRegion: NSViewRepresentable {
    var changed: (Bool) -> Void
    func makeNSView(context: Context) -> TimerHoverView {
        let view = TimerHoverView()
        view.changed = changed
        return view
    }
    func updateNSView(_ view: TimerHoverView, context: Context) { view.changed = changed }
}
private final class TimerHoverView: NSView {
    var changed: ((Bool) -> Void)?
    private var area: NSTrackingArea?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(next)
        area = next
    }
    override func mouseEntered(with event: NSEvent) { changed?(true) }
    override func mouseExited(with event: NSEvent) { changed?(false) }
}
