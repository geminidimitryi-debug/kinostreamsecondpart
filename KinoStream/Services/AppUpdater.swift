import Foundation

struct AppUpdateInfo: Identifiable, Sendable {
    let id = UUID()
    let build: Int
    let versionName: String
    let sha: String
    let notes: String
    let downloadURL: URL
}

enum AppUpdater {
    private static let manifestURLString =
        "https://github.com/holodovsergej787-droid/KinoStream/releases/download/ios-latest/ios-update.json"

    static var currentBuild: Int {
        let raw = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        return Int(raw) ?? 0
    }

    static var currentVersionName: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    static func checkForUpdate() async -> AppUpdateInfo? {
        let stamp = Int(Date().timeIntervalSince1970 / 60)
        guard let url = URL(string: "\(manifestURLString)?t=\(stamp)") else { return nil }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            let remoteBuild = (json["build"] as? Int) ?? Int((json["build"] as? String) ?? "") ?? 0
            let versionName = (json["versionName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "1.0.\(remoteBuild)"
            let sha = (json["sha"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let notes = (json["notes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let dlStr = json["downloadUrl"] as? String,
                  dlStr.hasPrefix("https://"),
                  let dlURL = URL(string: dlStr) else {
                return nil
            }
            guard remoteBuild > currentBuild else { return nil }
            return AppUpdateInfo(
                build: remoteBuild,
                versionName: versionName,
                sha: sha,
                notes: notes,
                downloadURL: dlURL
            )
        } catch {
            return nil
        }
    }
}
