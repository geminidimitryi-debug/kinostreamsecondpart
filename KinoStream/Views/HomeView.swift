import SwiftUI
import SwiftData

struct HomeView: View {
    @State private var aggregator = SearchAggregator.shared
    @Query(sort: \WatchHistoryItem.lastWatchedAt, order: .reverse)
    private var history: [WatchHistoryItem]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    // 1. Hero-баннер
                    if let hero = aggregator.featuredItems.first {
                        heroBanner(for: hero)
                    }

                    // 2. Продолжить просмотр
                    if !history.isEmpty {
                        continueWatchingSection
                    }

                    // 3. Популярное сейчас
                    if !aggregator.featuredItems.isEmpty {
                        featuredCarousel
                    }
                }
                .padding(.bottom, 32)
            }
            .background(KPTheme.background)
            .ignoresSafeArea(edges: .top)
            .task {
                await aggregator.loadFeatured()
            }
        }
    }

    private func heroBanner(for item: MediaSearchResult) -> some View {
        ZStack(alignment: .bottom) {
            KPPosterImage(url: item.backdropURL ?? item.posterURL, cornerRadius: 0)
                .frame(height: 460)
                .clipped()

            LinearGradient(
                colors: [.clear, KPTheme.background.opacity(0.65), KPTheme.background],
                startPoint: .center,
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
                    .font(.system(size: 32, weight: .black))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)

                NavigationLink {
                    MediaDetailView(media: item)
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
            .padding(.bottom, 12)
        }
    }

    private var continueWatchingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Продолжить просмотр")
                .font(.title3.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(history) { entry in
                        if let media = aggregator.featuredItems.first(where: { $0.normalizedKey == entry.normalizedMediaKey }) {
                            NavigationLink {
                                MediaDetailView(media: media)
                            } label: {
                                continueCard(entry)
                            }
                            .buttonStyle(.plain)
                        } else {
                            continueCard(entry)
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
                KPPosterImage(url: entry.posterURL, cornerRadius: 10)
                    .frame(width: 210, height: 120)

                // Прогресс-бар в стиле Кинопоиска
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

            Text(entry.subtitleText)
                .font(.caption)
                .foregroundStyle(KPTheme.textSecondary)
                .lineLimit(1)
        }
        .frame(width: 210)
    }

    private var featuredCarousel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Популярное сейчас")
                .font(.title3.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(aggregator.featuredItems) { item in
                        NavigationLink {
                            MediaDetailView(media: item)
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