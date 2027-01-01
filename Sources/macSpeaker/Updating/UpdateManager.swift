import Foundation
import Observation

/// The latest published build, as described by its GitHub release.
struct UpdateInfo: Equatable {
    let version: String      // marketing version, e.g. "1.2.0"
    let minSystem: String?   // minimum macOS, e.g. "14.4"
    let url: URL             // DMG download URL
    let notes: String?
}

/// The fields we need from GitHub's "latest release" API.
private struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browserDownloadURL: URL
        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
        }
    }
    let tagName: String
    let body: String?
    let assets: [Asset]
    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case body, assets
    }
}

/// Checks GitHub Releases and reports whether a newer, runnable build exists.
/// It only notifies: the user installs by downloading the notarized DMG.
@MainActor
@Observable
final class UpdateManager {
    static let shared = UpdateManager()

    private static let feedURL = URL(string: "https://api.github.com/repos/Pooldeaddy/PARROTS/releases/latest")!

    enum CheckResult: Equatable {
        case upToDate
        case update(UpdateInfo)
        case error
    }

    /// Latest result, so Settings can show "you're up to date" / the new build.
    private(set) var lastResult: CheckResult?
    private(set) var isChecking = false

    private let defaults = UserDefaults.standard
    private enum Keys {
        static let lastCheck = "update.lastCheck"
        static let skippedVersion = "update.skippedVersion"
    }
    private let minCheckInterval: TimeInterval = 24 * 3600

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    // MARK: - Checking

    /// Throttled, silent launch check. Returns an update only when it's newer,
    /// runnable here, and not one the user chose to skip.
    @discardableResult
    func checkInBackground() async -> UpdateInfo? {
        let last = defaults.double(forKey: Keys.lastCheck)
        guard Date().timeIntervalSince1970 - last >= minCheckInterval else { return nil }
        if case .update(let info) = await check(userInitiated: false) { return info }
        return nil
    }

    /// Fetch the latest release. A user-initiated check ignores the
    /// "skip this version" preference.
    @discardableResult
    func check(userInitiated: Bool) async -> CheckResult {
        isChecking = true
        defer { isChecking = false }

        var request = URLRequest(url: Self.feedURL)
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData

        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let info = Self.parse(data) else {
            lastResult = .error
            return .error
        }

        defaults.set(Date().timeIntervalSince1970, forKey: Keys.lastCheck)

        guard isNewer(info.version, than: currentVersion), info.minSystem.map(systemMeets) ?? true else {
            lastResult = .upToDate
            return .upToDate
        }
        if !userInitiated, defaults.string(forKey: Keys.skippedVersion) == info.version {
            lastResult = .upToDate
            return .upToDate
        }
        lastResult = .update(info)
        return .update(info)
    }

    /// Remember not to nag about this version again in background checks.
    func skip(_ info: UpdateInfo) {
        defaults.set(info.version, forKey: Keys.skippedVersion)
    }

    // MARK: - Parsing

    /// Nil unless the release carries a DMG. GitHub has no field for the minimum
    /// macOS, so `tools/publish-release.sh` writes it in the notes as
    /// "Requiere macOS X.Y", read from the bundle it publishes.
    private static func parse(_ data: Data) -> UpdateInfo? {
        guard let release = try? JSONDecoder().decode(GitHubRelease.self, from: data),
              let dmg = release.assets.first(where: { $0.name.hasSuffix(".dmg") }) else { return nil }
        let version = release.tagName.hasPrefix("v") ? String(release.tagName.dropFirst()) : release.tagName
        let minSystem = release.body?.firstMatch(of: /Requiere macOS (\d+(?:\.\d+)*)/).map { String($0.1) }
        return UpdateInfo(version: version, minSystem: minSystem,
                          url: dmg.browserDownloadURL, notes: release.body)
    }

    // MARK: - Comparisons

    /// True if `candidate` is a strictly higher dotted version than `current`.
    func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ s: String) -> [Int] { s.split(separator: ".").map { Int($0) ?? 0 } }
        let a = parts(candidate), b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private func systemMeets(_ minSystem: String) -> Bool {
        let p = minSystem.split(separator: ".").map { Int($0) ?? 0 }
        let version = OperatingSystemVersion(majorVersion: p.first ?? 0,
                                             minorVersion: p.count > 1 ? p[1] : 0,
                                             patchVersion: p.count > 2 ? p[2] : 0)
        return ProcessInfo.processInfo.isOperatingSystemAtLeast(version)
    }
}
