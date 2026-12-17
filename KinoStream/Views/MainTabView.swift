import SwiftUI

struct MainTabView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // На iOS 26/27 не переопределяем фон таб-бара: система сама рисует
        // нативный Liquid Glass. Непрозрачный фон оставляем только для старых iOS.
        if #unavailable(iOS 26.0) {
            let appearance = UITabBarAppearance()
            appearance.configureWithOpaqueBackground()
            appearance.backgroundColor = UIColor(KPTheme.background)
            UITabBar.appearance().standardAppearance = appearance
            UITabBar.appearance().scrollEdgeAppearance = appearance
        }
    }

    var body: some View {
        TabView {
            HomeView()
                .tabItem {
                    Label("Главное", systemImage: "house.fill")
                }

            SearchView()
                .tabItem {
                    Label("Поиск", systemImage: "magnifyingglass")
                }

            MyLibraryView()
                .tabItem {
                    Label("Моё", systemImage: "bookmark.fill")
                }

            SettingsView()
                .tabItem {
                    Label("Настройки", systemImage: "gearshape.fill")
                }
        }
        .tint(KPTheme.accentOrange)
        .task {
            // Подтягиваем историю с сервера при запуске (если пользователь вошёл в аккаунт).
            await AccountSync.shared.autoSync(modelContext: modelContext)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                Task { @MainActor in
                    await AccountSync.shared.autoSync(modelContext: modelContext)
                }
            case .background:
                Task { @MainActor in
                    await AccountSync.shared.syncNow(modelContext: modelContext, silent: true)
                }
            default:
                break
            }
        }
    }
}