import SwiftUI
import SwiftData

struct UniversalPlayerView: View {
    let request: PlaybackRequest
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @Query private var moderationRules: [MediaModerationRule]
    @State private var settings = PlayerSettings.shared

    @State private var currentSeason: Int
    @State private var currentEpisode: Int
    @State private var currentEpisodeTitle: String
    @State private var currentVoiceoverName: String
    @State private var currentStreamURL: URL
    @State private var currentIsDirectStream: Bool
    @State private var currentSeconds: Double
    @State private var totalDuration: Double = 0

    @State private var loadedVoiceovers: [VoiceoverOption]

    @State private var isResolving = false
    @State private var didCompleteInitialResolve = false
    @State private var resolvedVideos: [ResolvedVideo] = []
    @State private var selectedVideoIndex = 0
    @State private var resolveNonce = UUID()

    // Перехваченный поток со стороннего сайта (Бесстыжие, Декстер и др.)
    @State private var interceptedStreamURL: URL? = nil
    @State private var interceptedStreamHeaders: [String: String]? = nil
    @State private var failedInterceptedURLs: Set<String> = []

    // Прямой поток, найденный заранее по ссылке (VK, RuTube, страница сайта-источника),
    // чтобы открыть видео сразу во встроенном AVPlayer, а не на чужом сайте.
    @State private var preResolvedStream: ResolvedStreamLink? = nil
    @State private var preResolvedStreamKey: String? = nil
    @State private var resolvedLinkAttempt: String? = nil
    @State private var failedPreResolvedURLs: Set<String> = []

    @State private var showModerationSheet = false
    @State private var seekCommand: SeekCommand?
    @State private var introSkipped = false
    @State private var statusBannerText: String?

    @State private var autoNextCountdown: Int? = nil
    @State private var autoNextCancelled = false

    init(request: PlaybackRequest) {
        self.request = request
        _currentSeason = State(initialValue: request.season)
        _currentEpisode = State(initialValue: request.episode)
        _currentEpisodeTitle = State(initialValue: request.episodeTitle)
        _currentVoiceoverName = State(initialValue: request.voiceoverName)
        _currentStreamURL = State(initialValue: request.streamURL)
        _currentIsDirectStream = State(initialValue: request.isDirectStream)
        _currentSeconds = State(initialValue: request.startTimeSeconds)
        _loadedVoiceovers = State(initialValue: request.allVoiceovers)
    }

    private var currentContentKey: String {
        request.media.isSeries
            ? "\(request.media.normalizedKey)_s\(currentSeason)_e\(currentEpisode)"
            : request.media.normalizedKey
    }

    private var seriesRule: MediaModerationRule? {
        moderationRules.first { $0.mediaKey == request.media.normalizedKey }
    }

    private var episodeRule: MediaModerationRule? {
        moderationRules.first { $0.mediaKey == currentContentKey }
    }

    private var activeSourcePreference: MediaSourcePreference {
        if let rule = seriesRule, rule.preferredSource != .auto {
            return rule.preferredSource
        }
        return settings.defaultSource
    }

    private var activeCustomLink: (url: URL, isDirect: Bool)? {
        guard let raw = episodeRule?.customURLString else { return nil }
        return VideoLinkConverter.normalize(input: raw)
    }

    private var episodeResolveKey: String {
        "\(currentVoiceoverName)_\(currentSeason)_\(currentEpisode)_\(activeSourcePreference.rawValue)_\(resolveNonce.uuidString)"
    }

    private var activeVideo: ResolvedVideo? {
        resolvedVideos.indices.contains(selectedVideoIndex) ? resolvedVideos[selectedVideoIndex] : nil
    }

    private var isCustomOverrideSite: Bool {
        activeCustomLink != nil || (activeVideo?.id.hasPrefix("override_") == true)
    }

    /// Ссылка, которую нужно превратить в прямой поток до показа веб-плеера:
    /// ручная ссылка (не .m3u8/.mp4) или сайт-оверрайд для конкретного тайтла.
    private var externalLinkToResolve: URL? {
        if let custom = activeCustomLink {
            return custom.isDirect ? nil : custom.url
        }
        if let video = activeVideo, video.id.hasPrefix("override_"), video.directStreamURL == nil {
            return video.embedURL
        }
        return nil
    }

