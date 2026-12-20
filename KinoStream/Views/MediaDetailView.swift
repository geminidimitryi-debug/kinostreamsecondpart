import SwiftUI
import SwiftData

struct MediaDetailView: View {
    let media: MediaSearchResult

    @State private var aggregator = SearchAggregator.shared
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

    private var relatedTitles: [MediaSearchResult] {
        RelatedTitles.related(to: media)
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

                    if !voiceovers.isEmpty {
                        voiceoverPickerSection
                    }

                    if media.isSeries, let voiceover = selectedVoiceover {
                        seasonsAndEpisodesSection(voiceover: voiceover)
                    } else if !relatedTitles.isEmpty {
                        relatedSection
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
            await loadVoiceovers()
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
                if let latest = latestHistory,
                   (!media.isSeries || latest.season == selectedSeasonNumber) {
                    if media.isSeries {
                        Text("Продолжить С\(latest.season) Э\(latest.episode) (\(latest.formattedTimecode))")
                    } else {
                        Text("Продолжить с \(latest.formattedTimecode)")
                    }
                } else {
                    Text(media.isSeries ? "Смотреть \(selectedSeasonNumber) сезон 1 серию" : "Смотреть фильм")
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
                        if !vo.seasons.contains(where: { $0.id == selectedSeasonNumber }) {
                            selectedSeasonNumber = vo.seasons.first?.id ?? 1
                        }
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
                            seasonChipLabel(season.id, isSelected: isSelected)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.borderless)
                    }
                    relatedChipViews
                }
                .padding(.vertical, 4)
            }
            .contentShape(Rectangle())
            .zIndex(2)

            if let season = currentSeason {
                VStack(spacing: 10) {
                    ForEach(season.episodes) { ep in
                        episodeRow(season: season.id, episode: ep)
                    }
                }
                .id(season.id)
                .zIndex(1)
            }
        }
    }

    private func episodeRow(season: Int, episode: EpisodeOption) -> some View {
        let key = "\(media.normalizedKey)_s\(season)_e\(episode.id)"
        let saved = mediaHistory.first(where: { $0.contentKey == key })

        return Button {
            launchEpisode(season: season, episode: episode, resumeFrom: saved?.lastPositionSeconds ?? 0)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    KPPosterImage(url: episode.previewURL ?? media.backdropURL ?? media.posterURL, cornerRadius: 8)
                        .frame(width: 118, height: 68)
                        .clipped()

                    Color.black.opacity(0.25)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                    Image(systemName: "play.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(.ultraThinMaterial, in: Circle())

                    if let saved, saved.progress > 0 {
                        VStack {
                            Spacer()
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Rectangle().fill(.white.opacity(0.25))
                                    Rectangle()
                                        .fill(KPTheme.accentOrange)
                                        .frame(width: geo.size.width * saved.progress)
                                }
                            }
                            .frame(height: 3)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .frame(width: 118, height: 68)

                VStack(alignment: .leading, spacing: 5) {
                    Text("\(episode.id). \(episode.title)")
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Text(saved != nil ? "Остановились на \(saved!.formattedTimecode)" : "\(episode.durationMinutes) мин")
                        .font(.caption)
                        .foregroundStyle(saved != nil ? KPTheme.accentOrangeLight : KPTheme.textSecondary)
                }

                Spacer(minLength: 0)
            }
            .padding(10)
            .background(KPTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder
    private func seasonChipLabel(_ id: Int, isSelected: Bool) -> some View {
        let text = Text("Сезон \(id)")
            .font(.subheadline.weight(.bold))
            .foregroundStyle(isSelected ? .black : .white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 38)

        if isSelected {
            text
                .background(Color.white, in: Capsule())
        } else {
            text.kpGlass(in: Capsule())
        }
    }

    private var relatedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Связанные тайтлы")
                .font(.caption.bold())
                .foregroundStyle(KPTheme.textSecondary)
                .textCase(.uppercase)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    relatedChipViews
                }
            }
        }
    }

    @ViewBuilder
    private var relatedChipViews: some View {
        ForEach(relatedTitles) { related in
            NavigationLink {
                MediaDetailView(media: related)
            } label: {
                relatedChipLabel(related)
            }
            .buttonStyle(.plain)
        }
    }

    private func relatedChipLabel(_ item: MediaSearchResult) -> some View {
        let yearSuffix = (item.year.isEmpty || item.year == "—") ? "" : " · \(item.year)"
        return Text("\(item.title)\(yearSuffix)")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(KPTheme.accentOrangeLight)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .kpGlass(in: Capsule())
    }

    private func loadVoiceovers() async {
        let alreadyLoaded = !voiceovers.isEmpty
        if alreadyLoaded { return }
        let list = await aggregator.fetchVoiceovers(for: media)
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
        if media.isSeries, let latest = latestHistory, latest.season == selectedSeasonNumber {
            let seasonObj = voiceover.seasons.first(where: { $0.id == latest.season }) ?? voiceover.seasons.first
            let episodeObj = seasonObj?.episodes.first(where: { $0.id == latest.episode }) ?? seasonObj?.episodes.first
            if let season = seasonObj, let episode = episodeObj {
                launchEpisode(season: season.id, episode: episode, resumeFrom: latest.lastPositionSeconds)
                return
            }
        }
        let targetSeason = media.isSeries ? selectedSeasonNumber : (voiceover.seasons.first?.id ?? 1)
        let seasonObj = voiceover.seasons.first(where: { $0.id == targetSeason }) ?? voiceover.seasons.first
        let resumeTime = media.isSeries ? 0 : (latestHistory?.lastPositionSeconds ?? 0)
        guard let season = seasonObj, let episode = season.episodes.first else { return }
        launchEpisode(season: season.id, episode: episode, resumeFrom: resumeTime)
    }

    private func launchEpisode(season: Int, episode: EpisodeOption, resumeFrom: Double) {
        guard let voiceover = selectedVoiceover else { return }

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
            media: media,
            providerName: "Автовыбор",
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