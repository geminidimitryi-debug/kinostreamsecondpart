import SwiftUI
import AVKit
import AVFoundation

struct NativeAVPlayerView: UIViewControllerRepresentable {
    let url: URL
    let title: String
    let episodeKey: String
    let startTimeSeconds: Double
    let seekCommand: SeekCommand?
    var onPlaybackFailed: (() -> Void)? = nil
    let onProgress: (Double, Double) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPlaybackFailed: onPlaybackFailed, onProgress: onProgress)
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)

        let controller = AVPlayerViewController()
        let item = makePlayerItem(url: url, title: title)
        let player = AVPlayer(playerItem: item)
        player.isMuted = false
        player.volume = 1.0

        controller.player = player
        controller.showsPlaybackControls = true
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.entersFullScreenWhenPlaybackBegins = false
        controller.updatesNowPlayingInfoCenter = true

        context.coordinator.attach(player: player, item: item, url: url, episodeKey: episodeKey, startTime: startTimeSeconds)
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if context.coordinator.currentEpisodeKey != episodeKey {
            context.coordinator.switchStream(
                to: url,
                title: title,
                episodeKey: episodeKey,
                preserveCurrentTime: false,
                fallbackTime: startTimeSeconds
            )
        } else if context.coordinator.currentURL != url {
            context.coordinator.switchStream(
                to: url,
                title: title,
                episodeKey: episodeKey,
                preserveCurrentTime: true,
                fallbackTime: startTimeSeconds
            )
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

    private func makePlayerItem(url: URL, title: String) -> AVPlayerItem {
        let item = AVPlayerItem(url: url)
        let titleMeta = AVMutableMetadataItem()
        titleMeta.identifier = .commonIdentifierTitle
        titleMeta.value = title as NSString
        titleMeta.extendedLanguageTag = "und"
        item.externalMetadata = [titleMeta]
        return item
    }

    final class Coordinator {
        private var player: AVPlayer?
        private var timeObserver: Any?
        private var statusObservation: NSKeyValueObservation?
        private let onPlaybackFailed: (() -> Void)?
        private let onProgress: (Double, Double) -> Void
        var currentURL: URL?
        var currentEpisodeKey: String?
        var lastSeekCommandId: UUID?

        init(onPlaybackFailed: (() -> Void)?, onProgress: @escaping (Double, Double) -> Void) {
            self.onPlaybackFailed = onPlaybackFailed
            self.onProgress = onProgress
        }

        func attach(player: AVPlayer, item: AVPlayerItem, url: URL, episodeKey: String, startTime: Double) {
            self.player = player
            self.currentURL = url
            self.currentEpisodeKey = episodeKey

            observeStatus(of: item)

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

        func switchStream(to newURL: URL, title: String, episodeKey: String, preserveCurrentTime: Bool, fallbackTime: Double) {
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
            let titleMeta = AVMutableMetadataItem()
            titleMeta.identifier = .commonIdentifierTitle
            titleMeta.value = title as NSString
            titleMeta.extendedLanguageTag = "und"
            newItem.externalMetadata = [titleMeta]

            observeStatus(of: newItem)
            player.replaceCurrentItem(with: newItem)

            if resumeSeconds > 1 {
                seek(to: resumeSeconds)
            }
            player.play()
        }

        private func observeStatus(of item: AVPlayerItem) {
            statusObservation?.invalidate()
            statusObservation = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
                if observedItem.status == .failed {
                    DispatchQueue.main.async {
                        self?.onPlaybackFailed?()
                    }
                }
            }
        }

        func seek(to seconds: Double) {
            guard let player else { return }
            let target = CMTime(seconds: seconds, preferredTimescale: 600)
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        }

        func detach() {
            statusObservation?.invalidate()
            statusObservation = nil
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