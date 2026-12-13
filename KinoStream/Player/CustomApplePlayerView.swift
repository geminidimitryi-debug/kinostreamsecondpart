import SwiftUI
import AVFoundation
import Observation

enum VideoQualityPreset: String, CaseIterable, Identifiable {
    case auto = "Авто"
    case p1080 = "1080p"
    case p720 = "720p"
    case p480 = "480p"
    case p360 = "360p"

    var id: String { rawValue }

    var peakBitRate: Double {
        switch self {
        case .auto: return 0
        case .p1080: return 6_000_000
        case .p720: return 3_000_000
        case .p480: return 1_500_000
        case .p360: return 800_000
        }
    }

    var maxResolution: CGSize {
        switch self {
        case .auto: return .zero
        case .p1080: return CGSize(width: 1920, height: 1080)
        case .p720: return CGSize(width: 1280, height: 720)
        case .p480: return CGSize(width: 854, height: 480)
        case .p360: return CGSize(width: 640, height: 360)
        }
    }
}

@Observable
final class CustomApplePlayerEngine {
    let player = AVPlayer()

    var isPlaying = false
    var isBuffering = true
    var errorMessage: String?
    var currentTime: Double = 0
    var duration: Double = 0

    var playbackSpeed: Float = 1.0
    var quality: VideoQualityPreset = .auto
    var isAspectFill = false

    private var timeObserver: Any?
    private var statusObserver: NSKeyValueObservation?
    private var timeControlObserver: NSKeyValueObservation?
    private var loadedURL: URL?
    private var loadedEpisodeKey: String?
    private var onProgress: ((Double, Double) -> Void)?

    func configureAudioSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    func load(url: URL, episodeKey: String, startTime: Double, onProgress: @escaping (Double, Double) -> Void) {
        self.onProgress = onProgress
        configureAudioSession()

        let sameEpisode = (loadedEpisodeKey == episodeKey)
        if loadedURL == url && sameEpisode { return }

        let resumeAt: Double
        if sameEpisode && currentTime > 1 {
            resumeAt = currentTime
        } else {
            resumeAt = startTime
        }

        loadedURL = url
        loadedEpisodeKey = episodeKey
        errorMessage = nil
        isBuffering = true

        let item = AVPlayerItem(url: url)
        applyQuality(to: item)
        observe(item: item)

        player.replaceCurrentItem(with: item)
        player.defaultRate = playbackSpeed

        if resumeAt > 2 {
            let cm = CMTime(seconds: resumeAt, preferredTimescale: 600)
            player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        }

        attachObserversIfNeeded()
        player.play()
        player.rate = playbackSpeed
        isPlaying = true
    }

    func togglePlayPause() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.defaultRate = playbackSpeed
            player.play()
            player.rate = playbackSpeed
            isPlaying = true
        }
    }

    func seek(to seconds: Double) {
        let clamped = max(0, duration > 0 ? min(seconds, duration) : seconds)
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = clamped
    }

    func skip(by delta: Double) {
        seek(to: currentTime + delta)
    }

    func setSpeed(_ speed: Float) {
        playbackSpeed = speed
        player.defaultRate = speed
        if isPlaying {
            player.rate = speed
        }
    }

    func setQuality(_ preset: VideoQualityPreset) {
        quality = preset
        if let item = player.currentItem {
            applyQuality(to: item)
        }
    }

    func cleanup() {
        statusObserver?.invalidate()
        timeControlObserver?.invalidate()
        statusObserver = nil
        timeControlObserver = nil
        if let observer = timeObserver {
            player.removeTimeObserver(observer)
            timeObserver = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func applyQuality(to item: AVPlayerItem) {
        item.preferredPeakBitRate = quality.peakBitRate
        item.preferredMaximumResolution = quality.maxResolution
    }

    private func observe(item: AVPlayerItem) {
        statusObserver?.invalidate()
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                switch observed.status {
                case .readyToPlay:
                    self.isBuffering = false
                    self.errorMessage = nil
                case .failed:
                    self.isBuffering = false
                    self.errorMessage = observed.error?.localizedDescription ?? "Не удалось воспроизвести поток"
                case .unknown:
                    self.isBuffering = true
                @unknown default:
                    break
                }
            }
        }
    }

    private func attachObserversIfNeeded() {
        if timeControlObserver == nil {
            timeControlObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] avPlayer, _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    switch avPlayer.timeControlStatus {
                    case .waitingToPlayAtSpecifiedRate:
                        self.isBuffering = true
                    case .playing:
                        self.isBuffering = false
                        self.isPlaying = true
                    case .paused:
                        self.isBuffering = false
                        self.isPlaying = false
                    @unknown default:
                        break
                    }
                }
            }
        }

        if timeObserver == nil {
            let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
            timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                guard let self, let item = self.player.currentItem else { return }
                let cur = time.seconds
                let dur = item.duration.seconds
                if cur.isFinite { self.currentTime = cur }
                if dur.isFinite, dur > 0 {
                    self.duration = dur
                    self.onProgress?(cur, dur)
                }
            }
        }
    }
}

