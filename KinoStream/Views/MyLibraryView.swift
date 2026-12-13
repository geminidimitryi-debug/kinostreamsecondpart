import SwiftUI
import SwiftData

struct MyLibraryView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \WatchHistoryItem.lastWatchedAt, order: .reverse)
    private var history: [WatchHistoryItem]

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
                                KPPosterImage(url: item.posterURL, cornerRadius: 8)
                                    .frame(width: 56, height: 82)

                                VStack(alignment: .leading, spacing: 6) {
                                    Text(item.title)
                                        .font(.headline)
                                        .foregroundStyle(.white)

                                    Text(item.subtitleText)
                                        .font(.caption)
                                        .foregroundStyle(KPTheme.accentOrangeLight)

                                    Text("\(item.providerName) • \(item.voiceoverName)")
                                        .font(.caption2)
                                        .foregroundStyle(KPTheme.textSecondary)

                                    ProgressView(value: item.progress)
                                        .tint(KPTheme.accentOrange)
                                }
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
        }
    }

    private func deleteItems(at offsets: IndexSet) {
        for index in offsets {
            modelContext.delete(history[index])
        }
        try? modelContext.save()
    }
}