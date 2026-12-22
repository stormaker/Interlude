import Foundation
import Combine
import AVFoundation
#if !FOCUS_MUSIC_TEST
import SwiftUI
#endif

/// The player boundary lets state transitions be tested without emitting sound.
protocol FocusMusicAudioPlayer: AnyObject {
    var numberOfLoops: Int { get set }
    var currentTime: TimeInterval { get set }
    func prepareToPlay() -> Bool
    func play() -> Bool
    func pause()
    func stop()
}
extension AVAudioPlayer: FocusMusicAudioPlayer { }

/// All access is on the UI thread. Pausing retains position; every other exit resets it.
final class FocusMusic: ObservableObject {
    @Published var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            defaults.set(enabled, forKey: "focusMusicEnabled")
            playbackError = nil
            failed = false
            resetPlayer()
            reconcile()
        }
    }
    @Published private(set) var playbackError: String?
    private let defaults: UserDefaults
    private let playerFactory: () throws -> FocusMusicAudioPlayer
    private var player: FocusMusicAudioPlayer?
    @Published private(set) var isPlaying = false
    private var manuallyPaused = false
    private var failed = false
    private var phase = "focus"
    private var status = "idle"
    private var sessionID = ""

    init(defaults: UserDefaults = .standard, playerFactory: (() throws -> FocusMusicAudioPlayer)? = nil) {
        self.defaults = defaults
        self.enabled = defaults.bool(forKey: "focusMusicEnabled")
        self.playerFactory = playerFactory ?? {
            guard let url = Bundle.main.url(forResource: "ZenWind", withExtension: "mp3", subdirectory: "Music") else {
                throw CocoaError(.fileNoSuchFile)
            }
            return try AVAudioPlayer(contentsOf: url)
        }
    }

    func update(phase: String, status: String, sessionID: String) {
        if self.sessionID != sessionID { resetPlayer() }
        self.phase = phase
        self.status = status
        self.sessionID = sessionID
        reconcile()
    }

    /// Manual pauses belong to the current session and survive timer pause/resume.
    func togglePlayback() {
        guard phase == "focus", status == "running" else { return }
        if !enabled {
            enabled = true
            return
        }
        if isPlaying {
            player?.pause()
            isPlaying = false
            manuallyPaused = true
        } else {
            manuallyPaused = false
            reconcile()
        }
    }

    private func reconcile() {
        guard enabled, phase == "focus" else { resetPlayer(); return }
        if status == "paused" {
            if isPlaying { player?.pause(); isPlaying = false }
            return
        }
        guard status == "running" else { resetPlayer(); return }
        guard !isPlaying, !manuallyPaused, !failed else { return }
        do {
            if player == nil {
                let loaded = try playerFactory()
                loaded.numberOfLoops = -1
                guard loaded.prepareToPlay() else { throw CocoaError(.fileReadCorruptFile) }
                player = loaded
            }
            guard player?.play() == true else { throw CocoaError(.fileReadCorruptFile) }
            isPlaying = true
        } catch {
            resetPlayer()
            failed = true
            playbackError = "專注音樂無法播放，請重新開啟後重試。"
        }
    }

    private func resetPlayer() {
        manuallyPaused = false
        if let player {
            if isPlaying || player.currentTime != 0 { player.stop() }
            player.currentTime = 0
        }
        isPlaying = false
    }

    func stop() {
        resetPlayer()
        status = "idle"
        sessionID = ""
    }
    func shutdown() { stop() }
}

#if !FOCUS_MUSIC_TEST
struct FocusMusicSettingsView: View {
    @ObservedObject var model: InterludeModel
    @ObservedObject var music: FocusMusic
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $music.enabled) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.tr("專注音樂"))
                    Text("Zen Wind").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }.toggleStyle(.switch).controlSize(.regular)
            if let error = music.playbackError {
                Text(model.message(error)).font(.system(size: 11)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
#endif
