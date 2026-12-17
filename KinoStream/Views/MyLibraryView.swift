import SwiftUI
import SwiftData

struct MyLibraryView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \WatchHistoryItem.lastWatchedAt, order: .reverse)
    private var history: [WatchHistoryItem]

    @State private var activePlayback: PlaybackRequest?
    @State private var selectedDetailMedia: MediaSearchResult?

    var body: some View {
        NavigationStack {
            Group {
                if history.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 42))
                            .foregroundStyle(KPTheme.textSecondary.opacity(0.5))
                        Text("История просмотров пуста")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text("Начните смотреть фильм или сериал — прогресс сохранится автоматически.")
                            .font(.caption)
                            .foregroundStyle(KPTheme.textSecondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(history) { item in
                            HStack(spacing: 14) {
                                Button {
                                    activePlayback = item.toPlaybackRequest()
                                } label: {
                                    HStack(spacing: 14) {
                                        KPPosterImage(url: item.posterURL, cornerRadius: 8)
                                            .frame(width: 56, height: 82)

                                        VStack(alignment: .leading, spacing: 6) {
                                            Text(item.title)
                                                .font(.headline)
                                                .foregroundStyle(.white)
                                                .lineLimit(1)

                                            Text("\(item.subtitleText) • \(item.formattedTimecode)")
                                                .font(.caption)
                                                .foregroundStyle(KPTheme.accentOrangeLight)

                                            Text(item.voiceoverName)
                                                .font(.caption2)
                                                .foregroundStyle(KPTheme.textSecondary)

                                            ProgressView(value: item.progress)
                                                .tint(KPTheme.accentOrange)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    selectedDetailMedia = item.toMediaSearchResult()
                                } label: {
                                    Image(systemName: "chevron.right.circle")
                                        .font(.title3)
                                        .foregroundStyle(KPTheme.textSecondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 4)
                            .listRowBackground(KPTheme.background)
                        }
                        .onDelete(perform: deleteItems)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(KPTheme.background)
            .navigationTitle("Моё")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(item: $selectedDetailMedia) { media in
                MediaDetailView(media: media)
            }
            .fullScreenCover(item: $activePlayback) { request in
                UniversalPlayerView(request: request)
            }
            .task {
                await AccountSync.shared.autoSync(modelContext: modelContext)
            }
        }
    }

    private func deleteItems(at offsets: IndexSet) {
        var deletedKeys: [String] = []
        for index in offsets {
            let item = history[index]
            deletedKeys.append(item.contentKey)
            modelContext.delete(item)
        }
        try? modelContext.save()
        let context = modelContext
        Task { @MainActor in
            for key in deletedKeys {
                AccountSync.shared.recordDeletion(contentKey: key, modelContext: context)
            }
        }
    }
}