private struct AVPlayerLayerSurface: UIViewRepresentable {
    let player: AVPlayer
    let videoGravity: AVLayerVideoGravity

    func makeUIView(context: Context) -> PlayerUIView {
        let view = PlayerUIView()
        view.backgroundColor = .black
        view.playerLayer.player = player
        view.playerLayer.videoGravity = videoGravity
        return view
    }

    func updateUIView(_ uiView: PlayerUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        if uiView.playerLayer.videoGravity != videoGravity {
            uiView.playerLayer.videoGravity = videoGravity
        }
    }

    final class PlayerUIView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

struct CustomApplePlayerView: View {
    let url: URL
    let title: String
    let subtitle: String
    let episodeKey: String
    let startTimeSeconds: Double
    let seekCommand: SeekCommand?
    let availableVoiceovers: [VoiceoverStreamOption]
    let currentVoiceoverName: String
    let hasNextEpisode: Bool

    let onSwitchVoiceover: (VoiceoverStreamOption) -> Void
    let onNextEpisode: () -> Void
    let onDismiss: () -> Void
    let onProgress: (Double, Double) -> Void

    @State private var engine = CustomApplePlayerEngine()
    @State private var showControls = true
    @State private var hideControlsToken = UUID()
    @State private var isScrubbing = false
    @State private var scrubTime: Double = 0

