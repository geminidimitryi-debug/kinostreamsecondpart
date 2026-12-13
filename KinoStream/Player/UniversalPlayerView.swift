import SwiftUI
import SwiftData

struct UniversalPlayerView: View {
    let request: PlaybackRequest
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()

            if request.isDirectStream {
                NativeAVPlayerView(
                    url: request.streamURL,
                    startTimeSeconds: request.startTimeSeconds
                ) { current, duration in
                    saveProgress(current: current, duration: duration)
                }
                .ignoresSafeArea()
            } else {
                AdBlockWebPlayerView(
                    url: request.streamURL,
                    startTimeSeconds: request.startTimeSeconds
                ) { current, duration in
                    saveProgress(current: current, duration: duration)
                }
                .ignoresSafeArea()
            }

            // Верхняя стеклянная плашка с названием, источником и кнопкой закрытия
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.ultraThinMaterial, in: Circle())
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(request.media.title)
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }

                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
        }
    }

    private var subtitle: String {
        if request.media.isSeries {
            return "С\(request.season) Э\(request.episode) • \(request.voiceoverName) • \(request.providerName)"
        }
        return "\(request.voiceoverName) • \(request.providerName)"
    }

    private func saveProgress(current: Double, duration: Double) {
        let key = request.contentKey
        let descriptor = FetchDescriptor<WatchHistoryItem>(
            predicate: #Predicate { $0.contentKey == key }
        )

        if let existing = try? modelContext.fetch(descriptor).first {
            existing.lastPositionSeconds = current
            existing.totalDurationSeconds = duration
            existing.providerName = request.providerName
            existing.voiceoverName = request.voiceoverName
            existing.lastWatchedAt = .now
        } else {
            let item = WatchHistoryItem(
                contentKey: key,
                normalizedMediaKey: request.media.normalizedKey,
                title: request.media.title,
                posterURLString: request.media.posterURL?.absoluteString,
                isSeries: request.media.isSeries,
                season: request.season,
                episode: request.episode,
                lastPositionSeconds: current,
                totalDurationSeconds: duration,
                providerName: request.providerName,
                voiceoverName: request.voiceoverName
            )
            modelContext.insert(item)
        }
        try? modelContext.save()
    }
}