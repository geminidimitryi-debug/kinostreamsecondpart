import SwiftUI
import AVKit

struct NativeAVPlayerView: UIViewControllerRepresentable {
    let url: URL
    let startTimeSeconds: Double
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

        context.coordinator.attach(player: player, startTime: startTimeSeconds)
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.detach()
        uiViewController.player?.pause()
        uiViewController.player = nil
    }

    final class Coordinator {
        private var player: AVPlayer?
        private var timeObserver: Any?
        private let onProgress: (Double, Double) -> Void

        init(onProgress: @escaping (Double, Double) -> Void) {
            self.onProgress = onProgress
        }

        func attach(player: AVPlayer, startTime: Double) {
            self.player = player

            if startTime > 3 {
                let target = CMTime(seconds: startTime, preferredTimescale: 600)
                player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            }

            let interval = CMTime(seconds: 3, preferredTimescale: 600)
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
