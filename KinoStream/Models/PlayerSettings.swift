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

    var effectiveTMDBKey: String {
        let local = tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !local.isEmpty { return local }
        return SourcesConfig.tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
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
    }
}