import Foundation
import AVFoundation

final class FakeFocusAudio: FocusMusicAudioPlayer {
    var numberOfLoops = 0
    var currentTime: TimeInterval = 0
    var plays = 0
    var pauses = 0
    var stops = 0
    var prepares = 0
    var succeeds = true
    func prepareToPlay() -> Bool { prepares += 1; return true }
    func play() -> Bool { plays += 1; return succeeds }
    func pause() { pauses += 1 }
    func stop() { stops += 1 }
}
enum AudioFailure: Error { case unavailable }
@main enum FocusMusicTests {
    static func main() {
        let suite = "FocusMusicTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let audio = FakeFocusAudio()
        var loads = 0
        let music = FocusMusic(defaults: defaults) { loads += 1; return audio }
        precondition(!music.enabled)
        music.update(phase: "focus", status: "running", sessionID: "a")
        precondition(loads == 0)
        music.enabled = true
        precondition(loads == 1 && audio.plays == 1 && audio.numberOfLoops == -1)
        precondition(defaults.bool(forKey: "focusMusicEnabled"))
        for _ in 0..<20 { music.update(phase: "focus", status: "running", sessionID: "a") }
        precondition(audio.plays == 1 && audio.prepares == 1)
        audio.currentTime = 42
        music.update(phase: "focus", status: "paused", sessionID: "a")
        music.update(phase: "focus", status: "paused", sessionID: "a")
        precondition(audio.pauses == 1 && audio.currentTime == 42)
        music.update(phase: "focus", status: "running", sessionID: "a")
        precondition(audio.plays == 2 && audio.currentTime == 42)
        music.update(phase: "focus", status: "running", sessionID: "b")
        precondition(audio.currentTime == 0 && audio.plays == 3)
        for status in ["idle", "awaiting_ack", "completed"] {
            music.update(phase: "focus", status: "running", sessionID: "b")
            audio.currentTime = 17
            music.update(phase: "focus", status: status, sessionID: "b")
            precondition(audio.currentTime == 0)
        }
        music.update(phase: "focus", status: "running", sessionID: "b")
        audio.currentTime = 12
        music.update(phase: "break", status: "running", sessionID: "break")
        precondition(audio.currentTime == 0)
        let playsBeforeBreak = audio.plays
        music.update(phase: "break", status: "paused", sessionID: "break")
        precondition(audio.plays == playsBeforeBreak)
        music.update(phase: "focus", status: "running", sessionID: "c")
        audio.currentTime = 55
        music.enabled = false
        precondition(audio.currentTime == 0 && !defaults.bool(forKey: "focusMusicEnabled"))
        let disabledPlays = audio.plays
        music.update(phase: "focus", status: "running", sessionID: "c")
        precondition(audio.plays == disabledPlays)
        music.enabled = true
        precondition(audio.plays == disabledPlays + 1)
        audio.currentTime = 20
        music.shutdown()
        precondition(audio.currentTime == 0)
        let restored = FocusMusic(defaults: defaults) { FakeFocusAudio() }
        precondition(restored.enabled)

        defaults.set(false, forKey: "focusMusicEnabled")
        var attempts = 0
        let failed = FocusMusic(defaults: defaults) { attempts += 1; throw AudioFailure.unavailable }
        failed.update(phase: "focus", status: "running", sessionID: "x")
        failed.enabled = true
        precondition(failed.playbackError != nil && attempts == 1)
        for _ in 0..<20 { failed.update(phase: "focus", status: "running", sessionID: "x") }
        failed.update(phase: "focus", status: "running", sessionID: "y")
        precondition(attempts == 1)
        failed.enabled = false
        precondition(failed.playbackError == nil)
        failed.enabled = true
        precondition(attempts == 2)

        defaults.set(false, forKey: "focusMusicEnabled")
        let brokenAudio = FakeFocusAudio(); brokenAudio.succeeds = false
        let broken = FocusMusic(defaults: defaults) { brokenAudio }
        broken.update(phase: "focus", status: "running", sessionID: "z")
        broken.enabled = true
        broken.update(phase: "focus", status: "running", sessionID: "z")
        precondition(broken.playbackError != nil && brokenAudio.plays == 1)
        brokenAudio.succeeds = true
        broken.enabled = false
        broken.enabled = true
        precondition(broken.playbackError == nil && brokenAudio.plays == 2)
        defaults.set(false, forKey: "focusMusicEnabled")
        let hoverAudio = FakeFocusAudio()
        let hover = FocusMusic(defaults: defaults) { hoverAudio }
        hover.togglePlayback()
        precondition(!hover.enabled && !hover.isPlaying && hoverAudio.plays == 0)
        hover.update(phase: "break", status: "running", sessionID: "break-hover")
        hover.togglePlayback()
        precondition(!hover.enabled && !hover.isPlaying)
        hover.update(phase: "focus", status: "running", sessionID: "hover")
        hover.togglePlayback()
        precondition(hover.enabled && hover.isPlaying && defaults.bool(forKey: "focusMusicEnabled"))
        hoverAudio.currentTime = 36
        hover.togglePlayback()
        precondition(!hover.isPlaying && hoverAudio.currentTime == 36)
        let manualPlays = hoverAudio.plays
        for _ in 0..<10 { hover.update(phase: "focus", status: "running", sessionID: "hover") }
        hover.update(phase: "focus", status: "paused", sessionID: "hover")
        hover.togglePlayback()
        hover.update(phase: "focus", status: "running", sessionID: "hover")
        precondition(!hover.isPlaying && hoverAudio.plays == manualPlays && hoverAudio.currentTime == 36)
        hover.togglePlayback()
        precondition(hover.isPlaying && hoverAudio.plays == manualPlays + 1 && hoverAudio.currentTime == 36)
        hover.togglePlayback()
        hover.update(phase: "focus", status: "running", sessionID: "hover-next")
        precondition(hover.isPlaying && hoverAudio.currentTime == 0)
        for ending in ["idle", "awaiting_ack", "completed"] {
            hover.togglePlayback()
            precondition(!hover.isPlaying)
            hover.update(phase: "focus", status: ending, sessionID: "hover-next")
            hover.update(phase: "focus", status: "running", sessionID: "hover-next")
            precondition(hover.isPlaying && hoverAudio.currentTime == 0)
        }
        hover.togglePlayback()
        hover.update(phase: "break", status: "running", sessionID: "hover-next")
        hover.update(phase: "focus", status: "running", sessionID: "hover-next")
        precondition(hover.isPlaying)
        hover.togglePlayback()
        hover.enabled = false
        hover.enabled = true
        precondition(hover.isPlaying)
        print("Hover playback passed: disabled enable, eligibility, manual pause survives ticks and timer pause, position-preserving resume and reset boundaries")
        let resource = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("native/Resources/Music/ZenWind.mp3")
        let decoded = try! AVAudioPlayer(contentsOf: resource)
        decoded.numberOfLoops = -1
        precondition(decoded.duration > 1 && decoded.numberOfChannels > 0 && decoded.numberOfLoops == -1)
        print("Real bundled MP3 decoded without playback: \(Int(decoded.duration))s, \(decoded.numberOfChannels) channels")
        print("Focus music passed: default/off, immediate enable, loop, repeated ticks, pause/resume position, session reset, break/idle/completion silence, persisted toggle, shutdown and retry gating")
    }
}
