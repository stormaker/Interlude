import AppKit
import SwiftUI
import UserNotifications

final class ReminderSounds: ObservableObject {
    static let choices = ["default", "SingingBowl", "Glass", "Ping", "Pop", "Purr", "Tink", "Bottle", "Blow", "Frog", "Funk", "Hero", "Morse", "Sosumi", "Submarine", "Basso"]
    private let defaults: UserDefaults
    @Published var focusEnabled: Bool { didSet { defaults.set(focusEnabled, forKey: "focusSoundEnabled") } }
    @Published var breakEnabled: Bool { didSet { defaults.set(breakEnabled, forKey: "breakSoundEnabled") } }
    @Published var focusName: String { didSet { defaults.set(focusName, forKey: "focusSoundName") } }
    @Published var breakName: String { didSet { defaults.set(breakName, forKey: "breakSoundName") } }
    @Published var playbackError: String?
    private var playing: NSSound?
    private let completionPlayback: ((String) -> Void)?
    private var completedTimerIDs = Set<String>()
    private var completionOrder: [String] = []
    init(defaults: UserDefaults = .standard, completionPlayback: ((String) -> Void)? = nil) {
        self.defaults = defaults
        self.completionPlayback = completionPlayback
        focusEnabled = defaults.object(forKey: "focusSoundEnabled") as? Bool ?? true
        breakEnabled = defaults.object(forKey: "breakSoundEnabled") as? Bool ?? true
        let focus = defaults.string(forKey: "focusSoundName") ?? "Glass"
        let rest = defaults.string(forKey: "breakSoundName") ?? "Ping"
        focusName = Self.choices.contains(focus) ? focus : "Glass"
        breakName = Self.choices.contains(rest) ? rest : "Ping"
    }
    /// nil means silence; the sentinel default means the system's default notification sound.
    func descriptor(isBreak: Bool) -> String? {
        guard isBreak ? breakEnabled : focusEnabled else { return nil }
        let name = isBreak ? breakName : focusName
        return Self.choices.contains(name) ? name : "default"
    }
    func notificationSound(isBreak: Bool) -> UNNotificationSound? {
        guard let name = descriptor(isBreak: isBreak) else { return nil }
        return name == "default" ? .default : UNNotificationSound(named: UNNotificationSoundName(rawValue: name + ".aiff"))
    }
    func preview(name: String) {
        playing?.stop()
        playbackError = nil
        guard Self.choices.contains(name) else { playbackError = "音效無法播放，請重新選擇。"; return }
        if name == "default" { NSSound.beep(); return }
        let url = Bundle.main.url(forResource: name, withExtension: "aiff")
            ?? URL(fileURLWithPath: "/System/Library/Sounds/\(name).aiff")
        guard let sound = NSSound(contentsOf: url, byReference: true) else {
            playbackError = "音效無法播放，請重新選擇。"; return
        }
        playing = sound
        if !sound.play() { playbackError = "音效無法播放，請重新選擇。" }
    }
    /// Play in the app rather than depending on notification presentation settings.
    /// Consume silent completions too, so enabling a sound never replays an old reminder.
    func playCompletion(isBreak: Bool, timerID: String) {
        guard !timerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              completedTimerIDs.insert(timerID).inserted else { return }
        completionOrder.append(timerID)
        if completionOrder.count > 64 {
            completedTimerIDs.remove(completionOrder.removeFirst())
        }
        guard let name = descriptor(isBreak: isBreak) else { return }
        if let completionPlayback { completionPlayback(name) }
        else { preview(name: name) }
    }

    func fallback(isBreak: Bool) {
        guard let name = descriptor(isBreak: isBreak) else { return }
        preview(name: name)
    }
}

struct ReminderSoundSettingsView: View {
    @ObservedObject var model: InterludeModel
    @ObservedObject var sounds: ReminderSounds
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.tr("提示音"))
            soundRow("專注結束", enabled: $sounds.focusEnabled, selection: $sounds.focusName)
            soundRow("休息結束", enabled: $sounds.breakEnabled, selection: $sounds.breakName)
            if let error = sounds.playbackError {
                Text(model.message(error)).font(.system(size: 12)).foregroundStyle(.red)
            }
        }
    }
    private func soundRow(_ title: String, enabled: Binding<Bool>, selection: Binding<String>) -> some View {
        VStack(spacing: 8) {
            Toggle(model.tr(title), isOn: enabled).toggleStyle(.switch).controlSize(.small)
            HStack {
                Picker(model.tr("音效"), selection: selection) {
                    ForEach(ReminderSounds.choices, id: \.self) { name in
                        Text(name == "default" ? model.tr("系統預設") : name == "SingingBowl" ? model.tr("頌缽") : name).tag(name)
                    }
                }.labelsHidden().pickerStyle(.menu).disabled(!enabled.wrappedValue)
                Button(model.tr("試聽")) { sounds.preview(name: selection.wrappedValue) }
                    .disabled(!enabled.wrappedValue)
            }.controlSize(.regular)
        }
    }
}
