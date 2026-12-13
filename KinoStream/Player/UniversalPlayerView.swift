import SwiftUI
import SwiftData

struct UniversalPlayerView: View {
    let request: PlaybackRequest
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var settings = PlayerSettings.shared

    @State private var currentSeason: Int
    @State private var currentEpisode: Int
    @State private var currentEpisodeTitle: String
    @State private var currentVoiceoverName: String
    @State private var currentStreamURL: URL
    @State private var currentIsDirectStream: Bool
    @State private var currentSeconds: Double
    @State private var totalDuration: Double = 0

    @State private var detectedDirectStreamURL: URL?
    @State private var disabledDirectHandoff = false

    @State private var seekCommand: SeekCommand?
    @State private var introSkipped = false
    @State private var statusBannerText: String?

    @State private var autoNextCountdown: Int? = nil
    @State private var autoNextCancelled = false

    @State private var isResolving = false
    @State private var resolvedVideos: [ResolvedVideo] = []
    @State private var selectedVideoIndex = 0

    @State private var isPillDimmed = false
    @State private var pillActivityToken = UUID()

    init(request: PlaybackRequest) {
        self.request = request
        _currentSeason = State(initialValue: request.season)
        _currentEpisode = State(initialValue: request.episode)
        _currentEpisodeTitle = State(initialValue: request.episodeTitle)
        _currentVoiceoverName = State(initialValue: request.voiceoverName)
        _currentStreamURL = State(initialValue: request.streamURL)
        _currentIsDirectStream = State(initialValue: request.isDirectStream)
        _currentSeconds = State(initialValue: request.startTimeSeconds)
    }

    private var currentContentKey: String {
        request.media.isSeries
            ? "\(request.media.normalizedKey)_s\(currentSeason)_e\(currentEpisode)"
            : request.media.normalizedKey
    }

    private var episodeResolveKey: String {
        "\(currentVoiceoverName)_\(currentSeason)_\(currentEpisode)"
    }

    private var activeEmbedURL: URL {
        if resolvedVideos.indices.contains(selectedVideoIndex) {
            return resolvedVideos[selectedVideoIndex].embedURL
        }
        return currentStreamURL
    }

    private var useNativeAVPlayer: Bool {
        currentIsDirectStream || (detectedDirectStreamURL != nil && !disabledDirectHandoff)
    }

    private var nativeStreamURL: URL {
        detectedDirectStreamURL ?? currentStreamURL
    }

    private var playerDisplayTitle: String {
        if request.media.isSeries {
            return "\(request.media.title) — С\(currentSeason) Э\(currentEpisode)"
        }
        return request.media.title
    }