    private var externalLinkKey: String {
        guard let url = externalLinkToResolve else { return "none" }
        return "\(url.absoluteString)|s\(currentSeason)e\(currentEpisode)|\(resolveNonce.uuidString)"
    }

    private var needsExternalLinkResolution: Bool {
        externalLinkToResolve != nil && resolvedLinkAttempt != externalLinkKey
    }

    /// Показываем экран загрузки только пока нет готового потока.
    /// Как только прямой поток найден, сразу открываем плеер и не держим его
    /// под спиннером, даже если в фоне ещё идёт поиск других источников.
    private var showsLoadingScreen: Bool {
        if resolvedDirectURL != nil { return false }
        if needsExternalLinkResolution { return true }
        if isResolving { return true }
        if !didCompleteInitialResolve && activeCustomLink == nil && !currentIsDirectStream {
            return true
        }
        return false
    }

    private var resolvedDirectURL: URL? {
        // Ручная ссылка важнее автоматически найденного источника (даже если у серии есть прямой HLS).
        if let custom = activeCustomLink {
            if custom.isDirect { return custom.url }
            if let stream = preResolvedStream, preResolvedStreamKey == externalLinkKey { return stream.url }
            return interceptedStreamURL
        }
        if currentIsDirectStream { return currentStreamURL }
        if let stream = preResolvedStream, preResolvedStreamKey == externalLinkKey { return stream.url }
        if let direct = activeVideo?.directStreamURL { return direct }
        return interceptedStreamURL
    }

    private var directStreamHeaders: [String: String]? {
        guard let directURL = resolvedDirectURL else { return nil }
        if let stream = preResolvedStream, preResolvedStreamKey == externalLinkKey, stream.url == directURL {
            return stream.headers
        }
        if directURL == interceptedStreamURL {
            return interceptedStreamHeaders
        }
        if let custom = activeCustomLink, custom.isDirect, custom.url == directURL {
            let headers = StreamLinkResolver.defaultHeaders(for: directURL)
            return headers.count > 1 ? headers : nil
        }
        if let video = activeVideo, video.directStreamURL == directURL, let customHeaders = video.streamHeaders {
            return customHeaders
        }
        if let video = activeVideo, video.directStreamURL == directURL, video.id.hasPrefix("rt_") {
            return StreamLinkResolver.defaultHeaders(for: directURL)
        }
        return nil
    }

    private var subtitle: String {
        if request.media.isSeries {
            return "С\(currentSeason) Э\(currentEpisode) • \(currentVoiceoverName)"
        }
        return currentVoiceoverName
    }

    private var currentEpisodeVoiceovers: [VoiceoverStreamOption] {
        let mapped: [VoiceoverStreamOption] = loadedVoiceovers.compactMap { vo in
            let s = vo.seasons.first(where: { $0.id == currentSeason }) ?? vo.seasons.first
            let ep = s?.episodes.first(where: { $0.id == currentEpisode }) ?? s?.episodes.first
            guard let ep else { return nil }
            return VoiceoverStreamOption(
                id: vo.id,
                name: vo.name,
                streamURL: ep.streamURL,
                isDirectStream: ep.isDirectStream
            )
        }
        return mapped.isEmpty ? request.availableVoiceovers : mapped
    }

    private var nextEpisodeTarget: (season: Int, episode: EpisodeOption)? {
        guard request.media.isSeries,
              let vo = loadedVoiceovers.first(where: { $0.name == currentVoiceoverName }) ?? loadedVoiceovers.first else {
            return nil
        }

        if let seasonObj = vo.seasons.first(where: { $0.id == currentSeason }),
           let nextEp = seasonObj.episodes.first(where: { $0.id == currentEpisode + 1 }) {
            return (currentSeason, nextEp)
        }

        if let nextSeason = vo.seasons.first(where: { $0.id == currentSeason + 1 }),
           let firstEp = nextSeason.episodes.first {
            return (nextSeason.id, firstEp)
        }

        return nil
    }

