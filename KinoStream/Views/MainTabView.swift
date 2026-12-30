import SwiftUI

struct MainTabView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var showAccountSheet = false
    @State private var showSplash = true
    @State private var availableUpdate: AppUpdateInfo?
    @State private var showUpdateAlert = false

    init() {
        // На iOS 26/27 не переопределяем фон таб-бара: система сама рисует
        // нативный Liquid Glass. Непрозрачный фон оставляем только для старых iOS.
        #if compiler(>=6.2)
        if #unavailable(iOS 26.0) {
            let appearance = UITabBarAppearance()
            appearance.configureWithOpaqueBackground()
            appearance.backgroundColor = UIColor(KPTheme.background)
            UITabBar.appearance().standardAppearance = appearance
            UITabBar.appearance().scrollEdgeAppearance = appearance
        }
        #else
        // Старый Xcode/Intel-мак: без Liquid Glass всегда используем непрозрачный таб-бар.
        let appearance = UITabBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = UIColor(KPTheme.background)
        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance
        #endif
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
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

                SettingsView(onOpenAccount: { showAccountSheet = true })
                    .tabItem {
                        Label("Настройки", systemImage: "gearshape.fill")
                    }
            }
            .tint(KPTheme.accentOrange)

            // Кнопка аккаунта в правом верхнем углу (открывает панель входа и регистрации)
            AccountHeaderButton {
                showAccountSheet = true
            }
            .padding(.top, 8)
            .padding(.trailing, 16)

            if showSplash {
                KinopoiskSplashView {
                    showSplash = false
                }
                .zIndex(100)
                .transition(.opacity)
            }
        }
        .sheet(isPresented: $showAccountSheet) {
            AccountAuthSheet()
        }
        .task {
            // Подтягиваем историю с сервера при запуске (если пользователь вошёл в аккаунт).
            await AccountSync.shared.autoSync(modelContext: modelContext)
            if let upd = await AppUpdater.checkForUpdate() {
                availableUpdate = upd
                if !showSplash {
                    showUpdateAlert = true
                }
            }
        }
        .onChange(of: showSplash) { _, isShowing in
            if !isShowing && availableUpdate != nil {
                showUpdateAlert = true
            }
        }
        .alert(
            availableUpdate.map { "Доступно обновление \($0.versionName)" } ?? "Доступно обновление",
            isPresented: $showUpdateAlert,
            presenting: availableUpdate
        ) { upd in
            Button("Скачать IPA") {
                openURL(upd.downloadURL)
            }
            Button("Позже", role: .cancel) {}
        } message: { upd in
            let current = "Установлена: \(AppUpdater.currentVersionName)"
            let body = upd.notes.isEmpty ? current : "\(current)\n\n\(upd.notes)"
            Text("\(body)\n\nОткроется загрузка нового IPA для установки через AltStore / SideStore / TrollStore.")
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
