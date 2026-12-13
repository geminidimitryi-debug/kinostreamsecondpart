import SwiftUI
import SwiftData

struct MediaDetailView: View {
    let media: MediaSearchResult

    @State private var aggregator = SearchAggregator.shared
    @State private var availableSources: [MediaSearchResult] = []
    @State private var selectedSource: MediaSearchResult?
    @State private var voiceovers: [VoiceoverOption] = []
    @State private var selectedVoiceover: VoiceoverOption?
    @State private var selectedSeasonNumber: Int = 1
    @State private var activePlayback: PlaybackRequest?

    @Query private var allHistory: [WatchHistoryItem]

    private var mediaHistory: [WatchHistoryItem] {
        allHistory
            .filter { $0.normalizedMediaKey == media.normalizedKey }
            .sorted { $0.lastWatchedAt > $1.lastWatchedAt }
    }

    private var latestHistory: WatchHistoryItem? {
        mediaHistory.first
    }

    private var currentSeason: SeasonOption? {
        selectedVoiceover?.seasons.first(where: { $0.id == selectedSeasonNumber })
            ?? selectedVoiceover?.seasons.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerSection

                VStack(alignment: .leading, spacing: 20) {
                    primaryPlayButton

                    Text(media.description)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .lineSpacing(3)

                    if !availableSources.isEmpty {
                        sourcePickerSection
                    }

                    if !voiceovers.isEmpty {
                        voiceoverPickerSection
                    }

                    if media.isSeries, let voiceover = selectedVoiceover {
                        seasonsAndEpisodesSection(voiceover: voiceover)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 32)
            }
        }
        .background(KPTheme.background)
        .ignoresSafeArea(edges: .top)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadSourcesAndVoiceovers()
        }
        .fullScreenCover(item: $activePlayback) { request in
            UniversalPlayerView(request: request)
        }
    }

    private var headerSection: some View {
        ZStack(alignment: .bottom) {
            KPPosterImage(url: media.backdropURL ?? media.posterURL, cornerRadius: 0)
                .frame(height: 360)
                .clipped()

            LinearGradient(
                colors: [.clear, KPTheme.background.opacity(0.7), KPTheme.background],
                startPoint: .center,
                endPoint: .bottom
            )

            VStack(spacing: 8) {
                Text(media.title)
                    .font(.system(size: 28, weight: .black))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)

                HStack(spacing: 8) {
                    KPRatingBadge(rating: media.rating, isLarge: true)
                    Text(media.originalTitle)
                    Text("•")
                    Text(media.year)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.8))

                Text(media.genre)
                    .font(.caption)
                    .foregroundStyle(KPTheme.textSecondary)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
    }

    private var primaryPlayButton: some View {
        Button {
            startPrimaryPlayback()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "play.fill")
                if let latest = latestHistory {
                    if media.isSeries {
                        Text("Продолжить С\(latest.season) Э\(latest.episode) (\(latest.formattedTimecode))")
                    } else {
                        Text("Продолжить с \(latest.formattedTimecode)")
                    }
                } else {
                    Text(media.isSeries ? "Смотреть 1 сезон 1 серию" : "Смотреть фильм")
                }
            }
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(KPTheme.orangeGradient)
            .clipShape(Capsule())
        }
        .disabled(selectedVoiceover == nil)
    }

    private var sourcePickerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Источник")
                .font(.caption.bold())
                .foregroundStyle(KPTheme.textSecondary)
                .textCase(.uppercase)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(availableSources) { source in
                        let isSelected = source.id == selectedSource?.id
                        Button {
                            selectedSource = source
                            Task { await loadVoiceovers(for: source) }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "globe")
                                Text(source.providerName)
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isSelected ? .white : .white.opacity(0.75))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(isSelected ? KPTheme.accentOrange : KPTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    private var voiceoverPickerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Озвучка")
                .font(.caption.bold())
                .foregroundStyle(KPTheme.textSecondary)
                .textCase(.uppercase)

            Menu {
                ForEach(voiceovers) { vo in
                    Button(vo.name) {
                        selectedVoiceover = vo
                        selectedSeasonNumber = vo.seasons.first?.id ?? 1
                    }
                }
            } label: {
                HStack {
                    Image(systemName: "waveform")
                        .foregroundStyle(KPTheme.accentOrange)
                    Text(selectedVoiceover?.name ?? "Выберите озвучку")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption)
                        .foregroundStyle(KPTheme.textSecondary)
                }
                .padding(14)
                .background(KPTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private func seasonsAndEpisodesSection(voiceover: VoiceoverOption) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(voiceover.seasons) { season in
                        let isSelected = season.id == selectedSeasonNumber
                        Button {
                            selectedSeasonNumber = season.id
                        } label: {
                            Text("Сезон \(season.id)")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(isSelected ? .black : .white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(isSelected ? Color.white : KPTheme.surface)
                                .clipShape(Capsule())
                        }
                    }
                }
            }

            if let season = currentSeason {
                VStack(spacing: 10) {
                    ForEach(season.episodes) { ep in
                        episodeRow(season: season.id, episode: ep)
                    }
                }
            }
        }
    }

    private func episodeRow(season: Int, episode: EpisodeOption) -> some View {
        let key = "\(media.normalizedKey)_s\(season)_e\(episode.id)"
        let saved = mediaHistory.first(where: { $0.contentKey == key })

        return Button {
            launchEpisode(season: season, episode: episode, resumeFrom: saved?.lastPositionSeconds ?? 0)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(episode.id). \(episode.title)")
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)

                        Text(saved != nil ? "Остановились на \(saved!.formattedTimecode)" : "\(episode.durationMinutes) мин")
                            .font(.caption)
                            .foregroundStyle(KPTheme.textSecondary)
                    }

                    Spacer()

                    Image(systemName: "play.circle.fill")
                        .font(.title2)
                        .foregroundStyle(KPTheme.accentOrange)
                }

                if let saved, saved.progress > 0 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.15))
                            Capsule()
                                .fill(KPTheme.accentOrange)
                                .frame(width: geo.size.width * saved.progress)
                        }
                    }
                    .frame(height: 3)
                }
            }
            .padding(14)
            .background(KPTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func loadSourcesAndVoiceovers() async {
        let found = await aggregator.fetchAllSources(for: media.normalizedKey, title: media.title)
        availableSources = found.isEmpty ? [media] : found

        if let lastProvider = latestHistory?.providerName,
           let match = availableSources.first(where: { $0.providerName == lastProvider }) {
            selectedSource = match
        } else {
            selectedSource = availableSources.first(where: { $0.id == media.id }) ?? availableSources.first
        }

        if let source = selectedSource {
            await loadVoiceovers(for: source)
        }
    }

    private func loadVoiceovers(for source: MediaSearchResult) async {
        let list = await aggregator.fetchVoiceovers(for: source)
        voiceovers = list

        if let lastVO = latestHistory?.voiceoverName,
           let match = list.first(where: { $0.name == lastVO }) {
            selectedVoiceover = match
        } else {
            selectedVoiceover = list.first
        }

        if let lastSeason = latestHistory?.season,
           selectedVoiceover?.seasons.contains(where: { $0.id == lastSeason }) == true {
            selectedSeasonNumber = lastSeason
        } else {
            selectedSeasonNumber = selectedVoiceover?.seasons.first?.id ?? 1
        }
    }

    private func startPrimaryPlayback() {
        guard let voiceover = selectedVoiceover else { return }
        let targetSeason = latestHistory?.season ?? voiceover.seasons.first?.id ?? 1
        let targetEpisodeNum = latestHistory?.episode ?? 1

        let seasonObj = voiceover.seasons.first(where: { $0.id == targetSeason }) ?? voiceover.seasons.first
        let episodeObj = seasonObj?.episodes.first(where: { $0.id == targetEpisodeNum }) ?? seasonObj?.episodes.first

        guard let season = seasonObj, let episode = episodeObj else { return }
        launchEpisode(season: season.id, episode: episode, resumeFrom: latestHistory?.lastPositionSeconds ?? 0)
    }

    private func launchEpisode(season: Int, episode: EpisodeOption, resumeFrom: Double) {
        guard let source = selectedSource, let voiceover = selectedVoiceover else { return }

        let allStreamsForEpisode: [VoiceoverStreamOption] = voiceovers.compactMap { vo in
            let s = vo.seasons.first(where: { $0.id == season }) ?? vo.seasons.first
            let ep = s?.episodes.first(where: { $0.id == episode.id }) ?? s?.episodes.first
            guard let ep else { return nil }
            return VoiceoverStreamOption(
                id: vo.id,
                name: vo.name,
                streamURL: ep.streamURL,
                isDirectStream: ep.isDirectStream
            )
        }

        activePlayback = PlaybackRequest(
            media: source,
            providerName: source.providerName,
            voiceoverName: voiceover.name,
            season: season,
            episode: episode.id,
            episodeTitle: episode.title,
            streamURL: episode.streamURL,
            isDirectStream: episode.isDirectStream,
            startTimeSeconds: resumeFrom,
            availableVoiceovers: allStreamsForEpisode,
            allVoiceovers: voiceovers
        )
    }
}