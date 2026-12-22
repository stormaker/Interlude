import AppKit
import UserNotifications
@main enum ReminderSoundTests {
    static func main() {
        let suite = "Interlude.SoundTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let sounds = ReminderSounds(defaults: defaults)
        precondition(sounds.descriptor(isBreak: false) == "Glass")
        precondition(sounds.descriptor(isBreak: true) == "Ping")
        sounds.focusEnabled = false
        precondition(sounds.notificationSound(isBreak: false) == nil)
        precondition(sounds.descriptor(isBreak: true) == "Ping")
        sounds.breakEnabled = false
        sounds.focusName = "Pop"
        sounds.breakName = "Purr"
        let reloaded = ReminderSounds(defaults: defaults)
        precondition(!reloaded.focusEnabled && !reloaded.breakEnabled)
        precondition(reloaded.focusName == "Pop" && reloaded.breakName == "Purr")
        reloaded.focusEnabled = true
        reloaded.focusName = "default"
        precondition(reloaded.descriptor(isBreak: false) == "default")
        defaults.set("../../invalid", forKey: "focusSoundName")
        precondition(ReminderSounds(defaults: defaults).focusName == "Glass")
        precondition(ReminderSounds.choices.contains("SingingBowl"))
        sounds.focusName = "SingingBowl"
        sounds.focusEnabled = true
        sounds.breakName = "SingingBowl"
        sounds.breakEnabled = true
        precondition(sounds.notificationSound(isBreak: false) != nil)
        precondition(sounds.notificationSound(isBreak: true) != nil)
        precondition(ReminderSounds(defaults: defaults).breakName == "SingingBowl")
        for name in ReminderSounds.choices where name != "default" {
            let path = name == "SingingBowl" ? "native/Resources/Sounds/SingingBowl.aiff" : "/System/Library/Sounds/\(name).aiff"
            let sound = NSSound(contentsOfFile: path, byReference: true)
            precondition(sound != nil && sound!.duration < 30)
            if name == "SingingBowl" { precondition(abs(sound!.duration - 5) < 0.01) }
        }
        var completedSounds: [String] = []
        let direct = ReminderSounds(defaults: defaults, completionPlayback: { completedSounds.append($0) })
        direct.focusEnabled = true
        direct.breakEnabled = true
        direct.focusName = "Glass"
        direct.breakName = "SingingBowl"
        direct.playCompletion(isBreak: false, timerID: "focus-1")
        direct.playCompletion(isBreak: false, timerID: "focus-1")
        direct.playCompletion(isBreak: true, timerID: "break-1")
        direct.playCompletion(isBreak: true, timerID: "break-1")
        precondition(completedSounds == ["Glass", "SingingBowl"])
        direct.playCompletion(isBreak: false, timerID: "")
        direct.playCompletion(isBreak: true, timerID: "  ")
        precondition(completedSounds.count == 2)
        direct.breakEnabled = false
        direct.playCompletion(isBreak: true, timerID: "silent-break")
        direct.breakEnabled = true
        direct.playCompletion(isBreak: true, timerID: "silent-break")
        precondition(completedSounds.count == 2)
        direct.focusEnabled = false
        direct.playCompletion(isBreak: false, timerID: "silent-focus")
        precondition(completedSounds.count == 2)
        direct.focusEnabled = true
        direct.focusName = "default"
        direct.playCompletion(isBreak: false, timerID: "default-focus")
        precondition(completedSounds.last == "default")
        // Recent repeats are blocked, and old IDs are evicted to keep memory bounded.
        for index in 0..<70 { direct.playCompletion(isBreak: true, timerID: "bounded-\(index)") }
        let countAfterMany = completedSounds.count
        direct.playCompletion(isBreak: true, timerID: "bounded-69")
        precondition(completedSounds.count == countAfterMany)
        direct.playCompletion(isBreak: true, timerID: "bounded-0")
        precondition(completedSounds.count == countAfterMany + 1)
        // A notification retry with an inconsistent kind still cannot replay the same ID.
        direct.playCompletion(isBreak: false, timerID: "bounded-0")
        precondition(completedSounds.count == countAfterMany + 1)
        print("Direct completion tests passed without sound: independent toggles, empty IDs, once-per-timer, default routing, duplicate notification retries and bounded 64-ID history")
        print("Sound tests passed: independent toggles, silence, persistence, defaults, safe names and 14 system resources and 5-second Singing Bowl")
    }
}