    private let speedOptions: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    private var displayedTime: Double {
        isScrubbing ? scrubTime : engine.currentTime
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Видео-поверхность
            AVPlayerLayerSurface(
                player: engine.player,
                videoGravity: engine.isAspectFill ? .resizeAspectFill : .resizeAspect
            )
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.22)) {
                    showControls.toggle()
                }
                if showControls { scheduleAutoHide() }
            }

            // Индикатор загрузки или ошибка
            if engine.isBuffering && engine.errorMessage == nil {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.35)
                    .padding(20)
                    .background(.ultraThinMaterial, in: Circle())
            } else if let error = engine.errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(KPTheme.accentOrange)
                    Text("Ошибка воспроизведения")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    Button("Закрыть") { onDismiss() }
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(KPTheme.accentOrange, in: Capsule())
                }
            }

            // Интерфейс плеера в стиле Apple
            if showControls {
                ZStack {
                    LinearGradient(
                        colors: [.black.opacity(0.65), .clear, .clear, .black.opacity(0.78)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea()
                    .allowsHitTesting(false)

                    VStack {
                        topControlsBar
                        Spacer()
                        centerTransportControls
                        Spacer()
                        bottomScrubBar
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                }
                .transition(.opacity)
            }
        }
        .onAppear {
            engine.load(url: url, episodeKey: episodeKey, startTime: startTimeSeconds, onProgress: onProgress)
            scheduleAutoHide()
        }
        .onChange(of: url) { _, newURL in
            engine.load(url: newURL, episodeKey: episodeKey, startTime: startTimeSeconds, onProgress: onProgress)
        }
        .onChange(of: episodeKey) { _, newKey in
            engine.load(url: url, episodeKey: newKey, startTime: startTimeSeconds, onProgress: onProgress)
        }
        .onChange(of: seekCommand) { _, command in
            if let command {
                engine.seek(to: command.seconds)
            }
        }
        .onDisappear {
            engine.cleanup()
        }
        .task(id: hideControlsToken) {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled && engine.isPlaying && !isScrubbing {
                withAnimation(.easeInOut(duration: 0.25)) {
                    showControls = false
                }
            }
        }
    }

    // MARK: - Верхняя стеклянная панель (Закрыть, Название, Качество, Скорость, Озвучка, Масштаб)

    private var topControlsBar: some View {
        HStack(spacing: 10) {
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(.ultraThinMaterial, in: Circle())
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
            }

            Spacer()

            // Качество
            Menu {
                ForEach(VideoQualityPreset.allCases) { preset in
                    Button {
                        engine.setQuality(preset)
                        scheduleAutoHide()
                    } label: {
                        if preset == engine.quality {
                            Label(preset.rawValue, systemImage: "checkmark")
                        } else {
                            Text(preset.rawValue)
                        }
                    }
                }
            } label: {
                Text(engine.quality.rawValue)
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
            }

            // Скорость
            Menu {
                ForEach(speedOptions, id: \.self) { speed in
                    Button {
                        engine.setSpeed(speed)
                        scheduleAutoHide()
                    } label: {
                        let label = formatSpeed(speed)
                        if speed == engine.playbackSpeed {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
            } label: {
                Text(formatSpeed(engine.playbackSpeed))
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
            }

            // Озвучка
            if availableVoiceovers.count > 1 {
                Menu {
                    ForEach(availableVoiceovers) { option in
                        Button {
                            onSwitchVoiceover(option)
                            scheduleAutoHide()
                        } label: {
                            if option.name == currentVoiceoverName {
                                Label(option.name, systemImage: "checkmark")
                            } else {
                                Text(option.name)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "waveform")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(.ultraThinMaterial, in: Circle())
                }
            }

            // Масштаб (Вписать / На весь экран)
            Button {
                engine.isAspectFill.toggle()
                scheduleAutoHide()
            } label: {
                Image(systemName: engine.isAspectFill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(.ultraThinMaterial, in: Circle())
            }
        }
    }

    // MARK: - Центр (-10с, Пауза/Плей, +10с)

    private var centerTransportControls: some View {
        HStack(spacing: 44) {
            Button {
                engine.skip(by: -10)
                scheduleAutoHide()
            } label: {
                Image(systemName: "gobackward.10")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 54, height: 54)
                    .background(.ultraThinMaterial, in: Circle())
            }

            Button {
                engine.togglePlayPause()
                scheduleAutoHide()
            } label: {
                Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 72, height: 72)
                    .background(.ultraThinMaterial, in: Circle())
            }

            Button {
                engine.skip(by: 10)
                scheduleAutoHide()
            } label: {
                Image(systemName: "goforward.10")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 54, height: 54)
                    .background(.ultraThinMaterial, in: Circle())
            }
        }
    }

    // MARK: - Нижняя шкала перемотки в стиле Apple

    private var bottomScrubBar: some View {
        VStack(spacing: 10) {
            HStack {
                Text(formatTime(displayedTime))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))

                Spacer()

                if hasNextEpisode {
                    Button {
                        onNextEpisode()
                        scheduleAutoHide()
                    } label: {
                        HStack(spacing: 5) {
                            Text("Следующая")
                            Image(systemName: "forward.end.fill")
                        }
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                    }
                }

                Spacer()

                Text("-\(formatTime(max(0, engine.duration - displayedTime)))")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.75))
            }

            // Полоса прокрутки
            GeometryReader { geo in
                let progress = engine.duration > 0 ? min(max(displayedTime / engine.duration, 0), 1) : 0
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.28))
                        .frame(height: isScrubbing ? 10 : 6)

                    Capsule()
                        .fill(.white)
                        .frame(width: max(0, geo.size.width * progress), height: isScrubbing ? 10 : 6)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard engine.duration > 0 else { return }
                            isScrubbing = true
                            let ratio = min(max(value.location.x / geo.size.width, 0), 1)
                            scrubTime = ratio * engine.duration
                        }
                        .onEnded { _ in
                            engine.seek(to: scrubTime)
                            isScrubbing = false
                            scheduleAutoHide()
                        }
                )
            }
            .frame(height: 24)
        }
        .padding(.bottom, 8)
    }

    private func scheduleAutoHide() {
        hideControlsToken = UUID()
    }

    private func formatSpeed(_ speed: Float) -> String {
        if speed == floor(speed) {
            return "\(Int(speed))×"
        }
        return String(format: "%.2g×", speed)
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}