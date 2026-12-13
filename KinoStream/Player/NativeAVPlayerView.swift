import SwiftUI
import AVKit

struct NativeAVPlayerView: UIViewControllerRepresentable {
    let url: URL
    let episodeKey: String
    let startTimeSeconds: Double
    let seekCommand: SeekCommand?
    let onProgress: (Double, Double) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onProgress: onProgress)
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        let player = AVPlayer(url: url)
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        controller.entersFullScreenWhenPlaybackBegins = false

        context.coordinator.attach(player: player, url: url, episodeKey: episodeKey, startTime: startTimeSeconds)
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if context.coordinator.currentEpisodeKey != episodeKey {
            context.coordinator.switchStream(to: url, episodeKey: episodeKey, preserveCurrentTime: false, fallbackTime: startTimeSeconds)
        } else if context.coordinator.currentURL != url {
            context.coordinator.switchStream(to: url, episodeKey: episodeKey, preserveCurrentTime: true, fallbackTime: startTimeSeconds)
        }

        if let command = seekCommand, command.id != context.coordinator.lastSeekCommandId {
            context.coordinator.lastSeekCommandId = command.id
            context.coordinator.seek(to: command.seconds)
        }
    }

    static func dismantleUIViewController(_ uiViewController: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.detach()
        uiViewController.player?.pause()
        uiViewController.player = nil
    }

    final class Coordinator {
        private var player: AVPlayer?
        private var timeObserver: Any?
        private let onProgress: (Double, Double) -> Void
        var currentURL: URL?
        var currentEpisodeKey: String?
        var lastSeekCommandId: UUID?

        init(onProgress: @escaping (Double, Double) -> Void) {
            self.onProgress = onProgress
        }

        func attach(player: AVPlayer, url: URL, episodeKey: String, startTime: Double) {
            self.player = player
            self.currentURL = url
            self.currentEpisodeKey = episodeKey

            if startTime > 3 {
                seek(to: startTime)
            }

            let interval = CMTime(seconds: 1, preferredTimescale: 600)
            timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self, weak player] time in
                guard let self, let item = player?.currentItem else { return }
                let current = time.seconds
                let duration = item.duration.seconds
                if current.isFinite, duration.isFinite, duration > 0 {
                    self.onProgress(current, duration)
                }
            }

            player.play()
        }

        func switchStream(to newURL: URL, episodeKey: String, preserveCurrentTime: Bool, fallbackTime: Double) {
            guard let player else { return }
            currentURL = newURL
            currentEpisodeKey = episodeKey

            let resumeSeconds: Double
            if preserveCurrentTime {
                let active = player.currentTime().seconds
                resumeSeconds = (active.isFinite && active > 0) ? active : fallbackTime
            } else {
                resumeSeconds = fallbackTime
            }

            let newItem = AVPlayerItem(url: newURL)
            player.replaceCurrentItem(with: newItem)

            if resumeSeconds > 1 {
                seek(to: resumeSeconds)
            }
            player.play()
        }

        func seek(to seconds: Double) {
            guard let player else { return }
            let target = CMTime(seconds: seconds, preferredTimescale: 600)
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        }

        func detach() {
            if let observer = timeObserver, let player {
                player.removeTimeObserver(observer)
            }
            timeObserver = nil
            player = nil
        }

        deinit {
            detach()
        }
    }
}