    private var shouldShowSkipIntroButton: Bool {
        guard settings.skipIntroEnabled, !introSkipped, totalDuration > 0 else { return false }
        let introEnd = Double(settings.introDurationSeconds)
        return currentSeconds >= 2 && currentSeconds < introEnd && totalDuration > introEnd + 30
    }

    private var shouldShowNextEpisodeOverlay: Bool {
        guard nextEpisodeTarget != nil, totalDuration > 0 else { return false }
        let threshold = settings.skipOutroEnabled ? Double(settings.outroDurationSeconds) : 30.0
        let remaining = totalDuration - currentSeconds
        return remaining <= threshold && remaining >= 0
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if showsLoadingScreen {
                VStack(spacing: 14) {
                    ProgressView()
                        .tint(KPTheme.accentOrange)
                        .scaleEffect(1.3)
                    Text("Ищем видео (\(subtitle))...")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                    Button("Отмена") { dismiss() }
                        .font(.caption.bold())
                        .foregroundStyle(KPTheme.textSecondary)
                        .padding(.top, 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.ignoresSafeArea())
            } else if let directURL = resolvedDirectURL {
                CustomApplePlayerView(
                    url: directURL,
                    title: request.media.title,
                    subtitle: subtitle,
                    episodeKey: "\(currentSeason)_\(currentEpisode)",
                    startTimeSeconds: currentSeconds,
                    seekCommand: seekCommand,
                    availableVoiceovers: currentEpisodeVoiceovers,
                    currentVoiceoverName: currentVoiceoverName,
                    hasNextEpisode: nextEpisodeTarget != nil,
                    headers: directStreamHeaders,
                    qualityOptions: activeVideo?.qualityOptions ?? [],
                    onPlaybackFailed: {
                        if directURL == interceptedStreamURL {
                            failedInterceptedURLs.insert(directURL.absoluteString)
                            interceptedStreamURL = nil
                            interceptedStreamHeaders = nil
                            showTemporaryBanner("Поток защищён сайтом, открываем веб-плеер")
                        } else if let stream = preResolvedStream,
                                  preResolvedStreamKey == externalLinkKey,
                                  stream.url == directURL {
                            failedPreResolvedURLs.insert(directURL.absoluteString)
                            preResolvedStream = nil
                            preResolvedStreamKey = nil
                            resolvedLinkAttempt = externalLinkKey
                            showTemporaryBanner("Поток защищён сайтом, открываем веб-плеер")
                        } else if let video = activeVideo,
                                  video.directStreamURL == directURL,
                                  // Сначала пробуем следующий прямой поток — например, Turbo MP4 после Veoveo HLS
        let idx = resolvedVideos.firstIndex(where: { $0.id == video.id }) {
                            // Сначала пробуем следующий прямой поток (например, Turbo MP4 после Veoveo HLS)
                            if let nextDirectIdx = resolvedVideos.indices.first(where: {
                                $0 > selectedVideoIndex && resolvedVideos[$0].directStreamURL != nil
                            }) {
                                selectedVideoIndex = nextDirectIdx
                                showTemporaryBanner("Переключили на резервный источник (\(resolvedVideos[nextDirectIdx].sourceName))")
                            } else {
                                // Прямой HLS не открылся в AVPlayer — оставляем то же видео,
                                // но без directStreamURL, чтобы открылся веб-плеер с embed-страницей.
                                resolvedVideos[idx] = ResolvedVideo(
                                    id: video.id,
                                    sourceName: video.sourceName,
                                    title: video.title,
                                    durationSeconds: video.durationSeconds,
                                    embedURL: video.embedURL,
                                    directStreamURL: nil,
                                    score: video.score
                                )
                                showTemporaryBanner("Поток не открылся, пробуем веб-плеер")
                            }
                        }
                    },
                    onSwitchVoiceover: { switchVoiceover(to: $0) },
                    onNextEpisode: { if let next = nextEpisodeTarget { goToNextEpisode(next) } },
                    onDismiss: { dismiss() }
                ) { current, duration in
                    handleProgressUpdate(current: current, duration: duration)
                }
            } else if let custom = activeCustomLink, !custom.isDirect {
                VStack(spacing: 0) {
                    compactControlBar
                    AdBlockWebPlayerView(
                        url: custom.url,
                        season: currentSeason,
                        episode: currentEpisode,
                        enableStreamSniffer: true,
                        startTimeSeconds: currentSeconds,
                        seekCommand: seekCommand,
                        onDirectStreamFound: { streamURL, headers in
                            acceptInterceptedStream(streamURL, headers: headers)
                        }
                    ) { current, duration in
                        handleProgressUpdate(current: current, duration: duration)
                    }
                    .id("custom_\(custom.url.absoluteString)_\(currentSeason)_\(currentEpisode)")
                }
            } else if let video = activeVideo {
                VStack(spacing: 0) {
                    compactControlBar
                    AdBlockWebPlayerView(
                        url: video.embedURL,
                        season: currentSeason,
                        episode: currentEpisode,
                        enableStreamSniffer: isCustomOverrideSite,
                        startTimeSeconds: currentSeconds,
                        seekCommand: seekCommand,
                        onDirectStreamFound: { streamURL, headers in
                            acceptInterceptedStream(streamURL, headers: headers)
                        }
                    ) { current, duration in
                        handleProgressUpdate(current: current, duration: duration)
                    }
                    .id("\(video.id)_\(currentSeason)_\(currentEpisode)")
                }
            } else {
                notFoundPlaceholder
            }

            VStack {
                if let banner = statusBannerText {
                    Text(banner)
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .kpGlass(in: Capsule())
                        .transition(.opacity)
                        .padding(.top, 56)
                }

                Spacer()

                HStack {
                    Spacer()
                    VStack(alignment: .trailing, spacing: 12) {
                        if shouldShowSkipIntroButton {
                            Button { skipIntroNow() } label: {
                                HStack(spacing: 8) {
                                    Text("Пропустить заставку")
                                    Image(systemName: "forward.fill")
                                }
                                .font(.subheadline.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 12)
                                .kpGlass(in: Capsule())
                                .overlay(Capsule().stroke(.white.opacity(0.25), lineWidth: 1))
                            }
                        }

                        if shouldShowNextEpisodeOverlay, let next = nextEpisodeTarget {
                            nextEpisodeCard(next: next)
                        }
                    }
                    .padding(.trailing, 20)
                    .padding(.bottom, 74)
                }
            }
        }
        .sheet(isPresented: $showModerationSheet) {
            ReportAndFixSheet(
                media: request.media,
                season: currentSeason,
                episode: currentEpisode,
                voiceover: currentVoiceoverName,
                activeVideo: activeVideo,
                currentSourcePreference: activeSourcePreference,
                currentCustomURL: episodeRule?.customURLString,
                onChangeSource: { newSource in saveSourcePreference(newSource) },
                onBlockCurrentVideo: { blockCurrentVideo() },
                onSaveCustomURL: { rawURL in saveCustomEpisodeURL(rawURL) }
            )
            .presentationDetents([.medium, .large])
        }
        .task {
            if loadedVoiceovers.isEmpty {
                loadedVoiceovers = await SearchAggregator.shared.fetchVoiceovers(for: request.media)
            }
        }
        .task(id: episodeResolveKey) {
            await resolveAutomatically()
        }
        .task(id: externalLinkKey) {
            await resolveExternalLinkIfNeeded()
        }
        .task(id: autoNextCountdown) {
            guard let count = autoNextCountdown else { return }
            if count <= 0 {
                if let next = nextEpisodeTarget { goToNextEpisode(next) }
                return
            }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled, autoNextCountdown == count, !autoNextCancelled {
                autoNextCountdown = count - 1
            }
        }
    }

