import SwiftUI

struct ReportAndFixSheet: View {
    let media: MediaSearchResult
    let season: Int
    let episode: Int
    let voiceover: String
    let activeVideo: ResolvedVideo?
    let currentSourcePreference: MediaSourcePreference
    let currentCustomURL: String?

    let onChangeSource: (MediaSourcePreference) -> Void
    let onBlockCurrentVideo: () -> Void
    let onSaveCustomURL: (String?) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab = 0
    @State private var chosenSource: MediaSourcePreference
    @State private var customURLInput: String

    @State private var selectedReason: ReportReason = .wrongVersion
    @State private var commentText = ""
    @State private var isSending = false
    @State private var statusMessage: String?
    @State private var isError = false

    init(
        media: MediaSearchResult,
        season: Int,
        episode: Int,
        voiceover: String,
        activeVideo: ResolvedVideo?,
        currentSourcePreference: MediaSourcePreference,
        currentCustomURL: String?,
        onChangeSource: @escaping (MediaSourcePreference) -> Void,
        onBlockCurrentVideo: @escaping () -> Void,
        onSaveCustomURL: @escaping (String?) -> Void
    ) {
        self.media = media
        self.season = season
        self.episode = episode
        self.voiceover = voiceover
        self.activeVideo = activeVideo
        self.currentSourcePreference = currentSourcePreference
        self.currentCustomURL = currentCustomURL
        self.onChangeSource = onChangeSource
        self.onBlockCurrentVideo = onBlockCurrentVideo
        self.onSaveCustomURL = onSaveCustomURL

        _chosenSource = State(initialValue: currentSourcePreference)
        _customURLInput = State(initialValue: currentCustomURL ?? "")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Picker("Режим", selection: $selectedTab) {
                    Text("Исправить самому").tag(0)
                    Text("Отправить репорт").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 8)

                if selectedTab == 0 {
                    fixTab
                } else {
                    reportTab
                }
            }
            .background(KPTheme.background)
            .navigationTitle("Модерация видео")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") { dismiss() }
                        .foregroundStyle(KPTheme.accentOrangeLight)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Вкладка 1: Исправить самому

    private var fixTab: some View {
        List {
            if let video = activeVideo {
                Section("Текущее видео") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(video.title)
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                        Text("\(video.sourceName) • \(video.formattedDuration)")
                            .font(.caption)
                            .foregroundStyle(KPTheme.textSecondary)
                    }

                    Button(role: .destructive) {
                        onBlockCurrentVideo()
                        dismiss()
                    } label: {
                        Label("Скрыть это видео и включить следующее", systemImage: "eye.slash.fill")
                    }
                }
                .listRowBackground(KPGlassRowBackground())
            }

            Section {
                Picker("Площадка для этого тайтла", selection: $chosenSource) {
                    ForEach(MediaSourcePreference.allCases) { pref in
                        Text(pref.title).tag(pref)
                    }
                }
                .onChange(of: chosenSource) { _, newValue in
                    onChangeSource(newValue)
                }
            } header: {
                Text("Источник")
            } footer: {
                Text("Выбор запомнится для всего сериала «\(media.title)». Чтобы работал VK Видео, укажите VK-токен в Настройках.")
            }
            .listRowBackground(KPGlassRowBackground())

            Section {
                TextField("Ссылка VK, RuTube или .m3u8/.mp4", text: $customURLInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(.white)

                Button {
                    let clean = customURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    onSaveCustomURL(clean.isEmpty ? nil : clean)
                    dismiss()
                } label: {
                    Text("Сохранить и запустить эту ссылку")
                        .font(.subheadline.bold())
                        .foregroundStyle(KPTheme.accentOrangeLight)
                }

                if currentCustomURL != nil {
                    Button(role: .destructive) {
                        customURLInput = ""
                        onSaveCustomURL(nil)
                        dismiss()
                    } label: {
                        Text("Сбросить ручную ссылку")
                    }
                }
            } header: {
                Text("Ручная ссылка на \(media.isSeries ? "С\(season) Э\(episode)" : "фильм")")
            } footer: {
                Text("Можно вставить обычную ссылку из VK Видео (vkvideo.ru/video...) или RuTube — приложение само откроет её в плеере и запомнит.")
            }
            .listRowBackground(KPGlassRowBackground())
        }
        .scrollContentBackground(.hidden)
    }

    // MARK: - Вкладка 2: Отправить репорт разработчику / AI-боту

    private var reportTab: some View {
        List {
            Section("Что пошло не так?") {
                ForEach(ReportReason.allCases) { reason in
                    Button {
                        selectedReason = reason
                    } label: {
                        HStack {
                            Text(reason.rawValue)
                                .foregroundStyle(.white)
                            Spacer()
                            if selectedReason == reason {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(KPTheme.accentOrange)
                            }
                        }
                    }
                }
            }
            .listRowBackground(KPGlassRowBackground())

            Section("Комментарий (необязательно)") {
                TextField("Например: открылись русские Бесстыжие вместо США", text: $commentText, axis: .vertical)
                    .lineLimit(2...4)
                    .foregroundStyle(.white)
            }
            .listRowBackground(KPGlassRowBackground())

            Section {
                Button {
                    Task { await sendReport() }
                } label: {
                    HStack {
                        Spacer()
                        if isSending {
                            ProgressView().tint(.white)
                        } else {
                            Label("Отправить репорт", systemImage: "paperplane.fill")
                                .font(.headline)
                                .foregroundStyle(.white)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 6)
                }
                .listRowBackground(KPTheme.accentOrange)
                .disabled(isSending)

                if let msg = statusMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(isError ? .red : .green)
                        .listRowBackground(KPGlassRowBackground())
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    @MainActor
    private func sendReport() async {
        isSending = true
        statusMessage = nil
        isError = false

        let payload = UserReportPayload(
            mediaTitle: media.title,
            originalTitle: media.originalTitle,
            year: media.year,
            isSeries: media.isSeries,
            season: season,
            episode: episode,
            voiceover: voiceover,
            reason: selectedReason.rawValue,
            comment: commentText.trimmingCharacters(in: .whitespacesAndNewlines),
            currentSource: activeVideo?.sourceName ?? currentSourcePreference.title,
            badVideoId: activeVideo?.id ?? "",
            badVideoTitle: activeVideo?.title ?? "",
            badVideoURL: activeVideo?.embedURL.absoluteString ?? "",
            timestamp: ISO8601DateFormatter().string(from: .now)
        )

        do {
            let reply = try await ReportService.sendToGitHub(payload)
            statusMessage = reply
            isError = false
        } catch {
            statusMessage = error.localizedDescription
            isError = true
        }

        isSending = false
    }
}