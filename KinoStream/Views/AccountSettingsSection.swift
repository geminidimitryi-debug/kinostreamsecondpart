import SwiftUI
import SwiftData

/// Секция «Аккаунт и синхронизация» в настройках iOS.
/// Позволяет указать адрес сервера на ноутбуке, зарегистрироваться по email с кодом,
/// войти и синхронизировать историю просмотров с Android / ПК.
struct AccountSettingsSection: View {
    @Environment(\.modelContext) private var modelContext
    @ObservedObject private var account = AccountSync.shared

    @State private var serverURLDraft: String = ""
    @State private var serverInitialized = false
    @State private var mode: AuthMode = .login
    @State private var email = ""
    @State private var password = ""
    @State private var name = ""
    @State private var code = ""
    @State private var errorText: String?
    @State private var busyAction = false

    enum AuthMode: String, CaseIterable, Identifiable {
        case login = "Вход"
        case register = "Регистрация"
        var id: String { rawValue }
    }

    var body: some View {
        Section {
            serverURLRow

            if account.isLoggedIn {
                loggedInRows
            } else {
                notLoggedInRows
            }

            if let errorText {
                messageRow(errorText, color: Color(red: 1.0, green: 0.42, blue: 0.42))
            }
            if errorText == nil, let status = account.statusMessage {
                messageRow(status, color: KPTheme.textSecondary)
            }
        } header: {
            Text("Аккаунт и синхронизация")
        } footer: {
            Text("Сервер синхронизации запускается на ноутбуке (инструкция — server/README.md). Укажите его адрес, например http://192.168.1.50:8080. История просмотров, таймкоды и прогресс синхронизируются между Android, iOS и ПК. \(SyncConfig.emailHint)")
        }
        .onAppear {
            if !serverInitialized {
                serverURLDraft = account.serverURL
                serverInitialized = true
            }
        }
    }

    // MARK: - Адрес сервера

