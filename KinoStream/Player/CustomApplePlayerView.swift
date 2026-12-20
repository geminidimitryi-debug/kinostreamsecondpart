import SwiftUI
import UIKit
import AVFoundation
import AVKit
import Combine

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
    var headers: [String: String]? = nil
    var qualityOptions: [StreamQualityOption] = []
    var onPlaybackFailed: (() -> Void)? = nil
    let onSwitchVoiceover: (VoiceoverStreamOption) -> Void
    let onNextEpisode: () -> Void
    let onDismiss: () -> Void
    let onProgress: (Double, Double) -> Void

    @StateObject private var controller = NativePlayerController()
    @State private var showControls = true
    @State private var hideControlsTask: Task<Void, Never>?
    @State private var isDraggingSlider = false
    @State private var sliderValue: Double = 0
    @State private var lastSeekId: UUID?

    private let speeds: [Float] = [0.75, 1.0, 1.25, 1.5, 2.0]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            PlayerLayerRepresentable(controller: controller)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showControls.toggle()
                    }
                    if showControls { scheduleAutoHide() }
                }

            // Когда панель управления скрыта, показываем отдельный индикатор буферизации.
            // Если панель видна, индикатор встроен в центральную кнопку (см. controlsOverlay),
            // чтобы спиннер и кнопка play/pause не накладывались друг на друга.
            if controller.isBuffering && !showControls {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.3)
                    .frame(width: 68, height: 68)
                    .kpGlass(in: Circle())
            }

            if showControls {
                controlsOverlay
                    .transition(.opacity)
            }
        }
        .onAppear {
            controller.onProgress = onProgress
            controller.onPlaybackFailed = onPlaybackFailed
            controller.loadWithQualities(masterURL: url, explicitQualities: qualityOptions, headers: headers, startTime: startTimeSeconds)
            scheduleAutoHide()
        }
        .onChange(of: url) { _, newURL in
            controller.loadWithQualities(masterURL: newURL, explicitQualities: qualityOptions, headers: headers, startTime: startTimeSeconds)
            scheduleAutoHide()
        }
        .onChange(of: episodeKey) { _, _ in
            controller.loadWithQualities(masterURL: url, explicitQualities: qualityOptions, headers: headers, startTime: startTimeSeconds)
            scheduleAutoHide()
        }
        .onChange(of: seekCommand) { _, cmd in
            guard let cmd, cmd.id != lastSeekId else { return }
            lastSeekId = cmd.id
            controller.seek(to: cmd.seconds)
        }
        .onChange(of: controller.currentTime) { _, newTime in
            if !isDraggingSlider {
                sliderValue = newTime
            }
        }
        .onDisappear {
            hideControlsTask?.cancel()
            if !controller.isPiPActive {
                controller.cleanup()
            }
        }
    }

    private var controlsOverlay: some View {
        ZStack {
            LinearGradient(
                colors: [.black.opacity(0.7), .clear, .clear, .black.opacity(0.8)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack {
                // Верхняя панель
                HStack(spacing: 12) {
                    Button {
                        controller.stopPiP()
                        controller.cleanup()
                        onDismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .kpGlass(in: Circle())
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

                    // Кнопка «Картинка в картинке» (PiP)
                    if controller.isPiPSupported {
                        Button {
                            controller.togglePiP()
                            scheduleAutoHide()
                        } label: {
                            Image(systemName: controller.isPiPActive ? "pip.exit" : "pip.enter")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .kpGlass(in: Circle())
                        }
                        .disabled(!controller.isPiPPossible && !controller.isPiPActive)
                        .opacity((controller.isPiPPossible || controller.isPiPActive) ? 1 : 0.45)
                    }

                    // Выбор озвучки
                    if availableVoiceovers.count > 1 {
                        Menu {
                            ForEach(availableVoiceovers) { vo in
                                Button {
                                    onSwitchVoiceover(vo)
                                } label: {
                                    if vo.name == currentVoiceoverName {
                                        Label(vo.name, systemImage: "checkmark")
                                    } else {
                                        Text(vo.name)
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "waveform")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .kpGlass(in: Circle())
                        }
                    }

                    // Качество видео
                    if controller.availableQualities.count > 1 {
                        Menu {
                            if controller.canUseAutoQuality {
                                Button {
                                    controller.selectQuality(nil)
                                    scheduleAutoHide()
                                } label: {
                                    if controller.selectedQualityLabel == "Авто" {
                                        Label("Авто", systemImage: "checkmark")
                                    } else {
                                        Text("Авто")
                                    }
                                }
                            }
                            ForEach(controller.availableQualities) { opt in
                                Button {
                                    controller.selectQuality(opt)
                                    scheduleAutoHide()
                                } label: {
                                    if controller.selectedQualityLabel == opt.label {
                                        Label(opt.label, systemImage: "checkmark")
                                    } else {
                                        Text(opt.label)
                                    }
                                }
                            }
                        } label: {
                            Text(controller.selectedQualityLabel)
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 11)
                                .frame(height: 38)
                                .kpGlass(in: Capsule())
                        }
                    }

                    // Скорость воспроизведения
                    Menu {
                        ForEach(speeds, id: \.self) { rate in
                            Button {
                                controller.setRate(rate)
                                scheduleAutoHide()
                            } label: {
                                let label = rate == 1.0 ? "Обычная (1x)" : "\(String(format: "%g", rate))x"
                                if controller.playbackRate == rate {
                                    Label(label, systemImage: "checkmark")
                                } else {
                                    Text(label)
                                }
                            }
                        }
                    } label: {
                        Text("\(String(format: "%g", controller.playbackRate))x")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .frame(height: 38)
                            .kpGlass(in: Capsule())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                Spacer()

                // Центральные кнопки управления
                HStack(spacing: 42) {
                    Button {
                        controller.seekBy(-10)
                        scheduleAutoHide()
                    } label: {
                        Image(systemName: "gobackward.10")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(.white)
                    }

                    if controller.isBuffering {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(1.3)
                            .frame(width: 68, height: 68)
                            .kpGlass(in: Circle())
                    } else {
                        Button {
                            controller.togglePlayPause()
                            scheduleAutoHide()
                        } label: {
                            Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 40, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 68, height: 68)
                                .kpGlass(in: Circle())
                        }
                    }

                    Button {
                        controller.seekBy(10)
                        scheduleAutoHide()
                    } label: {
                        Image(systemName: "goforward.10")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }

                Spacer()

                // Нижняя шкала перемотки
                VStack(spacing: 8) {
                    Slider(
                        value: $sliderValue,
                        in: 0...max(controller.duration, 1),
                        onEditingChanged: { editing in
                            isDraggingSlider = editing
                            if !editing {
                                controller.seek(to: sliderValue)
                                scheduleAutoHide()
                            }
                        }
                    )
                    .tint(KPTheme.accentOrange)

                    HStack {
                        Text(formatTime(sliderValue))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.85))

                        Spacer()

                        if hasNextEpisode {
                            Button {
                                onNextEpisode()
                            } label: {
                                Label("Следующая серия", systemImage: "forward.end.fill")
                                    .font(.caption.bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .kpGlass(in: Capsule())
                            }
                        }

                        Spacer()

                        Text(formatTime(controller.duration))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 22)
            }
        }
    }

    private func scheduleAutoHide() {
        hideControlsTask?.cancel()
        hideControlsTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if controller.isPlaying && !isDraggingSlider {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        showControls = false
                    }
                }
            }
        }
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

// MARK: - Контроллер AVPlayer + AVPictureInPictureController

final class NativePlayerController: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    let player = AVPlayer()

    @Published var isPlaying = false
    @Published var isBuffering = true
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var playbackRate: Float = 1.0
    @Published var isPiPActive = false
    @Published var isPiPPossible = false
    @Published var availableQualities: [StreamQualityOption] = []
    @Published var selectedQualityLabel: String = "Авто"
    @Published var canUseAutoQuality: Bool = true

    let isPiPSupported = AVPictureInPictureController.isPictureInPictureSupported()

    var onProgress: ((Double, Double) -> Void)?
    var onPlaybackFailed: (() -> Void)?

    private var masterStreamURL: URL?
    private var activeStreamHeaders: [String: String]?
    private var usesMasterHLSVariants: Bool = false
    private var hlsVariantMaxSizes: [String: CGSize] = [:]
    private var selectedHLSMaxSize: CGSize = .zero
    private var pipController: AVPictureInPictureController?
    private var timeObserver: Any?
    private var cancellables = Set<AnyCancellable>()
    private var itemCancellables = Set<AnyCancellable>()
    private var notificationObservers: [NSObjectProtocol] = []
    private var qualityFetchTask: Task<Void, Never>?
    private var audioSelectionTask: Task<Void, Never>?
    private var pendingStartSeconds: Double = 0
    private var didFail = false

    override init() {
        super.init()
        configureAudioSession()
        player.isMuted = false
        player.volume = 1.0
        setupAudioNotifications()
        setupTimeObserver()
    }

    private func setupAudioNotifications() {
        let nc = NotificationCenter.default
        let intObs = nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let self,
                  let typeVal = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal),
                  type == .ended else { return }
            self.configureAudioSession()
            if self.isPlaying {
                self.player.playImmediately(atRate: self.playbackRate)
            }
        }
        let actObs = nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.configureAudioSession()
        }
        notificationObservers = [intObs, actObs]
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        try? session.setActive(true, options: [])
        player.isMuted = false
        player.volume = 1.0
    }

    func attach(to playerLayer: AVPlayerLayer) {
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect

        guard isPiPSupported, pipController == nil else { return }
        if let pip = AVPictureInPictureController(playerLayer: playerLayer) {
            pip.delegate = self
            pip.canStartPictureInPictureAutomaticallyFromInline = true
            self.pipController = pip

            pip.publisher(for: \.isPictureInPicturePossible)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] possible in
                    self?.isPiPPossible = possible
                }
                .store(in: &cancellables)
        }
    }

    func loadWithQualities(masterURL: URL, explicitQualities: [StreamQualityOption], headers: [String: String]?, startTime: Double) {
        qualityFetchTask?.cancel()
        audioSelectionTask?.cancel()
        masterStreamURL = masterURL
        activeStreamHeaders = headers
        hlsVariantMaxSizes = [:]
        selectedHLSMaxSize = .zero
        let pref = PlayerSettings.shared.preferredVideoQuality

        // Явные отдельные URL (Turbo MP4, AniLibria, Kodik) — каждый файл уже содержит и видео, и аудио.
        if explicitQualities.count > 1 {
            usesMasterHLSVariants = false
            canUseAutoQuality = false
            availableQualities = explicitQualities
            let chosen: StreamQualityOption
            if pref != "auto", let targetH = Int(pref) {
                chosen = explicitQualities.min(by: { abs($0.height - targetH) < abs($1.height - targetH) }) ?? explicitQualities[0]
            } else {
                chosen = explicitQualities[0]
            }
            selectedQualityLabel = chosen.label
            load(url: chosen.url, headers: headers, startTime: startTime)
            return
        }

        // Для HLS master.m3u8 (Veoveo / Collaps / RuTube) НЕ переключаем URL на отдельный variant
        // (index-v1.m3u8), т.к. аудиодорожки лежат отдельно в #EXT-X-MEDIA:TYPE=AUDIO.
        // Вместо этого используем item.preferredMaximumResolution — звук и субтитры всегда сохраняются!
        usesMasterHLSVariants = true
        canUseAutoQuality = true
        availableQualities = explicitQualities
        selectedQualityLabel = "Авто"
        load(url: masterURL, headers: headers, startTime: startTime)

        qualityFetchTask = Task { [weak self] in
            let parsed = await Self.fetchHLSVariants(from: masterURL, headers: headers)
            guard !Task.isCancelled, !parsed.isEmpty else { return }
            await MainActor.run {
                guard let self, self.masterStreamURL == masterURL else { return }
                self.availableQualities = parsed.map(\.option)
                var sizes: [String: CGSize] = [:]
                for entry in parsed {
                    sizes[entry.option.label] = CGSize(width: entry.width, height: entry.height)
                }
                self.hlsVariantMaxSizes = sizes
                let savedPref = PlayerSettings.shared.preferredVideoQuality
                if savedPref != "auto", let targetH = Int(savedPref),
                   let match = parsed.min(by: { abs($0.option.height - targetH) < abs($1.option.height - targetH) }) {
                    self.selectQuality(match.option, savePreference: false)
                }
            }
        }
    }

    func selectQuality(_ option: StreamQualityOption?, savePreference: Bool = true) {
        // Для HLS master.m3u8 переключаем разрешение через preferredMaximumResolution —
        // без перезагрузки потока и БЕЗ потери отдельной аудиодорожки!
        if usesMasterHLSVariants {
            if let option {
                selectedQualityLabel = option.label
                if savePreference {
                    PlayerSettings.shared.preferredVideoQuality = String(option.height)
                }
                let size = hlsVariantMaxSizes[option.label] ?? CGSize(width: max(option.height * 16 / 9, 1280), height: option.height)
                selectedHLSMaxSize = size
                player.currentItem?.preferredMaximumResolution = size
            } else {
                selectedQualityLabel = "Авто"
                if savePreference {
                    PlayerSettings.shared.preferredVideoQuality = "auto"
                }
                selectedHLSMaxSize = .zero
                player.currentItem?.preferredMaximumResolution = .zero
            }
            return
        }

        let resume = currentTime > 1 ? currentTime : pendingStartSeconds
        if let option {
            selectedQualityLabel = option.label
            if savePreference {
                PlayerSettings.shared.preferredVideoQuality = String(option.height)
            }
            load(url: option.url, headers: activeStreamHeaders, startTime: resume)
        } else {
            selectedQualityLabel = "Авто"
            if savePreference {
                PlayerSettings.shared.preferredVideoQuality = "auto"
            }
            if let master = masterStreamURL {
                load(url: master, headers: activeStreamHeaders, startTime: resume)
            }
        }
    }

    private struct ParsedHLSVariant {
        let option: StreamQualityOption
        let width: Int
        let height: Int
    }

    private static func fetchHLSVariants(from masterURL: URL, headers: [String: String]?) async -> [ParsedHLSVariant] {
        var req = URLRequest(url: masterURL)
        req.timeoutInterval = 10
        headers?.forEach { k, v in req.setValue(v, forHTTPHeaderField: k) }
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let text = String(data: data, encoding: .utf8),
              text.contains("#EXT-X-STREAM-INF") else { return [] }

        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var variants: [(width: Int, height: Int, bandwidth: Int, url: URL)] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if line.hasPrefix("#EXT-X-STREAM-INF") {
                var width = 0
                var height = 0
                var bandwidth = 0
                if let resRange = line.range(of: #"RESOLUTION=(\d+)x(\d+)"#, options: .regularExpression) {
                    let parts = String(line[resRange])
                        .replacingOccurrences(of: "RESOLUTION=", with: "")
                        .components(separatedBy: "x")
                    if parts.count == 2 {
                        width = Int(parts[0]) ?? 0
                        height = Int(parts[1]) ?? 0
                    }
                }
                if let bwRange = line.range(of: #"BANDWIDTH=(\d+)"#, options: .regularExpression) {
                    let numStr = String(line[bwRange]).replacingOccurrences(of: "BANDWIDTH=", with: "")
                    bandwidth = Int(numStr) ?? 0
                }
                var j = i + 1
                while j < lines.count && (lines[j].isEmpty || lines[j].hasPrefix("#")) { j += 1 }
                if j < lines.count, let rel = URL(string: lines[j], relativeTo: masterURL)?.absoluteURL, height > 0 {
                    variants.append((width > 0 ? width : height * 16 / 9, height, bandwidth, rel))
                }
                i = j + 1
            } else {
                i += 1
            }
        }
        var seen = Set<Int>()
        return variants
            .sorted { $0.height != $1.height ? $0.height > $1.height : $0.bandwidth > $1.bandwidth }
            .compactMap { v in
                guard seen.insert(v.height).inserted else { return nil }
                return ParsedHLSVariant(
                    option: StreamQualityOption(label: "\(v.height)p", height: v.height, url: v.url),
                    width: v.width,
                    height: v.height
                )
            }
    }

    /// Автоматически выбираем русскую аудиодорожку (предпочитая AAC вместо AC3,
    /// чтобы звук гарантированно работал на динамиках iPhone и по Bluetooth).
    private func selectPreferredRussianAudio(in item: AVPlayerItem) {
        audioSelectionTask?.cancel()
        audioSelectionTask = Task { [weak item] in
            guard let item else { return }
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .audible) else { return }
            let options = group.options
            guard options.count > 1 else { return }

            func score(_ opt: AVMediaSelectionOption) -> Int {
                let name = opt.displayName.lowercased()
                let lang = (opt.extendedLanguageTag ?? "").lowercased()
                let isRu = lang.hasPrefix("ru") ||
                    name.contains("(rus)") || name.contains("(ru)") ||
                    name.range(of: #"[а-яё]"#, options: .regularExpression) != nil
                var s = 0
                if name.contains("ukr") || name.contains("укр") || lang.hasPrefix("uk") { s -= 300 }
                if name.contains("(eng)") || name.contains("(de)") || name.contains("(fr)") ||
                    name.contains("(es)") || name.contains("(pt)") || name.contains("(it)") ||
                    name.contains("(jp)") || name.contains("(ja)") || name.contains("оригинал") { s -= 250 }
                if isRu { s += 200 }
                if name.contains("дубляж") || name.contains("дублир") { s += 60 }
                else if name.contains("многогол") || name.contains("lostfilm") || name.contains("tvshows") ||
                    name.contains("jaskier") || name.contains("кубик") || name.contains("hdrezka") { s += 40 }
                if name.contains("ac3") || name.contains("eac3") || name.contains("dts") { s -= 80 }
                return s
            }

            guard let best = options.max(by: { score($0) < score($1) }), score(best) > 0 else { return }
            await MainActor.run {
                guard item.status != .failed else { return }
                item.select(best, in: group)
            }
        }
    }

    func load(url: URL, headers: [String: String]?, startTime: Double) {
        itemCancellables.removeAll()
        didFail = false
        isBuffering = true
        pendingStartSeconds = startTime

        configureAudioSession()

        let asset: AVURLAsset
        if let headers, !headers.isEmpty {
            var options: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": headers]
            if let cookieHeader = headers["Cookie"], !cookieHeader.isEmpty,
               let host = url.host, !host.isEmpty {
                let cookies: [HTTPCookie] = cookieHeader.split(separator: ";").compactMap { part in
                    let kv = part.split(separator: "=", maxSplits: 1)
                    guard kv.count == 2 else { return nil }
                    let name = kv[0].trimmingCharacters(in: .whitespaces)
                    let value = kv[1].trimmingCharacters(in: .whitespaces)
                    guard !name.isEmpty else { return nil }
                    return HTTPCookie(properties: [
                        .name: name,
                        .value: value,
                        .domain: host,
                        .path: "/",
                        .version: 0
                    ])
                }
                if !cookies.isEmpty {
                    options["AVURLAssetHTTPCookiesKey"] = cookies
                }
            }
            asset = AVURLAsset(url: url, options: options)
        } else {
            asset = AVURLAsset(url: url)
        }

        let item = AVPlayerItem(asset: asset)
        if usesMasterHLSVariants && selectedHLSMaxSize != .zero {
            item.preferredMaximumResolution = selectedHLSMaxSize
        }

        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                switch status {
                case .readyToPlay:
                    self.isBuffering = false
                    let dur = item.duration.seconds
                    if dur.isFinite && dur > 0 {
                        self.duration = dur
                    }
                    self.selectPreferredRussianAudio(in: item)
                    if self.pendingStartSeconds > 3 {
                        self.seek(to: self.pendingStartSeconds)
                        self.pendingStartSeconds = 0
                    }
                    self.configureAudioSession()
                    self.player.playImmediately(atRate: self.playbackRate)
                    self.isPlaying = true
                case .failed:
                    self.isBuffering = false
                    if !self.didFail {
                        self.didFail = true
                        self.onPlaybackFailed?()
                    }
                default:
                    break
                }
            }
            .store(in: &itemCancellables)

        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                self.isBuffering = (status == .waitingToPlayAtSpecifiedRate)
                self.isPlaying = (status == .playing)
            }
            .store(in: &itemCancellables)

        player.replaceCurrentItem(with: item)
        player.play()
    }

    func togglePlayPause() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            configureAudioSession()
            player.playImmediately(atRate: playbackRate)
            isPlaying = true
        }
    }

    func setRate(_ rate: Float) {
        playbackRate = rate
        if isPlaying {
            player.rate = rate
        }
    }

    func seek(to seconds: Double) {
        let clamped = max(0, min(seconds, duration > 0 ? duration : seconds))
        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = clamped
    }

    func seekBy(_ delta: Double) {
        seek(to: currentTime + delta)
    }

    func togglePiP() {
        guard let pip = pipController else { return }
        if pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        } else if pip.isPictureInPicturePossible {
            pip.startPictureInPicture()
        }
    }

    func stopPiP() {
        if pipController?.isPictureInPictureActive == true {
            pipController?.stopPictureInPicture()
        }
    }

    func cleanup() {
        qualityFetchTask?.cancel()
        qualityFetchTask = nil
        audioSelectionTask?.cancel()
        audioSelectionTask = nil
        for obs in notificationObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        notificationObservers.removeAll()
        player.pause()
        if let observer = timeObserver {
            player.removeTimeObserver(observer)
            timeObserver = nil
        }
        itemCancellables.removeAll()
        cancellables.removeAll()
        player.replaceCurrentItem(with: nil)
    }

    private func setupTimeObserver() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self else { return }
            let sec = time.seconds
            guard sec.isFinite && sec >= 0 else { return }
            self.currentTime = sec

            if let itemDur = self.player.currentItem?.duration.seconds, itemDur.isFinite && itemDur > 0 {
                self.duration = itemDur
                self.onProgress?(sec, itemDur)
            }
        }
    }

    // MARK: - AVPictureInPictureControllerDelegate

    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async { self.isPiPActive = true }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async { self.isPiPActive = false }
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(true)
    }
}

// MARK: - UIView с AVPlayerLayer

private struct PlayerLayerRepresentable: UIViewRepresentable {
    let controller: NativePlayerController

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.backgroundColor = .black
        controller.attach(to: view.playerLayer)
        return view
    }

    func updateUIView(_ uiView: PlayerLayerView, context: Context) {
        if uiView.playerLayer.player !== controller.player {
            controller.attach(to: uiView.playerLayer)
        }
    }
}

private final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}