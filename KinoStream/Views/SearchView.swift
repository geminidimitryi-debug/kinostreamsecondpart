import SwiftUI

struct SearchView: View {
    @State private var aggregator = SearchAggregator.shared
    @State private var query = ""
    @State private var selectedProvider: String? = nil

    private var filteredResults: [MediaSearchResult] {
        guard let selectedProvider else { return aggregator.results }
        return aggregator.results.filter { $0.providerName == selectedProvider }
    }

    private var availableProviders: [String] {
        Array(Set(aggregator.results.map(\.providerName))).sorted()
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Поле поиска
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(KPTheme.textSecondary)

                    TextField("Фильмы, сериалы, озвучки...", text: $query)
                        .foregroundStyle(.white)
                        .submitLabel(.search)
                        .onSubmit {
                            Task { await aggregator.searchAll(query: query) }
                        }

                    if !query.isEmpty {
                        Button {
                            query = ""
                            aggregator.results = []
                            selectedProvider = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(KPTheme.textSecondary)
                        }
                    }
                }
                .padding(12)
                .background(KPTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.top, 8)

                // Фильтр по источникам (сайтам)
                if !availableProviders.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            providerChip(title: "Все источники", isSelected: selectedProvider == nil) {
                                selectedProvider = nil
                            }
                            ForEach(availableProviders, id: \.self) { provider in
                                providerChip(title: provider, isSelected: selectedProvider == provider) {
                                    selectedProvider = provider
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                }

                // Результаты
                if aggregator.isSearching {
                    Spacer()
                    ProgressView("Ищем по всем источникам...")
                        .tint(KPTheme.accentOrange)
                    Spacer()
                } else if filteredResults.isEmpty {
                    Spacer()
                    VStack(spacing: 10) {
                        Image(systemName: "film.stack")
                            .font(.system(size: 40))
                            .foregroundStyle(KPTheme.textSecondary.opacity(0.5))
                        Text(query.isEmpty ? "Введите название фильма или сериала" : "Ничего не найдено")
                            .font(.subheadline)
                            .foregroundStyle(KPTheme.textSecondary)
                    }
                    Spacer()
                } else {
                    List(filteredResults) { item in
                        NavigationLink {
                            MediaDetailView(media: item)
                        } label: {
                            HStack(spacing: 14) {
                                KPPosterImage(url: item.posterURL, cornerRadius: 8)
                                    .frame(width: 60, height: 88)

                                VStack(alignment: .leading, spacing: 5) {
                                    Text(item.title)
                                        .font(.headline)
                                        .foregroundStyle(.white)

                                    HStack(spacing: 6) {
                                        KPRatingBadge(rating: item.rating)
                                        Text("\(item.year) • \(item.genre)")
                                            .font(.caption)
                                            .foregroundStyle(KPTheme.textSecondary)
                                    }

                                    // Бейдж сайта-источника
                                    Text(item.providerName)
                                        .font(.caption2.bold())
                                        .foregroundStyle(KPTheme.accentOrangeLight)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(KPTheme.accentOrange.opacity(0.16))
                                        .clipShape(Capsule())
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .listRowBackground(KPTheme.background)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(KPTheme.background)
            .navigationTitle("Поиск")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func providerChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isSelected ? .white : KPTheme.textSecondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(isSelected ? KPTheme.accentOrange : KPTheme.surface)
                .clipShape(Capsule())
        }
    }
}