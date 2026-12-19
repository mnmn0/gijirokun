import AVFoundation
import Observation

/// 録音の再生。
@MainActor
@Observable
final class AudioPlayerModel {
    private(set) var loadedURL: URL?
    private(set) var isPlaying = false
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var timer: Timer?

    func toggle(_ url: URL) {
        guard load(url), let player else { return }
        if player.isPlaying {
            player.pause()
            isPlaying = false
            timer?.invalidate()
        } else {
            player.play()
            isPlaying = true
            startTimer()
        }
    }

    /// 指定した位置から再生する。
    func play(_ url: URL, from time: TimeInterval) {
        guard load(url), let player else { return }
        player.currentTime = min(max(0, time), player.duration)
        currentTime = player.currentTime
        player.play()
        isPlaying = true
        startTimer()
    }

    func seek(_ url: URL, to time: TimeInterval) {
        guard load(url), let player else { return }
        player.currentTime = min(max(0, time), player.duration)
        currentTime = player.currentTime
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        player?.stop()
        player = nil
        loadedURL = nil
        isPlaying = false
        currentTime = 0
        duration = 0
    }

    private func load(_ url: URL) -> Bool {
        if loadedURL == url, player != nil { return true }
        stop()
        guard let newPlayer = try? AVAudioPlayer(contentsOf: url) else { return false }
        newPlayer.prepareToPlay()
        player = newPlayer
        loadedURL = url
        duration = newPlayer.duration
        return true
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard let player else { return }
        if player.isPlaying {
            currentTime = player.currentTime
        } else {
            // 最後まで再生し終えた。
            isPlaying = false
            currentTime = 0
            timer?.invalidate()
        }
    }
}
