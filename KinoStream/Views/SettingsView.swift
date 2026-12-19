import SwiftUI

struct SettingsView: View {
    var onOpenAccount: (() -> Void)? = nil
    @ObservedObject private var account = AccountSync.shared
    @State private var settings = PlayerSettings.shared
    @State private var savedHint = false

    var body: some View {
        NavigationStack {
            List {
                // MARK: - Компактная строка статуса аккаунта (панель входа — в правом верхнем углу)
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: account.isLoggedIn ? "person.crop.circle.fill" : "person.crop.circle")
                            .font(.title2)
                            .foregroundStyle(KPTheme.accentOrange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.isLoggedIn ? (account.user?.email ?? "Вы вошли") : "Не выполнен вход")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text(account.isLoggedIn ? "История синхронизируется" : "Нажмите кнопку в правом верхнем углу")
                                .font(.caption)
                                .foregroundStyle(KPTheme.textSecondary)
                        }
                        Spacer()
                        Button(account.isLoggedIn ? "Открыть" : "Войти") {
                            onOpenAccount?()
                        }
                        .font(.caption.bold())
                        .foregroundStyle(KPTheme.accentOrangeLight)
                    }
                } header: {
                    Text("Аккаунт и синхронизация")
                }
                .listRowBackground(KPTheme.surface)

                // MARK: - Качество видео
                Section {
                    Picker("Предпочитаемое качество", selection: $settings.preferredVideoQuality) {
                        Text("Авто").tag("auto")
                        Text("1080p").tag("1080")
                        Text("720p").tag("720")
                        Text("480p").tag("480")
                        Text("360p").tag("360")
                    }
                } header: {
                    Text("Качество видео")
                } footer: {
                    Text("Применяется при запуске новых видео; также можно переключать качество прямо в плеере.")
                }
                .listRowBackground(KPTheme.surface)

                // MARK: - Источники (VK, RuTube, Аниме, Бесстыжие и Декстер)
                Section {
                    Picker("Источник по умолчанию", selection: $settings.defaultSource) {
                        ForEach(MediaSourcePreference.allCases) { pref in
                            Text(pref.title).tag(pref)
                        }
                    }

                    SecureField("VK Access Token (необязательно)", text: $settings.vkAccessToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .foregroundStyle(.white)

                    SecureField("Kodik Token (все озвучки аниме)", text: $settings.kodikApiToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .foregroundStyle(.white)

                    TextField("Сайт для «Бесстыжих» ({season}, {episode})", text: $settings.shamelessSiteTemplate)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.caption)
                        .foregroundStyle(.white)

                    TextField("Сайт для «Декстера» ({season}, {episode})", text: $settings.dexterSiteTemplate)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.caption)
                        .foregroundStyle(.white)
                } header: {
                    Text("Источники видео")
                } footer: {
                    Text("Для «Бесстыжих», «Декстера» (все сезоны) и «Слово пацана» уже встроены рабочие источники. При желании шаблон можно заменить ссылкой с {season} и {episode}.")
                }
                .listRowBackground(KPTheme.surface)

                // MARK: - Заставки
                Section {
                    Toggle("Показывать «Пропустить заставку»", isOn: $settings.skipIntroEnabled)
                        .tint(KPTheme.accentOrange)

                    if settings.skipIntroEnabled {
                        Toggle("Автопропуск заставки", isOn: $settings.autoSkipIntro)
                            .tint(KPTheme.accentOrange)

                        Stepper(
                            "Длительность заставки: \(settings.introDurationSeconds) сек",
                            value: $settings.introDurationSeconds,
                            in: 15...180,
                            step: 5
                        )

                        HStack(spacing: 8) {
                            Text("Быстрый выбор:")
                                .font(.caption)
                                .foregroundStyle(KPTheme.textSecondary)
                            Spacer()
                            presetButton("60с", value: 60, current: settings.introDurationSeconds) {
                                settings.introDurationSeconds = 60
                            }
                            presetButton("85с (Аниме)", value: 85, current: settings.introDurationSeconds) {
                                settings.introDurationSeconds = 85
                            }
                            presetButton("90с", value: 90, current: settings.introDurationSeconds) {
                                settings.introDurationSeconds = 90
                            }
                        }
                    }
                } header: {
                    Text("Заставки (Интро)")
                }
                .listRowBackground(KPTheme.surface)

                // MARK: - Концовки и следующая серия
                Section {
                    Toggle("Пропуск концовок (титров)", isOn: $settings.skipOutroEnabled)
                        .tint(KPTheme.accentOrange)

                    Toggle("Автопереход на следующую серию", isOn: $settings.autoPlayNextEpisode)
                        .tint(KPTheme.accentOrange)

                    if settings.skipOutroEnabled {
                        Stepper(
                            "Титры начинаются за: \(settings.outroDurationSeconds) сек",
                            value: $settings.outroDurationSeconds,
                            in: 15...240,
                            step: 5
                        )

                        HStack(spacing: 8) {
                            Text("Быстрый выбор:")
                                .font(.caption)
                                .foregroundStyle(KPTheme.textSecondary)
                            Spacer()
                            presetButton("45с", value: 45, current: settings.outroDurationSeconds) {
                                settings.outroDurationSeconds = 45
                            }
                            presetButton("90с (Аниме)", value: 90, current: settings.outroDurationSeconds) {
                                settings.outroDurationSeconds = 90
                            }
                            presetButton("120с", value: 120, current: settings.outroDurationSeconds) {
                                settings.outroDurationSeconds = 120
                            }
                        }
                    }
                } header: {
                    Text("Концовки и следующая серия")
                }
                .listRowBackground(KPTheme.surface)

                // MARK: - Каталог без VPN (Кинопоиск и TMDB)
                Section {
                    SecureField("API-ключ Kinopoisk Unofficial (без VPN)", text: $settings.kinopoiskApiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .foregroundStyle(.white)

                    TextField("API-ключ TMDB v3 (необязательно)", text: $settings.tmdbApiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .foregroundStyle(.white)

                    Button {
                        savedHint = true
                        Task {
                            await SearchAggregator.shared.reloadAllCategories()
                        }
                    } label: {
                        HStack {
                            Text(savedHint ? "Каталог обновлён" : "Применить и обновить каталог")
                                .foregroundStyle(KPTheme.accentOrangeLight)
                            Spacer()
                            Image(systemName: "arrow.clockwise")
                                .foregroundStyle(KPTheme.accentOrange)
                        }
                    }
                } header: {
                    Text("Каталог фильмов и сериалов")
                } footer: {
                    Text("Бесплатный ключ с kinopoiskapiunofficial.tech открывает все русские и зарубежные фильмы, сериалы и чёткие обложки без VPN.")
                }
                .listRowBackground(KPTheme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(KPTheme.background)
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.large)
        }
    }

    private func presetButton(_ title: String, value: Int, current: Int, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(value == current ? .white : KPTheme.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(value == current ? KPTheme.accentOrange : KPTheme.surfaceElevated)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}