    private var serverURLRow: some View {
        HStack(spacing: 8) {
            TextField("Адрес сервера (http://192.168.1.50:8080)", text: $serverURLDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .font(.subheadline)
                .foregroundStyle(.white)
                .onChange(of: serverURLDraft) { _, newValue in
                    account.setServerURL(newValue)
                }
            if account.serverURL.isEmpty {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(KPTheme.accentOrange)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(KPTheme.ratingGreen)
            }
        }
    }

    // MARK: - Вход и регистрация

    @ViewBuilder
    private var notLoggedInRows: some View {
        Picker("Режим", selection: $mode) {
            ForEach(AuthMode.allCases) { item in
                Text(item.rawValue).tag(item)
            }
        }
        .pickerStyle(.segmented)

        if mode == .register {
            TextField("Имя (необязательно)", text: $name)
                .textContentType(.name)
                .foregroundStyle(.white)
        }

        TextField("Email", text: $email)
            .keyboardType(.emailAddress)
            .textContentType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .foregroundStyle(.white)

        SecureField("Пароль (не менее 6 символов)", text: $password)
            .textContentType(mode == .register ? .newPassword : .password)
            .foregroundStyle(.white)

        Button {
            submitAuth()
        } label: {
            HStack(spacing: 8) {
                if busyAction {
                    ProgressView().tint(KPTheme.accentOrange)
                }
                Text(mode == .login ? "Войти" : "Зарегистрироваться")
                    .fontWeight(.semibold)
                Spacer()
                Image(systemName: mode == .login ? "arrow.right.circle.fill" : "envelope.badge.fill")
            }
            .foregroundStyle(KPTheme.accentOrangeLight)
        }
        .disabled(busyAction || account.isBusy || account.serverURL.isEmpty ||
                  email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.count < 6)

        if let codeSentTo = account.codeSentTo {
            VStack(alignment: .leading, spacing: 6) {
                Text("Код подтверждения отправлен на \(codeSentTo)")
                    .font(.caption)
                    .foregroundStyle(KPTheme.textSecondary)
                if let debugCode = account.debugCode {
                    Text("Код (режим отладки — почта на сервере не настроена): \(debugCode)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(KPTheme.accentOrangeLight)
                        .textSelection(.enabled)
                }
                TextField("Код из письма (6 цифр)", text: $code)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .foregroundStyle(.white)
            }

            Button {
                submitCode(email: codeSentTo)
            } label: {
                HStack(spacing: 8) {
                    if busyAction {
                        ProgressView().tint(KPTheme.accentOrange)
                    }
                    Text("Подтвердить код")
                        .fontWeight(.semibold)
                    Spacer()
                    Image(systemName: "checkmark.seal.fill")
                }
                .foregroundStyle(KPTheme.accentOrangeLight)
            }
            .disabled(busyAction || account.isBusy || code.trimmingCharacters(in: .whitespacesAndNewlines).count < 4)

            Button("Отправить код ещё раз") {
                resendCode(email: codeSentTo)
            }
            .font(.subheadline)
            .foregroundStyle(KPTheme.accentOrangeLight)
            .disabled(busyAction || account.isBusy)
        }
    }

    // MARK: - Вошедший пользователь

    @ViewBuilder
    private var loggedInRows: some View {
        if let user = account.user {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.title2)
                    .foregroundStyle(KPTheme.accentOrange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(user.email)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    if !user.name.isEmpty {
                        Text(user.name)
                            .font(.caption)
                            .foregroundStyle(KPTheme.textSecondary)
                    }
                }
                Spacer()
            }
        }

        Button {
            Task { @MainActor in
                await account.syncNow(modelContext: modelContext)
            }
        } label: {
            HStack(spacing: 8) {
                if account.isSyncing {
                    ProgressView().tint(KPTheme.accentOrange)
                }
                Text(account.isSyncing ? "Синхронизация…" : "Синхронизировать сейчас")
                    .fontWeight(.semibold)
                Spacer()
                Image(systemName: "arrow.triangle.2.circlepath")
            }
            .foregroundStyle(KPTheme.accentOrangeLight)
        }
        .disabled(account.isSyncing)

        if let last = account.lastSyncAt {
            Text("Последняя синхронизация: \(last.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(KPTheme.textSecondary)
        }

        Button(role: .destructive) {
            Task { @MainActor in
                await account.logout()
            }
        } label: {
            HStack {
                Text("Выйти из аккаунта")
                Spacer()
                Image(systemName: "rectangle.portrait.and.arrow.right")
            }
        }
    }

    private func messageRow(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Действия

    @MainActor
    private func submitAuth() {
        errorText = nil
        busyAction = true
        let currentEmail = email
        let currentPassword = password
        let currentName = name
        let currentMode = mode
        Task { @MainActor in
            do {
                if currentMode == .login {
                    try await account.login(email: currentEmail, password: currentPassword)
                    // Сразу подтягиваем историю с сервера после входа.
                    await account.syncNow(modelContext: modelContext, silent: true)
                } else {
                    try await account.register(email: currentEmail, password: currentPassword, name: currentName)
                }
            } catch let err as SyncServerError {
                if err.code == "code_required" {
                    // Код уже отправлен повторно — ошибку не показываем, просто ждём ввода кода.
                    errorText = nil
                } else {
                    errorText = err.message
                }
            } catch {
                errorText = "Не удалось связаться с сервером. Проверьте адрес и что сервер запущен."
            }
            busyAction = false
        }
    }

    @MainActor
    private func submitCode(email targetEmail: String) {
        errorText = nil
        busyAction = true
        let currentCode = code
        Task { @MainActor in
            do {
                try await account.verify(email: targetEmail, code: currentCode)
                code = ""
                password = ""
                // Сразу синхронизируем историю после подтверждения почты.
                await account.syncNow(modelContext: modelContext, silent: true)
            } catch let err as SyncServerError {
                errorText = err.message
            } catch {
                errorText = "Не удалось связаться с сервером. Проверьте адрес и что сервер запущен."
            }
            busyAction = false
        }
    }

    @MainActor
    private func resendCode(email targetEmail: String) {
        errorText = nil
        busyAction = true
        Task { @MainActor in
            do {
                try await account.resendCode(email: targetEmail)
            } catch let err as SyncServerError {
                errorText = err.message
            } catch {
                errorText = "Не удалось связаться с сервером. Проверьте адрес и что сервер запущен."
            }
            busyAction = false
        }
    }
}
