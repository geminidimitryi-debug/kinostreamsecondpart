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
    @State private var resolvedVideos: [ResolvedVideo] = []
    @State private var selectedVideoIndex = 0
    @State private var resolveNonce = UUID()
    @State private var interceptedStreamURL: URL?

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

    private var resolvedDirectURL: URL? {
        if let custom = activeCustomLink, custom.isDirect { return custom.url }
        if currentIsDirectStream { return currentStreamURL }
        if let intercepted = interceptedStreamURL { return intercepted }
        return activeVideo?.directStreamURL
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

            if isResolving && activeCustomLink == nil && !currentIsDirectStream {
                VStack(spacing: 14) {
                    ProgressView()
                        .tint(KPTheme.accentOrange)
                        .scaleEffect(1.3)
                    Text("Загружаем в наш плеер (\(subtitle))...")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    onSwitchVoiceover: { switchVoiceover(to: $0) },
                    onNextEpisode: { if let next = nextEpisodeTarget { goToNextEpisode(next) } },
                    onDismiss: { dismiss() }
                ) { current, duration in
                    handleProgressUpdate(current: current, duration: duration)
                }
            } else if let custom = activeCustomLink, !custom.isDirect {
                AdBlockWebPlayerView(
                    url: custom.url,
                    startTimeSeconds: currentSeconds,
                    seekCommand: seekCommand,
                    onDirectStreamFound: { interceptedStreamURL = $0 }
                ) { current, duration in
                    handleProgressUpdate(current: current, duration: duration)
                }
                .id("custom_\(custom.url.absoluteString)_\(currentSeason)_\(currentEpisode)")
                .ignoresSafeArea()
            } else if let video = activeVideo {
                AdBlockWebPlayerView(
                    url: video.embedURL,
                    startTimeSeconds: currentSeconds,
                    seekCommand: seekCommand,
                    onDirectStreamFound: { interceptedStreamURL = $0 }
                ) { current, duration in
                    handleProgressUpdate(current: current, duration: duration)
                }
                .id("\(video.id)_\(currentSeason)_\(currentEpisode)")
                .ignoresSafeArea()
            } else {
                notFoundPlaceholder
            }

            // Уведомления и кнопки пропуска заставки / следующей серии
            VStack {
                if let banner = statusBannerText {
                    Text(banner)
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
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
                                .background(.ultraThinMaterial, in: Capsule())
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
                onChangeSource: { newSource in
                    saveSourcePreference(newSource)
                },
                onBlockCurrentVideo: {
                    blockCurrentVideo()
                },
                onSaveCustomURL: { rawURL in
                    saveCustomEpisodeURL(rawURL)
                }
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

    private var notFoundPlaceholder: some View {
        VStack(spacing: 14) {
            Image(systemName: "film.stack")
                .font(.system(size: 42))
                .foregroundStyle(KPTheme.accentOrange)
            Text("Полное видео не найдено")
                .font(.headline)
                .foregroundStyle(.white)
            Text("Попробуйте сменить озвучку или открыть меню исправления.")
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
                    .background(.ultraThinMaterial, in: Capsule())

                Button {
                    showModerationSheet = true
                } label: {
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
                        .background(.ultraThinMaterial, in: Capsule())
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
        if let existing = try? modelContext.fetch(descriptor).first {
            return existing
        }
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

        interceptedStreamURL = nil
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
        if rawURL == nil {
            resolveNonce = UUID()
            showTemporaryBanner("Ручная ссылка сброшена")
        } else {
            showTemporaryBanner("Ссылка сохранена для этой серии")
        }
    }

    @MainActor
    private func resolveAutomatically() async {
        interceptedStreamURL = nil

        guard !currentIsDirectStream, activeCustomLink == nil else {
            resolvedVideos = []
            return
        }

        isResolving = true
        selectedVideoIndex = 0

        let blocked = episodeRule?.blockedVideoIds ?? []
        let isAnime = request.media.normalizedKey.hasPrefix("shiki_")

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
            normalizedKey: request.media.normalizedKey
        )

        isResolving = false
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
        interceptedStreamURL = nil
        totalDuration = 0
        currentSeconds = 0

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
        currentVoiceoverName = option.name
        currentStreamURL = option.streamURL
        currentIsDirectStream = option.isDirectStream
    }

    private func showTemporaryBanner(_ text: String) {
        withAnimation { statusBannerText = text }
        Task {
            try? await Task.sleep(for: .seconds(2.5))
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
    }
}