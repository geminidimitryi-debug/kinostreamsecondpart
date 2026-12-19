import Foundation
import Observation

@Observable
final class PlayerSettings {
    static let shared = PlayerSettings()

    private enum Keys {
        static let skipIntroEnabled = "kp_skipIntroEnabled"
        static let autoSkipIntro = "kp_autoSkipIntro"
        static let introDurationSeconds = "kp_introDurationSeconds"
        static let skipOutroEnabled = "kp_skipOutroEnabled"
        static let autoPlayNextEpisode = "kp_autoPlayNextEpisode"
        static let outroDurationSeconds = "kp_outroDurationSeconds"
        static let tmdbApiKey = "kp_tmdbApiKey"
        static let kinopoiskApiKey = "kp_kinopoiskApiKey"
        static let vkAccessToken = "kp_vkAccessToken"
        static let kodikApiToken = "kp_kodikApiToken"
        static let shamelessSiteTemplate = "kp_shamelessSiteTemplate"
        static let dexterSiteTemplate = "kp_dexterSiteTemplate"
        static let defaultSourceRaw = "kp_defaultSourceRaw"
        static let preferredVideoQuality = "kp_preferredVideoQuality"
        static let githubRepo = "kp_githubRepo"
        static let githubToken = "kp_githubToken"
    }

    var skipIntroEnabled: Bool {
        didSet { UserDefaults.standard.set(skipIntroEnabled, forKey: Keys.skipIntroEnabled) }
    }
    var autoSkipIntro: Bool {
        didSet { UserDefaults.standard.set(autoSkipIntro, forKey: Keys.autoSkipIntro) }
    }
    var introDurationSeconds: Int {
        didSet { UserDefaults.standard.set(introDurationSeconds, forKey: Keys.introDurationSeconds) }
    }
    var skipOutroEnabled: Bool {
        didSet { UserDefaults.standard.set(skipOutroEnabled, forKey: Keys.skipOutroEnabled) }
    }
    var autoPlayNextEpisode: Bool {
        didSet { UserDefaults.standard.set(autoPlayNextEpisode, forKey: Keys.autoPlayNextEpisode) }
    }
    var outroDurationSeconds: Int {
        didSet { UserDefaults.standard.set(outroDurationSeconds, forKey: Keys.outroDurationSeconds) }
    }
    var tmdbApiKey: String {
        didSet { UserDefaults.standard.set(tmdbApiKey, forKey: Keys.tmdbApiKey) }
    }
    var kinopoiskApiKey: String {
        didSet { UserDefaults.standard.set(kinopoiskApiKey, forKey: Keys.kinopoiskApiKey) }
    }
    var vkAccessToken: String {
        didSet { UserDefaults.standard.set(vkAccessToken, forKey: Keys.vkAccessToken) }
    }
    var kodikApiToken: String {
        didSet { UserDefaults.standard.set(kodikApiToken, forKey: Keys.kodikApiToken) }
    }
    var shamelessSiteTemplate: String {
        didSet { UserDefaults.standard.set(shamelessSiteTemplate, forKey: Keys.shamelessSiteTemplate) }
    }
    var dexterSiteTemplate: String {
        didSet { UserDefaults.standard.set(dexterSiteTemplate, forKey: Keys.dexterSiteTemplate) }
    }
    var defaultSourceRaw: String {
        didSet { UserDefaults.standard.set(defaultSourceRaw, forKey: Keys.defaultSourceRaw) }
    }
    var preferredVideoQuality: String {
        didSet { UserDefaults.standard.set(preferredVideoQuality, forKey: Keys.preferredVideoQuality) }
    }
    var githubRepo: String {
        didSet { UserDefaults.standard.set(githubRepo, forKey: Keys.githubRepo) }
    }
    var githubToken: String {
        didSet { UserDefaults.standard.set(githubToken, forKey: Keys.githubToken) }
    }

    var defaultSource: MediaSourcePreference {
        get { MediaSourcePreference(rawValue: defaultSourceRaw) ?? .auto }
        set { defaultSourceRaw = newValue.rawValue }
    }

    var effectiveTMDBKey: String {
        let local = tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return local.isEmpty ? SourcesConfig.tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines) : local
    }

    var effectiveKinopoiskKey: String {
        kinopoiskApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var effectiveVKToken: String {
        let local = vkAccessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        return local.isEmpty ? SourcesConfig.vkAccessToken.trimmingCharacters(in: .whitespacesAndNewlines) : local
    }

    var effectiveKodikToken: String {
        let local = kodikApiToken.trimmingCharacters(in: .whitespacesAndNewlines)
        return local.isEmpty ? SourcesConfig.kodikApiToken.trimmingCharacters(in: .whitespacesAndNewlines) : local
    }

    private init() {
        let defaults = UserDefaults.standard
        self.skipIntroEnabled = defaults.object(forKey: Keys.skipIntroEnabled) as? Bool ?? true
        self.autoSkipIntro = defaults.object(forKey: Keys.autoSkipIntro) as? Bool ?? false
        let savedIntro = defaults.integer(forKey: Keys.introDurationSeconds)
        self.introDurationSeconds = savedIntro > 0 ? savedIntro : 85
        self.skipOutroEnabled = defaults.object(forKey: Keys.skipOutroEnabled) as? Bool ?? true
        self.autoPlayNextEpisode = defaults.object(forKey: Keys.autoPlayNextEpisode) as? Bool ?? false
        let savedOutro = defaults.integer(forKey: Keys.outroDurationSeconds)
        self.outroDurationSeconds = savedOutro > 0 ? savedOutro : 90
        self.tmdbApiKey = defaults.string(forKey: Keys.tmdbApiKey) ?? ""
        self.kinopoiskApiKey = defaults.string(forKey: Keys.kinopoiskApiKey) ?? ""
        self.vkAccessToken = defaults.string(forKey: Keys.vkAccessToken) ?? ""
        self.kodikApiToken = defaults.string(forKey: Keys.kodikApiToken) ?? ""
        let savedShameless = (defaults.string(forKey: Keys.shamelessSiteTemplate) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.shamelessSiteTemplate = savedShameless.isEmpty
            ? SourcesConfig.defaultShamelessSiteTemplate
            : savedShameless
        let savedDexter = (defaults.string(forKey: Keys.dexterSiteTemplate) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.dexterSiteTemplate = savedDexter.isEmpty
            ? SourcesConfig.defaultDexterSiteTemplate
            : savedDexter
        self.defaultSourceRaw = defaults.string(forKey: Keys.defaultSourceRaw) ?? "auto"
        self.preferredVideoQuality = defaults.string(forKey: Keys.preferredVideoQuality) ?? "auto"
        self.githubRepo = defaults.string(forKey: Keys.githubRepo) ?? ""
        self.githubToken = defaults.string(forKey: Keys.githubToken) ?? ""
    }
}