import AppKit
import CryptoKit
import Foundation
import RingIPC

struct ReleaseVersion: Equatable, Comparable, CustomStringConvertible {
    let components: [Int]
    let prerelease: String?

    init?(_ raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let numericParts = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        guard !numericParts.isEmpty else { return nil }
        var parsed: [Int] = []
        parsed.reserveCapacity(numericParts.count)
        for part in numericParts {
            guard !part.isEmpty, part.allSatisfy(\.isASCII), let value = Int(part), value >= 0 else { return nil }
            parsed.append(value)
        }
        components = parsed
        if parts.count == 2 {
            let suffix = String(parts[1])
            guard !suffix.isEmpty else { return nil }
            prerelease = suffix
        } else {
            prerelease = nil
        }
    }

    var description: String {
        let base = components.map(String.init).joined(separator: ".")
        return prerelease.map { "\(base)-\($0)" } ?? base
    }

    static func == (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right { return false }
        }
        return lhs.prerelease?.lowercased() == rhs.prerelease?.lowercased()
    }

    static func < (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right { return left < right }
        }
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil): return false
        case (_?, nil): return true
        case (nil, _?): return false
        case (let left?, let right?): return left.compare(right, options: [.caseInsensitive, .numeric]) == .orderedAscending
        }
    }
}

struct RemoteRelease: Equatable {
    var tagName: String
    var version: ReleaseVersion
    var releaseURL: URL
    var assetName: String
    var downloadURL: URL
    var sha256: String?
}

enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate(String)
    case available(RemoteRelease)
    case downloading(RemoteRelease)
    case installing(RemoteRelease)
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .checking, .downloading, .installing: return true
        case .idle, .upToDate, .available, .failed: return false
        }
    }
}

enum UpdateError: LocalizedError, Equatable {
    case invalidResponse(String)
    case noSupportedAsset
    case untrustedURL(String)
    case downloadFailed(String)
    case checksumMismatch
    case extractionFailed(String)
    case invalidBundle(String)
    case notInstalledAsApp(String)
    case notWritable(String)
    case swapFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse(let detail): return detail
        case .noSupportedAsset: return "Release does not include a ring .dmg or .zip download"
        case .untrustedURL(let url): return "Refused download from untrusted URL: \(url)"
        case .downloadFailed(let detail): return "Download failed: \(detail)"
        case .checksumMismatch:
            return "The update failed verification. Your current version is unchanged."
        case .extractionFailed(let detail): return detail
        case .invalidBundle(let detail): return detail
        case .notInstalledAsApp(let detail): return detail
        case .notWritable(let path): return "Cannot update \(path): folder is not writable"
        case .swapFailed(let detail): return "Could not install update: \(detail)"
        }
    }
}

final class Updater {
    static let latestReleaseURL = URL(string: "https://api.github.com/repos/1knth/ring-wm/releases/latest")!
    static let bundleIdentifier = "com.knth.ring"
    static let checkInterval: TimeInterval = 24 * 60 * 60
    private static let lastCheckKey = "last-update-check"

    var onStateChange: (() -> Void)?
    private(set) var state: UpdateState = .idle {
        didSet {
            guard oldValue != state else { return }
            onStateChange?()
        }
    }

    private let currentVersion: () -> String
    private let defaults: UserDefaults
    private let session: URLSession
    private let scheduleAlert: (@escaping () -> Void) -> Void
    private let runAlert: (String, String, [String], NSAlert.Style, Bool) -> NSApplication.ModalResponse
    private let resolveInstallTarget: () -> Result<URL, UpdateError>
    private let stageRelease: (RemoteRelease, String, URLSession, URL, @escaping () -> Void) throws -> (appURL: URL, tempDir: URL)
    private let spawnSwap: (URL, URL, URL) throws -> pid_t
    private var isPresentingAlert = false

    init(
        currentVersion: @escaping () -> String = { Ring.version },
        defaults: UserDefaults = .standard,
        session: URLSession = .shared,
        scheduleAlert: @escaping (@escaping () -> Void) -> Void = Updater.presentOnRunLoop,
        runAlert: @escaping (String, String, [String], NSAlert.Style, Bool) -> NSApplication.ModalResponse = Updater.runSystemAlert,
        resolveInstallTarget: @escaping () -> Result<URL, UpdateError> = { Updater.installTarget() },
        stageRelease: @escaping (RemoteRelease, String, URLSession, URL, @escaping () -> Void) throws -> (appURL: URL, tempDir: URL) = {
            try Updater.downloadAndStage($0, userAgent: $1, session: $2, targetApp: $3, onUnpacking: $4)
        },
        spawnSwap: @escaping (URL, URL, URL) throws -> pid_t = {
            try Updater.spawnSwapAndRelaunch(targetApp: $0, stagedApp: $1, tempDir: $2)
        }
    ) {
        self.currentVersion = currentVersion
        self.defaults = defaults
        self.session = session
        self.scheduleAlert = scheduleAlert
        self.runAlert = runAlert
        self.resolveInstallTarget = resolveInstallTarget
        self.stageRelease = stageRelease
        self.spawnSwap = spawnSwap
    }