    private var currentEpisodeVoiceovers: [VoiceoverStreamOption] {
        let mapped: [VoiceoverStreamOption] = request.allVoiceovers.compactMap { vo in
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
              let vo = request.allVoiceovers.first(where: { $0.name == currentVoiceoverName }) ?? request.allVoiceovers.first else {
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

            if isResolving {
                VStack(spacing: 14) {
                    ProgressView()
                        .tint(KPTheme.accentOrange)
                        .scaleEffect(1.2)
                    Text("Загружаем С\(currentSeason) Э\(currentEpisode) (\(currentVoiceoverName))...")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.8))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if useNativeAVPlayer {
                NativeAVPlayerView(
                    url: nativeStreamURL,
                    title: playerDisplayTitle,
                    episodeKey: "\(currentSeason)_\(currentEpisode)",
                    startTimeSeconds: currentSeconds,
                    seekCommand: seekCommand,
                    onPlaybackFailed: {
                        if !currentIsDirectStream {
                            disabledDirectHandoff = true
                            detectedDirectStreamURL = nil
                        }
                    }
                ) { current, duration in
                    handleProgressUpdate(current: current, duration: duration)
                }
                .ignoresSafeArea()
            } else {
                AdBlockWebPlayerView(
                    url: activeEmbedURL,
                    startTimeSeconds: currentSeconds,
                    seekCommand: seekCommand,
                    onDirectStreamFound: { directURL in
                        if !disabledDirectHandoff {
                            detectedDirectStreamURL = directURL
                        }
                    }
                ) { current, duration in
                    handleProgressUpdate(current: current, duration: duration)
                }
                .id("\(activeEmbedURL.absoluteString)_\(currentSeason)_\(currentEpisode)_\(disabledDirectHandoff)")
                .ignoresSafeArea()
            }

            VStack {
                compactCenterPill
                    .padding(.top, 8)

                if let banner = statusBannerText {
                    Text(banner)
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .transition(.opacity)
                        .padding(.top, 6)
                }

                Spacer()

                HStack {
                    Spacer()
                    VStack(alignment: .trailing, spacing: 12) {
                        if shouldShowSkipIntroButton {
                            Button {
                                skipIntroNow()
                            } label: {
                                HStack(spacing: 8) {
                                    Text("Пропустить заставку")
                                    Image(systemName: "forward.fill")
                                }
                                .font(.subheadline.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 12)
                                .background(.ultraThinMaterial, in: Capsule())
                                .overlay(
                                    Capsule().stroke(.white.opacity(0.25), lineWidth: 1)
                                )
                            }
                        }

                        if shouldShowNextEpisodeOverlay, let next = nextEpisodeTarget {
                            nextEpisodeCard(next: next)
                        }
                    }
                    .padding(.trailing, 20)
                    .padding(.bottom, 84)
                }
            }
        }
        .task(id: episodeResolveKey) {
            await resolveVideoIfNeeded()
        }
        .task(id: pillActivityToken) {
            isPillDimmed = false
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.35)) {
                    isPillDimmed = true
                }
            }
        }
        .task(id: autoNextCountdown) {
            guard let count = autoNextCountdown else { return }
            if count <= 0 {
                if let next = nextEpisodeTarget {
                    goToNextEpisode(next)
                }
                return
            }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled, autoNextCountdown == count, !autoNextCancelled {
                autoNextCountdown = count - 1
            }
        }
    }

    private var compactCenterPill: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
            }

            if currentEpisodeVoiceovers.count > 1 {
                Divider()
                    .frame(height: 14)
                    .overlay(.white.opacity(0.25))

                Menu {
                    ForEach(currentEpisodeVoiceovers) { option in
                        Button {
                            wakePill()
                            switchVoiceover(to: option)
                        } label: {
                            if option.name == currentVoiceoverName {
                                Label(option.name, systemImage: "checkmark")
                            } else {
                                Text(option.name)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "waveform")
                        Text(currentVoiceoverName)
                            .lineLimit(1)
                    }
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                }
            }

            if !currentIsDirectStream && resolvedVideos.count > 1 {
                Divider()
                    .frame(height: 14)
                    .overlay(.white.opacity(0.25))

                Menu {
                    ForEach(Array(resolvedVideos.enumerated()), id: \.element.id) { index, video in
                        Button {
                            wakePill()
                            detectedDirectStreamURL = nil
                            disabledDirectHandoff = false
                            selectedVideoIndex = index
                        } label: {
                            let labelText = "\(index + 1). \(video.title) (\(video.formattedDuration))"
                            if index == selectedVideoIndex {
                                Label(labelText, systemImage: "checkmark")
                            } else {
                                Text(labelText)
                            }
                        }
                    }
                } label: {
                    Text("\(selectedVideoIndex + 1)/\(resolvedVideos.count)")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                }
            }

            if let next = nextEpisodeTarget {
                Divider()
                    .frame(height: 14)
                    .overlay(.white.opacity(0.25))

                Button {
                    wakePill()
                    goToNextEpisode(next)
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .opacity(isPillDimmed ? 0.22 : 1.0)
        .onTapGesture {
            wakePill()
        }
    }

    private func wakePill() {
        pillActivityToken = UUID()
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

            Button {
                goToNextEpisode(next)
            } label: {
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

        if showBanner {
            showTemporaryBanner("Заставка пропущена")
        }
    }

    private func goToNextEpisode(_ target: (season: Int, episode: EpisodeOption)) {
        autoNextCountdown = nil
        autoNextCancelled = false
        introSkipped = false
        detectedDirectStreamURL = nil
        disabledDirectHandoff = false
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
        detectedDirectStreamURL = nil
        disabledDirectHandoff = false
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

    @MainActor
    private func resolveVideoIfNeeded() async {
        detectedDirectStreamURL = nil
        disabledDirectHandoff = false

        guard !currentIsDirectStream else {
            resolvedVideos = []
            return
        }

        isResolving = true
        selectedVideoIndex = 0

        let found = await StreamResolver.resolve(
            providerName: request.providerName,
            title: request.media.title,
            year: request.media.year,
            isSeries: request.media.isSeries,
            season: currentSeason,
            episode: currentEpisode,
            voiceover: currentVoiceoverName
        )

        resolvedVideos = found
        isResolving = false
    }

    private func saveProgress(current: Double, duration: Double) {
        let key = currentContentKey
        let descriptor = FetchDescriptor<WatchHistoryItem>(
            predicate: #Predicate { $0.contentKey == key }
        )

        if let existing = try? modelContext.fetch(descriptor).first {
            existing.lastPositionSeconds = current
            existing.totalDurationSeconds = duration
            existing.providerName = request.providerName
            existing.voiceoverName = currentVoiceoverName
            existing.lastWatchedAt = .now
        } else {
            let item = WatchHistoryItem(
                contentKey: key,
                normalizedMediaKey: request.media.normalizedKey,
                title: request.media.title,
                posterURLString: request.media.posterURL?.absoluteString,
                isSeries: request.media.isSeries,
                season: currentSeason,
                episode: currentEpisode,
                lastPositionSeconds: current,
                totalDurationSeconds: duration,
                providerName: request.providerName,
                voiceoverName: currentVoiceoverName
            )
            modelContext.insert(item)
        }
        try? modelContext.save()
    }
}