import SwiftUI
import SwiftData

@main
struct KinoStreamApp: App {
    var body: some Scene {
        WindowGroup {
            MainTabView()
                .preferredColorScheme(.dark)
        }
        .modelContainer(for: [WatchHistoryItem.self, MediaModerationRule.self])
    }
}