    private func acceptInterceptedStream(_ streamURL: URL, headers: [String: String]) {
        guard !failedInterceptedURLs.contains(streamURL.absoluteString),
              interceptedStreamURL == nil else { return }

        interceptedStreamHeaders = headers
        interceptedStreamURL = streamURL
        showTemporaryBanner("Поток найден — открываем наш плеер")
    }

    private var compactControlBar: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .kpGlass(in: Circle())
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(request.media.title)
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(KPTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer()

            Button { showModerationSheet = true } label: {
                Image(systemName: "flag.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(KPTheme.accentOrangeLight)
                    .frame(width: 32, height: 32)
                    .kpGlass(in: Circle())
            }

            if resolvedVideos.count > 1 && activeCustomLink == nil {
                Menu {
                    ForEach(Array(resolvedVideos.enumerated()), id: \.element.id) { index, video in
                        Button {
                            selectedVideoIndex = index
                        } label: {
                            let label = "\(video.sourceName): \(video.title) (\(video.formattedDuration))"
                            if index == selectedVideoIndex {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                } label: {
                    Text("\(selectedVideoIndex + 1)/\(resolvedVideos.count)")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .kpGlass(in: Capsule())
                }
            }

            if let next = nextEpisodeTarget {
                Button { goToNextEpisode(next) } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .kpGlass(in: Circle())
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.black)
    }

    private var notFoundPlaceholder: some View {
        VStack(spacing: 14) {
            Image(systemName: "film.stack")
                .font(.system(size: 42))
                .foregroundStyle(KPTheme.accentOrange)
            Text("Полное видео не найдено")
                .font(.headline)
                .foregroundStyle(.white)
            Text("Попробуйте сменить озвучку, переключить площадку или вставить ссылку.")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)

            HStack(spacing: 12) {
                Button("Закрыть") { dismiss() }
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .kpGlass(in: Capsule())

                Button { showModerationSheet = true } label: {
                    Label("Исправить", systemImage: "flag.fill")
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .background(KPTheme.orangeGradient, in: Capsule())
                }
            }
        }
    }

    private func nextEpisodeCard(next: (season: Int, episode: EpisodeOption)) -> some View {
        HStack(spacing: 10) {
            if autoNextCountdown != nil {
                Button {
                    autoNextCancelled = true
                    autoNextCountdown = nil
                } label: {
                    Text("Отмена")
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .kpGlass(in: Capsule())
                }
            }

            Button { goToNextEpisode(next) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "play.fill")
                    if let sec = autoNextCountdown {
                        Text("Следующая (С\(next.season) Э\(next.episode.id)) • \(sec)")
                    } else {
                        Text("Следующая серия (С\(next.season) Э\(next.episode.id))")
                    }
                }
                .font(.subheadline.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(KPTheme.orangeGradient, in: Capsule())
            }
        }
    }

    private func fetchOrCreateRule(for key: String) -> MediaModerationRule {
        let targetKey = key
        let descriptor = FetchDescriptor<MediaModerationRule>(
            predicate: #Predicate { $0.mediaKey == targetKey }
        )
        if let existing = try? modelContext.fetch(descriptor).first { return existing }
        let created = MediaModerationRule(mediaKey: targetKey)
        modelContext.insert(created)
        return created
    }

    private func saveSourcePreference(_ pref: MediaSourcePreference) {
        let rule = fetchOrCreateRule(for: request.media.normalizedKey)
        rule.preferredSource = pref
        rule.updatedAt = .now
        try? modelContext.save()
        resolveNonce = UUID()
        showTemporaryBanner("Источник: \(pref.title)")
    }

    private func blockCurrentVideo() {
        guard let bad = activeVideo else { return }
        let rule = fetchOrCreateRule(for: currentContentKey)
        rule.addBlockedVideoId(bad.id)
        try? modelContext.save()

        resolvedVideos.removeAll { $0.id == bad.id }
        selectedVideoIndex = 0
        showTemporaryBanner("Видео скрыто, переключили на следующее")
    }

    private func saveCustomEpisodeURL(_ rawURL: String?) {
        let rule = fetchOrCreateRule(for: currentContentKey)
        rule.customURLString = rawURL
        rule.updatedAt = .now
        try? modelContext.save()
        interceptedStreamURL = nil
        interceptedStreamHeaders = nil
        preResolvedStream = nil
        preResolvedStreamKey = nil
        failedPreResolvedURLs.removeAll()
        resolveNonce = UUID()
        if rawURL == nil {
            showTemporaryBanner("Ручная ссылка сброшена")
        } else {
            showTemporaryBanner("Ссылка сохранена — открываем во встроенном плеере")
        }
    }

    @MainActor
    private func resolveExternalLinkIfNeeded() async {
        let key = externalLinkKey
        guard let target = externalLinkToResolve else {
            preResolvedStream = nil
            preResolvedStreamKey = nil
            resolvedLinkAttempt = nil
            return
        }

        if failedPreResolvedURLs.contains(target.absoluteString) {
            preResolvedStream = nil
            preResolvedStreamKey = nil
            resolvedLinkAttempt = key
            return
        }

        if preResolvedStreamKey != key {
            preResolvedStream = nil
            preResolvedStreamKey = nil
            interceptedStreamURL = nil
            interceptedStreamHeaders = nil
        }

        let season = currentSeason
        let episode = currentEpisode
        let resolved = await resolveStreamLinkWithTimeout(target, season: season, episode: episode)
        if Task.isCancelled { return }
        guard key == externalLinkKey else { return }

        if let resolved, !failedPreResolvedURLs.contains(resolved.url.absoluteString) {
            preResolvedStream = resolved
            preResolvedStreamKey = key
        } else {
            preResolvedStream = nil
            preResolvedStreamKey = nil
        }
        resolvedLinkAttempt = key
    }

    private func resolveStreamLinkWithTimeout(_ url: URL, season: Int, episode: Int) async -> ResolvedStreamLink? {
        await withTaskGroup(of: ResolvedStreamLink?.self) { group in
            group.addTask {
                await StreamLinkResolver.resolve(url: url, season: season, episode: episode)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(15))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    @MainActor
    private func resolveAutomatically() async {
        interceptedStreamURL = nil
        interceptedStreamHeaders = nil
        didCompleteInitialResolve = false

        if request.media.normalizedKey.hasPrefix("rtmovie_"),
           !request.media.isSeries,
           activeCustomLink == nil {
            resolvedVideos = [
                ResolvedVideo(
                    id: request.media.normalizedKey,
                    sourceName: "RuTube",
                    title: request.media.title,
                    durationSeconds: 5400,
                    embedURL: request.media.pageURL,
                    directStreamURL: nil,
                    score: 500
                )
            ]
            isResolving = false
            didCompleteInitialResolve = true
            return
        }

        guard !currentIsDirectStream, activeCustomLink == nil else {
            resolvedVideos = []
            selectedVideoIndex = 0
            isResolving = false
            didCompleteInitialResolve = true
            return
        }

        isResolving = true
        selectedVideoIndex = 0
        resolvedVideos = []

        let blocked = episodeRule?.blockedVideoIds ?? []
        let isAnime = request.media.normalizedKey.hasPrefix("anilibria_") ||
            request.media.normalizedKey.hasPrefix("shiki_") ||
            request.media.normalizedKey.hasPrefix("builtin_a") ||
            request.media.genre.lowercased().contains("аниме")

        resolvedVideos = await AutoStreamResolver.resolve(
            title: request.media.title,
            originalTitle: request.media.originalTitle,
            year: request.media.year,
            isSeries: request.media.isSeries,
            isAnime: isAnime,
            season: currentSeason,
            episode: currentEpisode,
            voiceover: currentVoiceoverName,
            preferredSource: activeSourcePreference,
            blockedIds: blocked,
            normalizedKey: request.media.normalizedKey,
            kinopoiskId: extractKinopoiskId(from: request.media)
        )

        isResolving = false
        didCompleteInitialResolve = true
    }

    private func extractKinopoiskId(from media: MediaSearchResult) -> Int? {
        if media.normalizedKey.hasPrefix("kp_"),
           let id = Int(media.normalizedKey.dropFirst(3)) {
            return id
        }
        if let posterStr = media.posterURL?.absoluteString,
           let regex = try? NSRegularExpression(pattern: #"/kp/(\d+)\.(?:jpg|jpeg|png|webp)"#, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: posterStr, range: NSRange(posterStr.startIndex..., in: posterStr)),
           let r = Range(match.range(at: 1), in: posterStr) {
            return Int(posterStr[r])
        }
        return nil
    }

    private func handleProgressUpdate(current: Double, duration: Double) {
        currentSeconds = current
        totalDuration = duration
        saveProgress(current: current, duration: duration)

        if settings.skipIntroEnabled, settings.autoSkipIntro, !introSkipped {
            let introEnd = Double(settings.introDurationSeconds)
            if current >= 2 && current < introEnd && duration > introEnd + 30 {
                skipIntroNow(showBanner: true)
            }
        }

        if settings.autoPlayNextEpisode, !autoNextCancelled, autoNextCountdown == nil, nextEpisodeTarget != nil {
            let threshold = settings.skipOutroEnabled ? Double(settings.outroDurationSeconds) : 15.0
            let remaining = duration - current
            if remaining <= threshold && remaining >= 0 {
                autoNextCountdown = 5
            }
        }
    }

    private func skipIntroNow(showBanner: Bool = false) {
        introSkipped = true
        let target = Double(settings.introDurationSeconds)
        seekCommand = SeekCommand(seconds: target)
        currentSeconds = target
        if showBanner { showTemporaryBanner("Заставка пропущена") }
    }

    private func goToNextEpisode(_ target: (season: Int, episode: EpisodeOption)) {
        autoNextCountdown = nil
        autoNextCancelled = false
        introSkipped = false
        totalDuration = 0
        currentSeconds = 0
        interceptedStreamURL = nil
        interceptedStreamHeaders = nil
        didCompleteInitialResolve = false

        currentSeason = target.season
        currentEpisode = target.episode.id
        currentEpisodeTitle = target.episode.title
        currentStreamURL = target.episode.streamURL
        currentIsDirectStream = target.episode.isDirectStream

        showTemporaryBanner("С\(target.season) Э\(target.episode.id) — \(target.episode.title)")
    }

    private func switchVoiceover(to option: VoiceoverStreamOption) {
        guard option.name != currentVoiceoverName else { return }
        interceptedStreamURL = nil
        interceptedStreamHeaders = nil
        didCompleteInitialResolve = false
        currentVoiceoverName = option.name
        currentStreamURL = option.streamURL
        currentIsDirectStream = option.isDirectStream
    }

    private func showTemporaryBanner(_ text: String) {
        withAnimation { statusBannerText = text }
        Task {
            try? await Task.sleep(for: .seconds(4))
            await MainActor.run {
                if statusBannerText == text {
                    withAnimation { statusBannerText = nil }
                }
            }
        }
    }

    private func saveProgress(current: Double, duration: Double) {
        let key = currentContentKey
        let descriptor = FetchDescriptor<WatchHistoryItem>(
            predicate: #Predicate { $0.contentKey == key }
        )

        let sourceTitle = activeVideo?.sourceName ?? activeSourcePreference.title

        if let existing = try? modelContext.fetch(descriptor).first {
            existing.lastPositionSeconds = current
            existing.totalDurationSeconds = duration
            existing.providerName = sourceTitle
            existing.voiceoverName = currentVoiceoverName
            existing.lastWatchedAt = .now
        } else {
            let item = WatchHistoryItem(
                contentKey: key,
                normalizedMediaKey: request.media.normalizedKey,
                title: request.media.title,
                originalTitle: request.media.originalTitle,
                year: request.media.year,
                rating: request.media.rating,
                genre: request.media.genre,
                descriptionText: request.media.description,
                posterURLString: request.media.posterURL?.absoluteString,
                backdropURLString: request.media.backdropURL?.absoluteString,
                isSeries: request.media.isSeries,
                season: currentSeason,
                episode: currentEpisode,
                lastPositionSeconds: current,
                totalDurationSeconds: duration,
                providerName: sourceTitle,
                voiceoverName: currentVoiceoverName
            )
            modelContext.insert(item)
        }
        try? modelContext.save()
        // Отправляем прогресс на сервер синхронизации (если пользователь вошёл в аккаунт).
        let context = modelContext
        Task { @MainActor in
            AccountSync.shared.scheduleSync(modelContext: context)
        }
    }
}