    func checkInBackgroundIfDue() {
        guard !state.isBusy, !isPresentingAlert else { return }
        let current = currentVersion()
        guard ReleaseVersion(current) != nil else { return }
        let last = defaults.double(forKey: Self.lastCheckKey)
        if last > 0, Date().timeIntervalSince1970 - last < Self.checkInterval { return }
        check(manual: false, prepareQuit: nil)
    }

    func handleMenuAction(prepareQuit: @escaping (@escaping () -> Void) -> Void) {
        if isPresentingAlert {
            NSApp?.activate(ignoringOtherApps: true)
            return
        }
        guard !state.isBusy else { return }
        if case .available(let release) = state {
            presentAvailableAlert(release, current: currentVersion(), prepareQuit: prepareQuit)
            return
        }
        check(manual: true, prepareQuit: prepareQuit)
    }

    private func check(
        manual: Bool,
        prepareQuit: ((@escaping () -> Void) -> Void)?
    ) {
        let previous = state
        state = .checking
        let current = currentVersion()
        Self.fetchLatestRelease(userAgent: "ring/\(current)", session: session) { [weak self] result in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                switch result {
                case .success(let release):
                    self.defaults.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)
                    if Self.isUpdateAvailable(current: current, latest: release.version) {
                        self.state = .available(release)
                        if manual {
                            self.presentAvailableAlert(release, current: current, prepareQuit: prepareQuit)
                        }
                    } else {
                        self.state = .upToDate(release.tagName)
                        if manual {
                            self.presentUpToDateAlert(current: current, latest: release)
                        }
                    }
                case .failure(let error):
                    let message = error.localizedDescription
                    Log.warn("update check failed: \(message)")
                    self.state = manual ? .failed(message) : previous
                    if manual {
                        self.presentErrorAlert(title: "Could not check for updates", message: message, releaseURL: nil)
                    }
                }
            }
        }
    }

    func install(_ release: RemoteRelease, prepareQuit: @escaping (@escaping () -> Void) -> Void) {
        guard !state.isBusy, !isPresentingAlert else { return }
        let targetApp: URL
        switch resolveInstallTarget() {
        case .success(let url):
            targetApp = url
        case .failure(let error):
            state = .available(release)
            presentErrorAlert(
                title: "Cannot update automatically",
                message: error.localizedDescription,
                releaseURL: release.releaseURL,
                primaryOpenRelease: true
            )
            return
        }

        state = .downloading(release)
        let current = currentVersion()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                let staged = try self.stageRelease(release, "ring/\(current)", self.session, targetApp) { [weak self] in
                    DispatchQueue.main.async { [weak self] in
                        self?.state = .installing(release)
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let helperPID: pid_t
                    do {
                        helperPID = try self.spawnSwap(targetApp, staged.appURL, staged.tempDir)
                    } catch {
                        Self.unregisterFromLaunchServices(staged.appURL)
                        try? FileManager.default.removeItem(at: staged.tempDir)
                        self.state = .available(release)
                        self.presentErrorAlert(title: "Update failed", message: error.localizedDescription, releaseURL: release.releaseURL)
                        return
                    }
                    prepareQuit {
                        if !Self.isHelperAlive(helperPID) {
                            _ = Self.runProcess("/usr/bin/open", ["-n", targetApp.path])
                        }
                        exit(0)
                    }
                }
            } catch {
                let message = error.localizedDescription
                Log.error("update to \(release.tagName) failed: \(message)")
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.state = .available(release)
                    self.presentErrorAlert(title: "Update failed", message: message, releaseURL: release.releaseURL)
                }
            }
        }
    }

    static func presentOnRunLoop(_ body: @escaping () -> Void) {
        RunLoop.main.perform(inModes: [.default], block: body)
    }

    private static func runSystemAlert(
        title: String,
        message: String,
        buttons: [String],
        style: NSAlert.Style,
        escapeLast: Bool
    ) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = message
        for (index, label) in buttons.enumerated() {
            let button = alert.addButton(withTitle: label)
            if escapeLast, index == buttons.count - 1 {
                button.keyEquivalent = "\u{1b}"
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal()
    }

    private func presentAvailableAlert(
        _ release: RemoteRelease,
        current: String,
        prepareQuit: ((@escaping () -> Void) -> Void)?
    ) {
        guard !isPresentingAlert else { return }
        isPresentingAlert = true
        scheduleAlert { [weak self] in
            guard let self else { return }
            var shouldInstall = false
            do {
                defer { self.isPresentingAlert = false }
                let response = self.runAlert(
                    "ring \(release.tagName) is available",
                    "You are running ring \(current). ring will release your windows, install \(release.tagName), and relaunch.",
                    ["Download & Update", "Release Notes", "Later"],
                    .informational,
                    true
                )
                switch response {
                case .alertFirstButtonReturn:
                    shouldInstall = true
                case .alertSecondButtonReturn:
                    NSWorkspace.shared.open(release.releaseURL)
                default:
                    break
                }
            }
            if shouldInstall, let prepareQuit {
                self.install(release, prepareQuit: prepareQuit)
            }
        }
    }

    private func presentUpToDateAlert(current: String, latest: RemoteRelease) {
        guard !isPresentingAlert else { return }
        isPresentingAlert = true
        scheduleAlert { [weak self] in
            guard let self else { return }
            defer { self.isPresentingAlert = false }
            if ReleaseVersion(current) == nil {
                let response = self.runAlert(
                    "Latest release is \(latest.tagName)",
                    "This build reports version \(current), so automatic version comparison is skipped.",
                    ["OK", "Open Release Page"],
                    .informational,
                    false
                )
                if response == .alertSecondButtonReturn {
                    NSWorkspace.shared.open(latest.releaseURL)
                }
                return
            }
            _ = self.runAlert(
                "ring is up to date",
                "ring \(current) is the latest release (\(latest.tagName)).",
                ["OK"],
                .informational,
                false
            )
        }
    }

    private func presentErrorAlert(
        title: String,
        message: String,
        releaseURL: URL?,
        primaryOpenRelease: Bool = false
    ) {
        guard !isPresentingAlert else { return }
        isPresentingAlert = true
        scheduleAlert { [weak self] in
            guard let self else { return }
            defer { self.isPresentingAlert = false }
            if primaryOpenRelease, let releaseURL {
                let response = self.runAlert(title, message, ["Open Release Page", "Cancel"], .warning, false)
                if response == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(releaseURL)
                }
                return
            }
            let buttons = releaseURL != nil ? ["OK", "Open Release Page"] : ["OK"]
            let response = self.runAlert(title, message, buttons, .warning, false)
            if response == .alertSecondButtonReturn, let releaseURL {
                NSWorkspace.shared.open(releaseURL)
            }
        }
    }

    static func runCLI(arguments: [String], write: (String) -> Void = { print($0) }) -> Int32 {
        if arguments == ["-h"] || arguments == ["--help"] {
            write("Usage: ring update [--check]")
            return 0
        }
        guard arguments.isEmpty || arguments == ["--check"] else {
            FileHandle.standardError.write(Data("ring update: unknown option \(arguments.joined(separator: " "))\nUsage: ring update [--check]\n".utf8))
            return 1
        }
        let checkOnly = arguments == ["--check"]
        let current = Ring.version
        let release: RemoteRelease
        do {
            release = try fetchLatestReleaseSync(userAgent: "ring/\(current)")
        } catch {
            FileHandle.standardError.write(Data("ring update: \(error.localizedDescription)\n".utf8))
            return 1
        }
        let newer = isUpdateAvailable(current: current, latest: release.version)
        if checkOnly {
            if newer {
                write("Update available: \(release.tagName) (installed: \(current))")
                write("Release: \(release.releaseURL.absoluteString)")
            } else if ReleaseVersion(current) == nil {
                write("Latest release: \(release.tagName) (running \(current))")
                write("Release: \(release.releaseURL.absoluteString)")
            } else {
                write("ring \(current) is up to date (\(release.tagName))")
            }
            return 0
        }
        let targetApp: URL
        switch cliInstallTarget() {
        case .success(let url):
            targetApp = url
        case .failure(let error):
            FileHandle.standardError.write(Data("ring update: \(error.localizedDescription)\n".utf8))
            return 1
        }
        let installedVersion = bundleVersion(at: targetApp) ?? current
        guard isUpdateAvailable(current: installedVersion, latest: release.version) else {
            if ReleaseVersion(installedVersion) == nil {
                FileHandle.standardError.write(Data("ring update: cannot compare installed version \"\(installedVersion)\" against \(release.tagName)\n".utf8))
                return 1
            }
            write("ring \(installedVersion) is up to date (\(release.tagName))")
            return 0
        }

        write("Downloading ring \(release.tagName) (\(release.assetName))…")
        let staged: (appURL: URL, tempDir: URL)
        do {
            staged = try downloadAndStage(release, userAgent: "ring/\(installedVersion)", session: .shared, targetApp: targetApp) {
                write("Verifying and unpacking ring \(release.tagName)…")
            }
        } catch {
            FileHandle.standardError.write(Data("ring update: \(error.localizedDescription)\n".utf8))
            return 1
        }
        let backupApp = staged.tempDir.appendingPathComponent("ring-backup")
        var keepBackup = false
        defer {
            unregisterFromLaunchServices(staged.appURL)
            if !keepBackup {
                try? FileManager.default.removeItem(at: staged.tempDir)
            }
        }

        let wasRunning = Session.otherRingPID() != nil
        if !stopRunningRingIfPresent() {
            FileHandle.standardError.write(Data("ring update: could not stop the running ring; quit it first and retry\n".utf8))
            return 1
        }

        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: targetApp.path) {
                try fm.moveItem(at: targetApp, to: backupApp)
            }
            do {
                try fm.moveItem(at: staged.appURL, to: targetApp)
                if fm.fileExists(atPath: backupApp.path) {
                    unregisterFromLaunchServices(backupApp)
                    try? fm.removeItem(at: backupApp)
                }
            } catch {
                if fm.fileExists(atPath: backupApp.path) {
                    try? fm.removeItem(at: targetApp)
                    do {
                        try fm.moveItem(at: backupApp, to: targetApp)
                    } catch {
                        keepBackup = true
                    }
                }
                throw error
            }
        } catch {
            if wasRunning, fm.fileExists(atPath: targetApp.path) {
                _ = runProcess("/usr/bin/open", ["-n", targetApp.path])
            }
            let backup = keepBackup ? " (backup kept at \(backupApp.path))" : ""
            FileHandle.standardError.write(Data("ring update: \(error.localizedDescription)\(backup)\n".utf8))
            return 1
        }

        _ = runProcess("/usr/bin/open", ["-n", targetApp.path])
        write("Updated \(targetApp.path) to \(release.tagName)")
        return 0
    }

    static func resolvedAppBundleURL(bundleURL: URL, executableURL: URL?) -> URL? {
        if let executableURL {
            let resolvedExecutable = executableURL.resolvingSymlinksInPath()
            let macosDir = resolvedExecutable.deletingLastPathComponent()
            let contentsDir = macosDir.deletingLastPathComponent()
            let appDir = contentsDir.deletingLastPathComponent()
            if macosDir.lastPathComponent == "MacOS",
               contentsDir.lastPathComponent == "Contents",
               appDir.pathExtension == "app" {
                return appDir
            }
        }
        let resolvedBundle = bundleURL.resolvingSymlinksInPath()
        if resolvedBundle.pathExtension == "app" {
            return resolvedBundle
        }
        return nil
    }

    static func bundleVersion(at appURL: URL) -> String? {
        let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let info = NSDictionary(contentsOf: infoURL),
              info["CFBundleIdentifier"] as? String == bundleIdentifier,
              let short = info["CFBundleShortVersionString"] as? String,
              !short.isEmpty,
              short != "VERSION" else { return nil }
        return short
    }

    static func cliInstallTarget(
        bundleURL: URL = Bundle.main.bundleURL,
        executableURL: URL? = Bundle.main.executableURL,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        standardAppURL: URL = URL(fileURLWithPath: "/Applications/ring.app"),
        isWritable: (String) -> Bool = { FileManager.default.isWritableFile(atPath: $0) }
    ) -> Result<URL, UpdateError> {
        if let resolved = resolvedAppBundleURL(bundleURL: bundleURL, executableURL: executableURL) {
            return installTarget(
                bundleURL: resolved,
                executableURL: nil,
                bundleIdentifier: bundleIdentifier,
                isWritable: isWritable
            )
        }
        if FileManager.default.fileExists(atPath: standardAppURL.path) {
            return installTarget(
                bundleURL: standardAppURL,
                executableURL: nil,
                bundleIdentifier: nil,
                isWritable: isWritable
            )
        }
        return .failure(.notInstalledAsApp("Install ring.app in /Applications first, or download the DMG from GitHub Releases"))
    }

    private static func stopRunningRingIfPresent() -> Bool {
        let socket = ConfigLoader.socketPath(for: ConfigLoader.load(path: nil).config)
        if let client = try? IPCClient(path: socket, connectTimeout: 1, timeout: 2) {
            _ = try? client.request(.runCommand, "exit")
            client.close()
        }
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline {
            if Session.otherRingPID() == nil { return true }
            usleep(100_000)
        }
        return Session.otherRingPID() == nil
    }

    static func isUpdateAvailable(current: String, latest: ReleaseVersion) -> Bool {
        guard let installed = ReleaseVersion(current) else { return false }
        return latest > installed
    }

    private static let trustedHosts: Set<String> = [
        "github.com",
        "api.github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
    ]

    static func isTrustedGitHubURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              trustedHosts.contains(host) else {
            return false
        }
        if host == "github.com" {
            let path = url.path
            guard !path.split(separator: "/").contains("..") else { return false }
            return url.standardized.path.lowercased().hasPrefix("/1knth/ring-wm/")
        }
        return true
    }

    static func parseRelease(data: Data) throws -> RemoteRelease {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UpdateError.invalidResponse("GitHub returned unexpected release data")
        }
        if json["draft"] as? Bool == true || json["prerelease"] as? Bool == true {
            throw UpdateError.invalidResponse("Latest release is not a stable release")
        }
        guard let tagName = json["tag_name"] as? String, let version = ReleaseVersion(tagName) else {
            throw UpdateError.invalidResponse("Release tag is missing or invalid")
        }
        guard let htmlString = json["html_url"] as? String, let releaseURL = URL(string: htmlString),
              isTrustedGitHubURL(releaseURL) else {
            throw UpdateError.untrustedURL(json["html_url"] as? String ?? "")
        }
        let assets = json["assets"] as? [[String: Any]] ?? []
        var candidates: [(name: String, urlString: String, rawDigest: Any?)] = []
        for asset in assets {
            guard let name = asset["name"] as? String,
                  let urlString = asset["browser_download_url"] as? String else { continue }
            let lower = name.lowercased()
            guard lower.contains("ring"), lower.hasSuffix(".zip") || lower.hasSuffix(".dmg") else { continue }
            candidates.append((name, urlString, asset["digest"]))
        }
        guard let chosen = candidates.first(where: { $0.name.lowercased() == "ring.app.zip" })
            ?? candidates.first(where: { $0.name.lowercased().hasSuffix(".zip") })
            ?? candidates.first(where: { $0.name.lowercased().hasSuffix(".dmg") }) else {
            throw UpdateError.noSupportedAsset
        }
        guard !chosen.name.contains("/"),
              !chosen.name.contains("\\"),
              !chosen.name.contains(".."),
              !chosen.name.contains("\0") else {
            throw UpdateError.invalidResponse("Release asset has an invalid filename")
        }
        guard let downloadURL = URL(string: chosen.urlString), isTrustedGitHubURL(downloadURL) else {
            throw UpdateError.untrustedURL(chosen.urlString)
        }
        let sha256: String?
        if let rawDigest = chosen.rawDigest, !(rawDigest is NSNull) {
            guard let digestString = rawDigest as? String,
                  let parsed = parseSHA256Digest(digestString) else {
                throw UpdateError.invalidResponse("Release asset has an invalid SHA-256 digest")
            }
            sha256 = parsed
        } else {
            sha256 = nil
        }
        return RemoteRelease(
            tagName: tagName,
            version: version,
            releaseURL: releaseURL,
            assetName: chosen.name,
            downloadURL: downloadURL,
            sha256: sha256
        )
    }

    static func parseSHA256Digest(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let prefix = "sha256:"
        guard lower.hasPrefix(prefix) else { return nil }
        let hex = String(lower.dropFirst(prefix.count))
        guard hex.count == 64, hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return hex
    }

    static func sha256Hex(ofFile url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 64 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func installTarget() -> Result<URL, UpdateError> {
        installTarget(
            bundleURL: Bundle.main.bundleURL,
            executableURL: Bundle.main.executableURL,
            bundleIdentifier: Bundle.main.bundleIdentifier
        )
    }

    static func installTarget(
        bundleURL: URL,
        executableURL: URL? = nil,
        bundleIdentifier: String? = nil,
        isWritable: (String) -> Bool = { FileManager.default.isWritableFile(atPath: $0) }
    ) -> Result<URL, UpdateError> {
        guard let resolved = resolvedAppBundleURL(bundleURL: bundleURL, executableURL: executableURL) else {
            return .failure(.notInstalledAsApp("Automatic updates only work from an installed ring.app bundle"))
        }
        let infoURL = resolved.appendingPathComponent("Contents/Info.plist")
        let identifier: String?
        if FileManager.default.fileExists(atPath: infoURL.path) {
            identifier = NSDictionary(contentsOf: infoURL)?["CFBundleIdentifier"] as? String
        } else {
            identifier = bundleIdentifier
        }
        guard identifier == Self.bundleIdentifier else {
            return .failure(.notInstalledAsApp("Automatic updates only work from an installed ring.app bundle"))
        }
        let path = resolved.path
        if path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") {
            return .failure(.notInstalledAsApp("Move ring.app into /Applications before updating"))
        }
        let parent = resolved.deletingLastPathComponent().path
        guard isWritable(parent) else {
            return .failure(.notWritable(path))
        }
        return .success(resolved)
    }

    private static let lsregisterPath = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    private static func unregisterFromLaunchServices(_ appURL: URL) {
        guard FileManager.default.isExecutableFile(atPath: lsregisterPath) else { return }
        let resolved = appURL.resolvingSymlinksInPath().path
        _ = runProcess(lsregisterPath, ["-u", resolved])
        if resolved != appURL.path {
            _ = runProcess(lsregisterPath, ["-u", appURL.path])
        }
    }

    static func swapAndRelaunchArguments(
        oldPID: pid_t,
        targetApp: URL,
        stagedApp: URL,
        tempDir: URL,
        waitIterations: Int = 400,
        openPath: String = "/usr/bin/open"
    ) -> [String] {
        let script = """
            trap '' HUP TERM
            old_pid="$1"
            target="$2"
            staged="$3"
            backup="$4"
            tmpdir="$5"
            lsreg="\(lsregisterPath)"
            open_bin="\(openPath)"
            unregister() {
              if [ -x "$lsreg" ]; then
                "$lsreg" -u "$1" 2>/dev/null || true
              fi
            }
            cleanup() {
              unregister "$staged"
              unregister "$backup"
              rm -rf "$tmpdir"
            }
            i=0
            while kill -0 "$old_pid" 2>/dev/null && [ "$i" -lt \(waitIterations) ]; do
              sleep 0.05
              i=$((i + 1))
            done
            if kill -0 "$old_pid" 2>/dev/null; then
              cleanup
              exit 1
            fi
            if [ -e "$target" ]; then
              if ! mv "$target" "$backup"; then
                cleanup
                "$open_bin" -n "$target"
                exit 1
              fi
            fi
            if ! mv "$staged" "$target"; then
              if [ -e "$backup" ]; then
                rm -rf "$target"
                if ! mv "$backup" "$target"; then
                  unregister "$staged"
                  exit 1
                fi
                cleanup
                "$open_bin" -n "$target"
              else
                cleanup
              fi
              exit 1
            fi
            cleanup
            "$open_bin" -n "$target"
            """
        let resolvedTempDir = tempDir.resolvingSymlinksInPath()
        let backup = resolvedTempDir.appendingPathComponent("ring-backup")
        return ["-c", script, "ring-updater", String(oldPID), targetApp.resolvingSymlinksInPath().path, stagedApp.resolvingSymlinksInPath().path, backup.path, resolvedTempDir.path]
    }

    static func fetchLatestRelease(
        userAgent: String,
        session: URLSession,
        completion: @escaping (Result<RemoteRelease, Error>) -> Void
    ) {
        var request = URLRequest(url: latestReleaseURL, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (trustedSession, redirectDelegate) = makeTrustedSession(basedOn: session, resourceTimeout: 30)
        trustedSession.dataTask(with: request) { data, response, error in
            defer { trustedSession.finishTasksAndInvalidate() }
            if let rejectedURL = redirectDelegate.rejectedURL {
                return completion(.failure(UpdateError.untrustedURL(rejectedURL)))
            }
            if let error { return completion(.failure(error)) }
            guard let http = response as? HTTPURLResponse else {
                return completion(.failure(UpdateError.invalidResponse("No HTTP response from GitHub")))
            }
            if let finalURL = http.url, !isTrustedGitHubURL(finalURL) {
                return completion(.failure(UpdateError.untrustedURL(finalURL.absoluteString)))
            }
            guard http.statusCode == 200, let data else {
                return completion(.failure(UpdateError.invalidResponse("GitHub returned HTTP \(http.statusCode)")))
            }
            do {
                completion(.success(try parseRelease(data: data)))
            } catch {
                completion(.failure(error))
            }
        }.resume()
    }

    private static func fetchLatestReleaseSync(userAgent: String) throws -> RemoteRelease {
        let semaphore = DispatchSemaphore(value: 0)
        var outcome: Result<RemoteRelease, Error> = .failure(UpdateError.invalidResponse("Update check timed out"))
        fetchLatestRelease(userAgent: userAgent, session: .shared) { result in
            outcome = result
            semaphore.signal()
        }
        semaphore.wait()
        return try outcome.get()
    }

    static func stagedDownloadFilename(forAssetName assetName: String) -> String? {
        let lower = assetName.lowercased()
        if lower.hasSuffix(".dmg") { return "update.dmg" }
        if lower.hasSuffix(".zip") { return "update.zip" }
        return nil
    }

    private static func sweepStaleStagingDirectories(in parent: URL) {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let entries = try? fm.contentsOfDirectory(
            at: parent,
            includingPropertiesForKeys: Array(keys),
            options: []
        ) else { return }
        let cutoff = Date().addingTimeInterval(-600)
        for entry in entries where entry.lastPathComponent.hasPrefix(".ring-update-") {
            guard let values = try? entry.resourceValues(forKeys: keys),
                  values.isSymbolicLink != true,
                  values.isDirectory == true,
                  let modified = values.contentModificationDate,
                  modified < cutoff else { continue }
            try? fm.removeItem(at: entry)
        }
    }

    static func downloadAndStage(
        _ release: RemoteRelease,
        userAgent: String,
        session: URLSession,
        targetApp: URL? = nil,
        onUnpacking: () -> Void
    ) throws -> (appURL: URL, tempDir: URL) {
        guard let downloadFilename = stagedDownloadFilename(forAssetName: release.assetName) else {
            throw UpdateError.noSupportedAsset
        }
        let fm = FileManager.default
        let stagingParent = targetApp?.deletingLastPathComponent()
        if let stagingParent {
            sweepStaleStagingDirectories(in: stagingParent)
        }
        let suffix = UUID().uuidString
        let sibling = stagingParent?.appendingPathComponent(".ring-update-\(suffix)")
        let tempDir: URL
        if let sibling, (try? fm.createDirectory(at: sibling, withIntermediateDirectories: false)) != nil {
            tempDir = sibling
        } else {
            let fallback = fm.temporaryDirectory.appendingPathComponent("ring-update-\(suffix)")
            try fm.createDirectory(at: fallback, withIntermediateDirectories: true)
            tempDir = fallback
        }
        let stagedApp = tempDir.appendingPathComponent("ring-staged")
        do {
            let downloaded = tempDir.appendingPathComponent(downloadFilename)
            try downloadFile(from: release.downloadURL, to: downloaded, userAgent: userAgent, session: session)
            if let expected = release.sha256 {
                let actual = try sha256Hex(ofFile: downloaded)
                guard actual == expected else {
                    Log.error("update SHA-256 mismatch: expected \(expected), got \(actual)")
                    throw UpdateError.checksumMismatch
                }
            } else {
                Log.warn("update asset \(release.assetName) has no SHA-256 digest; relying on HTTPS and bundle verification")
            }
            onUnpacking()
            if downloadFilename == "update.dmg" {
                try extractFromDMG(downloaded, to: stagedApp, tempDir: tempDir)
            } else {
                try extractFromZip(downloaded, to: stagedApp, tempDir: tempDir)
            }
            let expectedTeamID = targetApp.flatMap(bundleTeamIdentifier(at:))
            try validateBundle(at: stagedApp, expectedVersion: release.version, expectedTeamID: expectedTeamID)
            try? fm.removeItem(at: downloaded)
            return (stagedApp, tempDir)
        } catch {
            unregisterFromLaunchServices(stagedApp)
            try? fm.removeItem(at: tempDir)
            throw error
        }
    }

    private final class TrustedRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var _rejectedURL: String?

        var rejectedURL: String? {
            lock.lock()
            defer { lock.unlock() }
            return _rejectedURL
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard let nextURL = request.url, Updater.isTrustedGitHubURL(nextURL) else {
                let blocked = request.url?.absoluteString ?? ""
                lock.lock()
                if _rejectedURL == nil { _rejectedURL = blocked }
                lock.unlock()
                completionHandler(nil)
                task.cancel()
                return
            }
            completionHandler(request)
        }
    }

    private static func makeTrustedSession(
        basedOn session: URLSession,
        resourceTimeout: TimeInterval
    ) -> (session: URLSession, delegate: TrustedRedirectDelegate) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = session.configuration.protocolClasses
        configuration.timeoutIntervalForResource = resourceTimeout
        let delegate = TrustedRedirectDelegate()
        return (URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil), delegate)
    }

    static func downloadFile(from url: URL, to destination: URL, userAgent: String, session: URLSession) throws {
        guard isTrustedGitHubURL(url) else { throw UpdateError.untrustedURL(url.absoluteString) }
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (downloadSession, redirectDelegate) = makeTrustedSession(basedOn: session, resourceTimeout: 300)
        defer { downloadSession.finishTasksAndInvalidate() }
        let semaphore = DispatchSemaphore(value: 0)
        var outcome: Result<Void, Error> = .failure(UpdateError.downloadFailed("Download did not finish"))
        downloadSession.downloadTask(with: request) { fileURL, response, error in
            defer { semaphore.signal() }
            if let rejectedURL = redirectDelegate.rejectedURL {
                outcome = .failure(UpdateError.untrustedURL(rejectedURL))
                return
            }
            if let error {
                outcome = .failure(UpdateError.downloadFailed(error.localizedDescription))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                outcome = .failure(UpdateError.downloadFailed("No HTTP response"))
                return
            }
            if let finalURL = http.url, !isTrustedGitHubURL(finalURL) {
                outcome = .failure(UpdateError.untrustedURL(finalURL.absoluteString))
                return
            }
            guard http.statusCode == 200, let fileURL else {
                outcome = .failure(UpdateError.downloadFailed("HTTP \(http.statusCode)"))
                return
            }
            do {
                try FileManager.default.moveItem(at: fileURL, to: destination)
                outcome = .success(())
            } catch {
                outcome = .failure(UpdateError.downloadFailed(error.localizedDescription))
            }
        }.resume()
        semaphore.wait()
        try outcome.get()
    }

    private static func extractFromDMG(_ dmgURL: URL, to stagedApp: URL, tempDir: URL) throws {
        let mountDir = tempDir.appendingPathComponent("mount")
        try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
        let attach = runProcess("/usr/bin/hdiutil", ["attach", dmgURL.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mountDir.path])
        guard attach.status == 0 else {
            Log.error("hdiutil attach failed: \(attach.output)")
            throw UpdateError.extractionFailed("The update could not be unpacked. Your current version is unchanged.")
        }
        let sourceApp = mountDir.appendingPathComponent("ring.app")
        defer {
            unregisterFromLaunchServices(sourceApp)
            _ = runProcess("/usr/bin/hdiutil", ["detach", mountDir.path, "-force"])
        }
        guard FileManager.default.fileExists(atPath: sourceApp.path) else {
            Log.error("DMG does not contain ring.app")
            throw UpdateError.invalidBundle("The update could not be verified. Your current version is unchanged.")
        }
        let copy = runProcess("/usr/bin/ditto", [sourceApp.path, stagedApp.path])
        guard copy.status == 0 else {
            Log.error("ditto copy failed: \(copy.output)")
            throw UpdateError.extractionFailed("The update could not be unpacked. Your current version is unchanged.")
        }
    }

    private static func extractFromZip(_ zipURL: URL, to stagedApp: URL, tempDir: URL) throws {
        let unpackDir = tempDir.appendingPathComponent("unpack")
        try FileManager.default.createDirectory(at: unpackDir, withIntermediateDirectories: true)
        let unpack = runProcess("/usr/bin/ditto", ["-x", "-k", zipURL.path, unpackDir.path])
        guard unpack.status == 0 else {
            Log.error("ditto unzip failed: \(unpack.output)")
            throw UpdateError.extractionFailed("The update could not be unpacked. Your current version is unchanged.")
        }
        let sourceApp = unpackDir.appendingPathComponent("ring.app")
        defer { unregisterFromLaunchServices(sourceApp) }
        guard FileManager.default.fileExists(atPath: sourceApp.path) else {
            Log.error("archive does not contain ring.app")
            throw UpdateError.invalidBundle("The update could not be verified. Your current version is unchanged.")
        }
        try FileManager.default.moveItem(at: sourceApp, to: stagedApp)
    }

    private static func bundleTeamIdentifier(at appURL: URL) -> String? {
        let inspect = runProcess("/usr/bin/codesign", ["-dv", appURL.path])
        guard inspect.status == 0 else { return nil }
        for line in inspect.output.split(whereSeparator: \.isNewline) {
            let prefix = "TeamIdentifier="
            guard line.hasPrefix(prefix) else { continue }
            let value = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value != "not set" else { return nil }
            return value
        }
        return nil
    }

    static func validateBundle(
        at appURL: URL,
        expectedVersion: ReleaseVersion,
        expectedTeamID: String? = nil
    ) throws {
        let unslashed = URL(fileURLWithPath: appURL.path, isDirectory: false)
        let values = try? unslashed.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard values?.isSymbolicLink != true, values?.isDirectory == true else {
            Log.error("update bundle is not a regular directory at \(appURL.path)")
            throw UpdateError.invalidBundle("The update could not be verified. Your current version is unchanged.")
        }
        let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let info = NSDictionary(contentsOf: infoURL),
              info["CFBundleIdentifier"] as? String == bundleIdentifier,
              info["CFBundleExecutable"] as? String == "ring" else {
            Log.error("update bundle metadata mismatch at \(appURL.path)")
            throw UpdateError.invalidBundle("The update could not be verified. Your current version is unchanged.")
        }
        guard let shortVersion = info["CFBundleShortVersionString"] as? String,
              shortVersion != "VERSION",
              let bundleVersion = ReleaseVersion(shortVersion),
              bundleVersion == expectedVersion else {
            Log.error("update bundle version mismatch at \(appURL.path): expected \(expectedVersion)")
            throw UpdateError.invalidBundle("The update could not be verified. Your current version is unchanged.")
        }
        let executable = appURL.appendingPathComponent("Contents/MacOS/ring")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            Log.error("update missing ring executable at \(appURL.path)")
            throw UpdateError.invalidBundle("The update could not be verified. Your current version is unchanged.")
        }
        let verify = runProcess("/usr/bin/codesign", ["--verify", "--strict", "--deep", appURL.path])
        guard verify.status == 0 else {
            Log.error("update codesign verification failed: \(verify.output)")
            throw UpdateError.invalidBundle("The update could not be verified. Your current version is unchanged.")
        }
        if let expectedTeamID {
            let actualTeamID = bundleTeamIdentifier(at: appURL)
            guard actualTeamID == expectedTeamID else {
                Log.error("update bundle team identifier mismatch at \(appURL.path): expected \(expectedTeamID), got \(actualTeamID ?? "none")")
                throw UpdateError.invalidBundle("The update could not be verified. Your current version is unchanged.")
            }
        }
    }

    static func isHelperAlive(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        let waited = waitpid(pid, nil, WNOHANG)
        if waited == pid { return false }
        if waited == 0 { return true }
        return kill(pid, 0) == 0
    }

    static func spawnSwapAndRelaunch(
        targetApp: URL,
        stagedApp: URL,
        tempDir: URL,
        waitIterations: Int = 400
    ) throws -> pid_t {
        let arguments = ["/bin/sh"] + swapAndRelaunchArguments(
            oldPID: getpid(),
            targetApp: targetApp,
            stagedApp: stagedApp,
            tempDir: tempDir,
            waitIterations: waitIterations
        )
        var fileActions: posix_spawn_file_actions_t?
        let initActionsStatus = posix_spawn_file_actions_init(&fileActions)
        guard initActionsStatus == 0 else {
            throw UpdateError.swapFailed(String(cString: strerror(initActionsStatus)))
        }
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        for (fd, flags) in [(STDIN_FILENO, O_RDONLY), (STDOUT_FILENO, O_WRONLY), (STDERR_FILENO, O_WRONLY)] {
            let status = posix_spawn_file_actions_addopen(&fileActions, fd, "/dev/null", flags, 0)
            guard status == 0 else {
                throw UpdateError.swapFailed(String(cString: strerror(status)))
            }
        }

        var attr: posix_spawnattr_t?
        let initAttrStatus = posix_spawnattr_init(&attr)
        guard initAttrStatus == 0 else {
            throw UpdateError.swapFailed(String(cString: strerror(initAttrStatus)))
        }
        defer { posix_spawnattr_destroy(&attr) }
        let setFlagsStatus = posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        guard setFlagsStatus == 0 else {
            throw UpdateError.swapFailed(String(cString: strerror(setFlagsStatus)))
        }

        var argv = arguments.map { strdup($0) }
        argv.append(nil)
        defer { for ptr in argv { free(ptr) } }

        var envp = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") }
        envp.append(nil)
        defer { for ptr in envp { free(ptr) } }

        var pid: pid_t = 0
        let status = posix_spawn(&pid, "/bin/sh", &fileActions, &attr, &argv, &envp)
        guard status == 0 else {
            throw UpdateError.swapFailed(String(cString: strerror(status)))
        }
        return pid
    }

    private static func runProcess(_ path: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (process.terminationStatus, text)
        } catch {
            return (1, error.localizedDescription)
        }
    }
}
