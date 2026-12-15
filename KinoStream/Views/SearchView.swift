import SwiftUI

struct SearchView: View {
    @State private var aggregator = SearchAggregator.shared
    @State private var query = ""
    @State private var selectedFilter = "Все"
    @State private var searchHistory: [String] = SearchHistoryStore.load()
    @State private var debounceTask: Task<Void, Never>?

    private let filterTabs = ["Все", "Фильмы", "Сериалы", "Аниме"]
    private let quickSuggestions = [
        "ДжоДжо", "Бесстыжие", "Во все тяжкие",
        "Интерстеллар", "Атака титанов", "Человек-бензопила"
    ]

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredResults: [MediaSearchResult] {
        if selectedFilter == "Все" {
            return aggregator.results
        }
        return aggregator.results.filter { $0.providerName == selectedFilter }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchBar
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 12)

                if trimmedQuery.isEmpty {
                    idleContent
                } else {
                    resultsContent
                }
            }
            .background(KPTheme.background)
            .navigationTitle("Поиск")
            .navigationBarTitleDisplayMode(.large)
        }
        .onChange(of: query) { _, newValue in
            scheduleLiveSearch(for: newValue)
        }
    }

    // MARK: - Строка поиска

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(KPTheme.textSecondary)

            TextField("Фильм, сериал или аниме (напр. джо джо)", text: $query)
                .foregroundStyle(.white)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit {
                    runImmediateSearch(trimmedQuery, saveToHistory: true)
                }

            if !query.isEmpty {
                Button {
                    debounceTask?.cancel()
                    query = ""
                    aggregator.results = []
                    aggregator.isSearching = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(KPTheme.textSecondary)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(KPTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Экран до ввода: История поиска + Быстрые подсказки

    private var idleContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !searchHistory.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Вы искали ранее")
                                .font(.headline)
                                .foregroundStyle(.white)
                            Spacer()
                            Button("Очистить") {
                                withAnimation {
                                    searchHistory = []
                                    SearchHistoryStore.clear()
                                }
                            }
                            .font(.caption.bold())
                            .foregroundStyle(KPTheme.accentOrangeLight)
                        }

                        VStack(spacing: 8) {
                            ForEach(searchHistory, id: \.self) { term in
                                HStack {
                                    Button {
                                        query = term
                                        runImmediateSearch(term, saveToHistory: true)
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: "clock.arrow.circlepath")
                                                .font(.subheadline)
                                                .foregroundStyle(KPTheme.textSecondary)
                                            Text(term)
                                                .font(.subheadline)
                                                .foregroundStyle(.white)
                                                .lineLimit(1)
                                            Spacer()
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        withAnimation {
                                            searchHistory = SearchHistoryStore.remove(term)
                                        }
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.caption.bold())
                                            .foregroundStyle(KPTheme.textSecondary)
                                            .padding(6)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(KPTheme.surface)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Популярные запросы")
                        .font(.headline)
                        .foregroundStyle(.white)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                        ForEach(quickSuggestions, id: \.self) { suggestion in
                            Button {
                                query = suggestion
                                runImmediateSearch(suggestion, saveToHistory: true)
                            } label: {
                                Text(suggestion)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .background(KPTheme.surface)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 32)
        }
    }

    // MARK: - Живые результаты поиска

    private var resultsContent: some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(filterTabs, id: \.self) { tab in
                        let isSelected = (selectedFilter == tab)
                        Button {
                            selectedFilter = tab
                        } label: {
                            filterTabLabel(tab, isSelected: isSelected)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }

            if aggregator.isSearching && filteredResults.isEmpty {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(KPTheme.accentOrange)
                    Text("Ищем «\(trimmedQuery)»...")
                        .font(.caption)
                        .foregroundStyle(KPTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredResults.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 36))
                        .foregroundStyle(KPTheme.textSecondary.opacity(0.5))
                    Text("Ничего не найдено")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Попробуйте изменить запрос или выбрать вкладку «Все».")
                        .font(.caption)
                        .foregroundStyle(KPTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        if aggregator.isSearching {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .tint(KPTheme.accentOrange)
                                    .scaleEffect(0.8)
                                Text("Догружаем остальные результаты...")
                                    .font(.caption2)
                                    .foregroundStyle(KPTheme.textSecondary)
                            }
                            .padding(.vertical, 4)
                        }

                        ForEach(filteredResults) { item in
                            NavigationLink {
                                MediaDetailView(media: item)
                                    .onAppear {
                                        searchHistory = SearchHistoryStore.add(item.title)
                                    }
                            } label: {
                                searchResultRow(item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 32)
                }
            }
        }
    }

    private func searchResultRow(_ item: MediaSearchResult) -> some View {
        HStack(spacing: 12) {
            KPPosterImage(url: item.posterURL, cornerRadius: 8)
                .frame(width: 58, height: 84)

            VStack(alignment: .leading, spacing: 5) {
                Text(item.title)
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)
                    .lineLimit(2)

                HStack(spacing: 6) {
                    Text(item.providerName)
                        .font(.caption2.bold())
                        .foregroundStyle(KPTheme.accentOrangeLight)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(KPTheme.accentOrange.opacity(0.18), in: Capsule())

                    Text(item.year)
                        .font(.caption)
                        .foregroundStyle(KPTheme.textSecondary)

                    KPRatingBadge(rating: item.rating)
                }

                Text(item.genre)
                    .font(.caption2)
                    .foregroundStyle(KPTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(KPTheme.textSecondary.opacity(0.6))
        }
        .padding(10)
        .background(KPTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private func filterTabLabel(_ tab: String, isSelected: Bool) -> some View {
        let text = Text(tab)
            .font(.caption.bold())
            .foregroundStyle(isSelected ? .white : KPTheme.textSecondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)

        if isSelected {
            text
                .background(KPTheme.accentOrange, in: Capsule())
        } else {
            text.kpGlass(in: Capsule())
        }
    }

    // MARK: - Логика живого поиска (debounce)

    private func scheduleLiveSearch(for rawText: String) {
        debounceTask?.cancel()
        let cleaned = rawText.trimmingCharacters(in: .whitespacesAndNewlines)

        guard cleaned.count >= 2 else {
            if cleaned.isEmpty {
                aggregator.results = []
                aggregator.isSearching = false
            }
            return
        }

        debounceTask = Task {
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            await aggregator.searchAll(query: cleaned)
        }
    }

    private func runImmediateSearch(_ text: String, saveToHistory: Bool) {
        debounceTask?.cancel()
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        if saveToHistory {
            searchHistory = SearchHistoryStore.add(cleaned)
        }
        debounceTask = Task {
            await aggregator.searchAll(query: cleaned)
        }
    }
}

private enum SearchHistoryStore {
    private static let key = "kp_search_history_v1"
    private static let maxItems = 15

    static func load() -> [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    @discardableResult
    static func add(_ query: String) -> [String] {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 2 else { return load() }
        var current = load().filter { $0.caseInsensitiveCompare(clean) != .orderedSame }
        current.insert(clean, at: 0)
        if current.count > maxItems {
            current = Array(current.prefix(maxItems))
        }
        UserDefaults.standard.set(current, forKey: key)
        return current
    }

    @discardableResult
    static func remove(_ query: String) -> [String] {
        let updated = load().filter { $0 != query }
        UserDefaults.standard.set(updated, forKey: key)
        return updated
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}