import SwiftUI
import SwiftData

struct HomeView: View {
    @State private var aggregator = SearchAggregator.shared
    @State private var selectedCategory: HomeCategory = .movies
    @State private var activePlayback: PlaybackRequest?
    @State private var selectedDetailMedia: MediaSearchResult?

    @Query(sort: \WatchHistoryItem.lastWatchedAt, order: .reverse)
    private var rawHistory: [WatchHistoryItem]

    /// Показываем по одной (самой свежей) записи на каждый сериал или фильм.
    /// Дубли из разных источников (KP/TVMaze/встроенный каталог) склеиваем по названию и году.
    private var uniqueHistory: [WatchHistoryItem] {
        var seenKeys = Set<String>()
        var seenTitles = Set<String>()
        return rawHistory.filter { item in
            guard seenKeys.insert(item.normalizedMediaKey).inserted else { return false }
            let title = item.title.lowercased().replacingOccurrences(of: "ё", with: "е")
                .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            let year = item.year.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty {
                let identity = "\(title)|\(year)"
                if seenTitles.contains(identity) { return false }
                seenTitles.insert(identity)
            }
            return true
        }
    }

    private var currentShelves: [MediaShelf] {
        aggregator.shelves(for: selectedCategory)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    // 1. Главный блок: Продолжить самый последний просмотр (без «Атаки титанов» и прыжка под часы)
                    if let latest = uniqueHistory.first {
                        continueHeroBanner(for: latest)
                    } else if let firstCatalogItem = currentShelves.first?.items.first {
                        catalogHeroBanner(for: firstCatalogItem)
                    } else {
                        heroSkeleton
                    }

                    // 2. Горизонтальная лента остальных недосмотренных тайтлов
                    if uniqueHistory.count > 1 {
                        continueWatchingSection
                    }

                    // 3. Переключатель разделов: Фильмы / Сериалы / Аниме
                    categoryTabsBar

                    // 4. Подборки по поджанрам
                    if aggregator.isLoading(selectedCategory) && currentShelves.isEmpty {
                        VStack(spacing: 12) {
                            ProgressView()
                                .tint(KPTheme.accentOrange)
                            Text("Загружаем подборки...")
                                .font(.caption)
                                .foregroundStyle(KPTheme.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 60)
                    } else {
                        ForEach(currentShelves) { shelf in
                            shelfCarousel(shelf)
                        }
                    }
                }
                .padding(.bottom, 36)
            }
            .background(KPTheme.background)
            .ignoresSafeArea(edges: .top)
            .navigationDestination(item: $selectedDetailMedia) { media in
                MediaDetailView(media: media)
            }
            .fullScreenCover(item: $activePlayback) { request in
                UniversalPlayerView(request: request)
            }
            .task {
                await aggregator.loadHomeCategory(.movies)
            }
            .task(id: selectedCategory) {
                await aggregator.loadHomeCategory(selectedCategory)
            }
        }
    }

    // MARK: - Hero: Продолжить последний просмотр

    private func continueHeroBanner(for entry: WatchHistoryItem) -> some View {
        ZStack(alignment: .bottom) {
            KPPosterImage(url: entry.backdropURL ?? entry.posterURL, cornerRadius: 0)
                .frame(height: 440)
                .clipped()

            LinearGradient(
                colors: [
                    KPTheme.background.opacity(0.35),
                    KPTheme.background.opacity(0.55),
                    KPTheme.background
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(spacing: 10) {
                Text("ПРОДОЛЖИТЬ ПРОСМОТР")
                    .font(.caption2.weight(.heavy))
                    .tracking(1.2)
                    .foregroundStyle(KPTheme.accentOrangeLight)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(KPTheme.accentOrange.opacity(0.18), in: Capsule())

                Text(entry.title)
                    .font(.system(size: 30, weight: .black))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                HStack(spacing: 6) {
                    if entry.isSeries {
                        Text("Сезон \(entry.season), Серия \(entry.episode)")
                        Text("•")
                    }
                    Text(entry.voiceoverName)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.9))

                // Тайминг и прогресс-бар
                VStack(spacing: 6) {
                    HStack {
                        Text("Остановились на \(entry.formattedTimecode)")
                        Spacer()
                        Text(entry.subtitleText)
                    }
                    .font(.caption2)
                    .foregroundStyle(KPTheme.textSecondary)

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.2))
                            Capsule()
                                .fill(KPTheme.orangeGradient)
                                .frame(width: max(6, geo.size.width * entry.progress))
                        }
                    }
                    .frame(height: 4)
                }
                .padding(.horizontal, 12)
                .padding(.top, 2)

                HStack(spacing: 12) {
                    Button {
                        activePlayback = entry.toPlaybackRequest()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "play.fill")
                            Text("Продолжить")
                        }
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(KPTheme.orangeGradient)
                        .clipShape(Capsule())
                    }

                    Button {
                        selectedDetailMedia = entry.toMediaSearchResult()
                    } label: {
                        Image(systemName: "list.bullet")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(width: 50, height: 50)
                            .kpGlass(in: Circle())
                    }
                }
                .padding(.top, 6)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
    }

    private func catalogHeroBanner(for item: MediaSearchResult) -> some View {
        ZStack(alignment: .bottom) {
            KPPosterImage(url: item.backdropURL ?? item.posterURL, cornerRadius: 0)
                .frame(height: 440)
                .clipped()

            LinearGradient(
                colors: [
                    KPTheme.background.opacity(0.3),
                    KPTheme.background.opacity(0.65),
                    KPTheme.background
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    KPRatingBadge(rating: item.rating, isLarge: true)
                    Text(item.year)
                    Text("•")
                    Text(item.genre)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))

                Text(item.title)
                    .font(.system(size: 30, weight: .black))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                Button {
                    selectedDetailMedia = item
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "play.fill")
                        Text("Смотреть")
                    }
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: 240)
                    .padding(.vertical, 14)
                    .background(KPTheme.orangeGradient)
                    .clipShape(Capsule())
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
    }

    private var heroSkeleton: some View {
        ZStack {
            LinearGradient(
                colors: [KPTheme.surface, KPTheme.background],
                startPoint: .top,
                endPoint: .bottom
            )
            ProgressView()
                .tint(KPTheme.accentOrange)
        }
        .frame(height: 440)
    }

    // MARK: - Продолжить просмотр (остальные тайтлы)

    private var continueWatchingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Вы недавно смотрели")
                .font(.title3.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(Array(uniqueHistory.dropFirst())) { entry in
                        Button {
                            activePlayback = entry.toPlaybackRequest()
                        } label: {
                            continueCard(entry)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                activePlayback = entry.toPlaybackRequest()
                            } label: {
                                Label("Продолжить с \(entry.formattedTimecode)", systemImage: "play.fill")
                            }
                            Button {
                                selectedDetailMedia = entry.toMediaSearchResult()
                            } label: {
                                Label("Открыть карточку", systemImage: "info.circle")
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func continueCard(_ entry: WatchHistoryItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                KPPosterImage(url: entry.backdropURL ?? entry.posterURL, cornerRadius: 10)
                    .frame(width: 210, height: 120)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(.white.opacity(0.25))
                        Rectangle()
                            .fill(KPTheme.accentOrange)
                            .frame(width: geo.size.width * entry.progress)
                    }
                }
                .frame(height: 3.5)
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }

            Text(entry.title)
                .font(.subheadline.bold())
                .foregroundStyle(.white)
                .lineLimit(1)

            Text("\(entry.subtitleText) • \(entry.voiceoverName)")
                .font(.caption)
                .foregroundStyle(KPTheme.textSecondary)
                .lineLimit(1)
        }
        .frame(width: 210)
    }

    // MARK: - Переключатель разделов (Фильмы / Сериалы / Аниме)

    private var categoryTabsBar: some View {
        HStack(spacing: 10) {
            ForEach(HomeCategory.allCases) { category in
                let isSelected = (category == selectedCategory)
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        selectedCategory = category
                    }
                } label: {
                    categoryTabLabel(category, isSelected: isSelected)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func categoryTabLabel(_ category: HomeCategory, isSelected: Bool) -> some View {
        let text = Text(category.rawValue)
            .font(.subheadline.bold())
            .foregroundStyle(isSelected ? .white : KPTheme.textSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)

        if isSelected {
            text
                .background(KPTheme.accentOrange, in: Capsule())
        } else {
            text.kpGlass(in: Capsule())
        }
    }

    // MARK: - Карусель поджанра

    private func shelfCarousel(_ shelf: MediaShelf) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(shelf.title)
                .font(.title3.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(shelf.items) { item in
                        Button {
                            selectedDetailMedia = item
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .topLeading) {
                                    KPPosterImage(url: item.posterURL, cornerRadius: 10)
                                        .frame(width: 130, height: 195)

                                    KPRatingBadge(rating: item.rating)
                                        .padding(6)
                                }

                                Text(item.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)

                                Text("\(item.year), \(item.genre)")
                                    .font(.caption2)
                                    .foregroundStyle(KPTheme.textSecondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 130)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}