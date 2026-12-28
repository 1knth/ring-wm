import AppKit
import Foundation
import Testing
@testable import RingApp

private final class MockUpdaterURLProtocol: URLProtocol {
    enum Action {
        case response(statusCode: Int, headers: [String: String], body: Data)
        case redirect(location: URL, statusCode: Int)
    }

    private static let lock = NSLock()
    private static var routes: [URL: Action] = [:]
    private static var requested: [URL] = []

    static func register(_ url: URL, action: Action) {
        lock.lock()
        routes[url] = action
        lock.unlock()
    }

    static func unregister(_ urls: [URL]) {
        lock.lock()
        for url in urls { routes.removeValue(forKey: url) }
        lock.unlock()
    }

    static func resetRequests(matching prefix: String) {
        lock.lock()
        requested.removeAll { $0.absoluteString.contains(prefix) }
        lock.unlock()
    }

    static func requestedURLs(matching prefix: String) -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return requested.filter { $0.absoluteString.contains(prefix) }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let url = request.url else { return false }
        lock.lock()
        defer { lock.unlock() }
        return routes[url] != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.lock.lock()
        Self.requested.append(url)
        let action = Self.routes[url]
        Self.lock.unlock()

        switch action {
        case .response(let statusCode, let headers, let body):
            let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case .redirect(let location, let statusCode):
            let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": location.absoluteString]
            )!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: location), redirectResponse: response)
        case nil:
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
        }
    }

    override func stopLoading() {}
}

private func makeMockSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockUpdaterURLProtocol.self]
    return URLSession(configuration: config)
}

private func createDummyBundle(
    at appURL: URL,
    bundleIdentifier: String?,
    shortVersion: String?,
    withExecutable: Bool,
    executableName: String = "ring",
    adHocSign: Bool = false
) throws {
    let fm = FileManager.default
    let contents = appURL.appendingPathComponent("Contents")
    let macos = contents.appendingPathComponent("MacOS")
    try fm.createDirectory(at: macos, withIntermediateDirectories: true)
    var plist: [String: Any] = [:]
    if let bundleIdentifier { plist["CFBundleIdentifier"] = bundleIdentifier }
    if let shortVersion { plist["CFBundleShortVersionString"] = shortVersion }
    if withExecutable { plist["CFBundleExecutable"] = executableName }
    (plist as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"), atomically: true)
    if withExecutable {
        let executable = macos.appendingPathComponent("ring")
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: executable)
        if executableName != "ring" {
            let alt = macos.appendingPathComponent(executableName)
            try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: alt)
        }
    }
    if adHocSign {
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", "--deep", appURL.path]
        sign.standardOutput = FileHandle.nullDevice
        sign.standardError = FileHandle.nullDevice
        try sign.run()
        sign.waitUntilExit()
        #expect(sign.terminationStatus == 0)
    }
}

@Suite(.serialized) struct UpdaterTests {
    @Test func releaseVersionParsesAndComparesSemverAndTwoPartVersions() throws {
        let v03 = try #require(ReleaseVersion("v0.3"))
        let v030 = try #require(ReleaseVersion("0.3.0"))
        let v04rc1 = try #require(ReleaseVersion("v0.4-rc1"))
        let v04RC1 = try #require(ReleaseVersion("v0.4-RC1"))
        let v04 = try #require(ReleaseVersion("v0.4"))
        let v010 = try #require(ReleaseVersion("0.10"))

        #expect(v03 == v030)
        #expect(v04rc1 == v04RC1)
        #expect(!(v04rc1 < v04RC1) && !(v04RC1 < v04rc1))
        #expect(v03 < v04rc1)
        #expect(v04rc1 < v04)
        #expect(v04 < v010)
        #expect(ReleaseVersion("dev") == nil)
        #expect(ReleaseVersion("") == nil)
        #expect(ReleaseVersion("v0.4-") == nil)
        #expect(Updater.isUpdateAvailable(current: "0.3", latest: v04))
        #expect(!Updater.isUpdateAvailable(current: "0.4", latest: v04))
        #expect(!Updater.isUpdateAvailable(current: "dev", latest: v04))
    }

    @Test func symlinkedCLIResolvesAppBundleVersionAndTarget() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ring-symlink-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let ringApp = root.appendingPathComponent("Applications/ring.app")
        try createDummyBundle(at: ringApp, bundleIdentifier: Updater.bundleIdentifier, shortVersion: "0.4", withExecutable: true)

        let otherApp = root.appendingPathComponent("Applications/Other.app")
        try createDummyBundle(at: otherApp, bundleIdentifier: "com.other.app", shortVersion: "9.9", withExecutable: true)

        let binDir = root.appendingPathComponent(".local/bin")
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
        let ringLink = binDir.appendingPathComponent("ring")
        try fm.createSymbolicLink(at: ringLink, withDestinationURL: ringApp.appendingPathComponent("Contents/MacOS/ring"))
        let otherLink = binDir.appendingPathComponent("other")
        try fm.createSymbolicLink(at: otherLink, withDestinationURL: otherApp.appendingPathComponent("Contents/MacOS/ring"))

        let unbundledDir = root.appendingPathComponent(".build/debug")
        try fm.createDirectory(at: unbundledDir, withIntermediateDirectories: true)
        let unbundledBin = unbundledDir.appendingPathComponent("ring")
        try Data().write(to: unbundledBin)

        let resolvedRing = ringApp.resolvingSymlinksInPath()
        #expect(Updater.resolvedAppBundleURL(bundleURL: binDir, executableURL: ringLink) == resolvedRing)
        #expect(Updater.resolvedAppBundleURL(bundleURL: unbundledDir, executableURL: unbundledBin) == nil)

        #expect(Ring.resolveVersion(infoVersion: nil, bundleURL: binDir, executableURL: ringLink) == "0.4")
        #expect(Ring.resolveVersion(infoVersion: "VERSION", bundleURL: binDir, executableURL: ringLink) == "0.4")
        #expect(Ring.resolveVersion(infoVersion: nil, bundleURL: binDir, executableURL: otherLink) == "dev")
        #expect(Updater.bundleVersion(at: otherApp) == nil)
        #expect(Ring.resolveVersion(infoVersion: nil, bundleURL: unbundledDir, executableURL: unbundledBin) == "dev")

        #expect(
            Updater.installTarget(bundleURL: binDir, executableURL: ringLink, bundleIdentifier: nil, isWritable: { _ in true })
                == .success(resolvedRing)
        )
        #expect(
            Updater.cliInstallTarget(
                bundleURL: binDir,
                executableURL: ringLink,
                bundleIdentifier: nil,
                standardAppURL: root.appendingPathComponent("missing.app"),
                isWritable: { _ in true }
            ) == .success(resolvedRing)
        )

        if case .failure(.notInstalledAsApp) = Updater.installTarget(
            bundleURL: binDir,
            executableURL: otherLink,
            bundleIdentifier: Updater.bundleIdentifier,
            isWritable: { _ in true }
        ) {
        } else {
            Issue.record("expected symlink to non-ring app bundle to be rejected even with matching injected bundleIdentifier")
        }

        if case .failure(.notInstalledAsApp) = Updater.installTarget(
            bundleURL: binDir,
            executableURL: otherLink,
            bundleIdentifier: nil,
            isWritable: { _ in true }
        ) {
        } else {
            Issue.record("expected symlink to non-ring app bundle to be rejected")
        }

        if case .failure(.notInstalledAsApp) = Updater.cliInstallTarget(
            bundleURL: unbundledDir,
            executableURL: unbundledBin,
            bundleIdentifier: nil,
            standardAppURL: otherApp,
            isWritable: { _ in true }
        ) {
        } else {
            Issue.record("expected standard fallback with wrong bundle identifier to be rejected")
        }

        #expect(
            Updater.cliInstallTarget(
                bundleURL: unbundledDir,
                executableURL: unbundledBin,
                bundleIdentifier: nil,
                standardAppURL: ringApp,
                isWritable: { _ in true }
            ) == .success(resolvedRing)
        )
    }

    @Test func parseReleaseSelectsZipOverDMGAndParsesDigest() throws {
        let digest = String(repeating: "a", count: 64)
        let payload = """
        {
          "tag_name": "v0.4",
          "html_url": "https://github.com/1knth/ring-wm/releases/tag/v0.4",
          "draft": false,
          "prerelease": false,
          "body": "Release notes",
          "assets": [
            {
              "name": "Ring-0.4.dmg",
              "browser_download_url": "https://github.com/1knth/ring-wm/releases/download/v0.4/Ring-0.4.dmg",
              "digest": "sha256:\(String(repeating: "b", count: 64))"
            },
            {
              "name": "ring.app.zip",
              "browser_download_url": "https://github.com/1knth/ring-wm/releases/download/v0.4/ring.app.zip",
              "digest": "sha256:\(digest)"
            }
          ]
        }
        """
        let release = try Updater.parseRelease(data: Data(payload.utf8))
        #expect(release.tagName == "v0.4")
        #expect(release.version == ReleaseVersion("0.4"))
        #expect(release.assetName == "ring.app.zip")
        #expect(release.sha256 == digest)
    }

    @Test func parseReleaseFallsBackToDMGAndRejectsUntrustedOrDraft() throws {
        let dmgPayload = """
        {
          "tag_name": "v0.3",
          "html_url": "https://github.com/1knth/ring-wm/releases/tag/v0.3",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "Ring-0.3.dmg",
              "browser_download_url": "https://github.com/1knth/ring-wm/releases/download/v0.3/Ring-0.3.dmg",
              "digest": "sha256:55e90592139d4640f4911e15ef9fe14f8f5886a42510ce0e5a42795dac90a45b"
            }
          ]
        }
        """
        let release = try Updater.parseRelease(data: Data(dmgPayload.utf8))
        #expect(release.assetName == "Ring-0.3.dmg")
        #expect(release.sha256 == "55e90592139d4640f4911e15ef9fe14f8f5886a42510ce0e5a42795dac90a45b")

        let untrustedPayload = """
        {
          "tag_name": "v0.4",
          "html_url": "https://github.com/1knth/ring-wm/releases/tag/v0.4",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "Ring-0.4.dmg",
              "browser_download_url": "https://example.com/Ring-0.4.dmg"
            }
          ]
        }
        """
        #expect(throws: UpdateError.self) {
            _ = try Updater.parseRelease(data: Data(untrustedPayload.utf8))
        }

        let draftPayload = """
        {
          "tag_name": "v0.4",
          "html_url": "https://github.com/1knth/ring-wm/releases/tag/v0.4",
          "draft": true,
          "prerelease": false,
          "assets": []
        }
        """
        #expect(throws: UpdateError.self) {
            _ = try Updater.parseRelease(data: Data(draftPayload.utf8))
        }
    }

    @Test func parseReleaseRejectsPathTraversalAssetNamesAndSanitizesDownloadFilename() throws {
        for badName in ["../ring.dmg", "dir/ring.zip", "dir\\\\ring.zip", "a/../ring.dmg"] {
            let payload = """
            {
              "tag_name": "v0.4",
              "html_url": "https://github.com/1knth/ring-wm/releases/tag/v0.4",
              "draft": false,
              "prerelease": false,
              "assets": [
                {
                  "name": "\(badName)",
                  "browser_download_url": "https://github.com/1knth/ring-wm/releases/download/v0.4/ring.zip"
                }
              ]
            }
            """
            #expect(throws: UpdateError.invalidResponse("Release asset has an invalid filename")) {
                _ = try Updater.parseRelease(data: Data(payload.utf8))
            }
        }

        #expect(Updater.stagedDownloadFilename(forAssetName: "../Ring-0.4.dmg") == "update.dmg")
        #expect(Updater.stagedDownloadFilename(forAssetName: "dir/ring.app.zip") == "update.zip")
        #expect(Updater.stagedDownloadFilename(forAssetName: "ring.tar.gz") == nil)

        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("ring-safe-zip-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let sourceApp = work.appendingPathComponent("ring.app")
        try createDummyBundle(at: sourceApp, bundleIdentifier: Updater.bundleIdentifier, shortVersion: "0.4", withExecutable: true, adHocSign: true)
        let archiveURL = work.appendingPathComponent("payload.zip")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", "--keepParent", sourceApp.path, archiveURL.path]
        try zip.run()
        zip.waitUntilExit()
        #expect(zip.terminationStatus == 0)

        let zipData = try Data(contentsOf: archiveURL)
        let downloadURL = try #require(URL(string: "https://github.com/1knth/ring-wm/releases/download/v0.4/safe-name-\(UUID().uuidString).zip"))
        MockUpdaterURLProtocol.register(downloadURL, action: .response(statusCode: 200, headers: [:], body: zipData))
        defer { MockUpdaterURLProtocol.unregister([downloadURL]) }

        let escapedName = "../escaped-\(UUID().uuidString).zip"
        let release = RemoteRelease(
            tagName: "v0.4",
            version: try #require(ReleaseVersion("0.4")),
            releaseURL: try #require(URL(string: "https://github.com/1knth/ring-wm/releases/tag/v0.4")),
            assetName: escapedName,
            downloadURL: downloadURL,
            sha256: nil
        )
        let staleDir = work.appendingPathComponent(".ring-update-stale")
        let recentDir = work.appendingPathComponent(".ring-update-recent")
        let unrelatedDir = work.appendingPathComponent(".other-dir")
        let symlinkTarget = work.appendingPathComponent("symlink-target")
        let symlinkDir = work.appendingPathComponent(".ring-update-link")
        for dir in [staleDir, recentDir, unrelatedDir, symlinkTarget] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try fm.createSymbolicLink(at: symlinkDir, withDestinationURL: symlinkTarget)
        let oldDate = Date().addingTimeInterval(-900)
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: staleDir.path)
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: unrelatedDir.path)
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: symlinkTarget.path)

        let staged = try Updater.downloadAndStage(
            release,
            userAgent: "ring/0.3",
            session: makeMockSession(),
            targetApp: work.appendingPathComponent("installed-ring.app"),
            onUnpacking: {}
        )
        defer { try? fm.removeItem(at: staged.tempDir) }
        #expect(fm.fileExists(atPath: staged.appURL.path))
        #expect(staged.appURL.lastPathComponent == "ring-staged")
        #expect(staged.tempDir.deletingLastPathComponent().resolvingSymlinksInPath() == work.resolvingSymlinksInPath())
        #expect(staged.tempDir.lastPathComponent.hasPrefix(".ring-update-"))
        #expect(!fm.fileExists(atPath: staleDir.path))
        #expect(fm.fileExists(atPath: recentDir.path))
        #expect(fm.fileExists(atPath: unrelatedDir.path))
        #expect(fm.fileExists(atPath: symlinkDir.path))
        #expect(fm.fileExists(atPath: symlinkTarget.path))
        let escapedTarget = fm.temporaryDirectory.appendingPathComponent(String(escapedName.dropFirst(3)))
        #expect(!fm.fileExists(atPath: escapedTarget.path))
    }

    @Test func parseReleaseIgnoresBadUnselectedAssetsWhenPreferredZipIsValid() throws {
        let validDigest = String(repeating: "c", count: 64)
        let payload = """
        {
          "tag_name": "v0.4",
          "html_url": "https://github.com/1knth/ring-wm/releases/tag/v0.4",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "../Ring-0.4.dmg",
              "browser_download_url": "https://evil.example/Ring-0.4.dmg",
              "digest": "sha256:bad"
            },
            {
              "name": "ring-symbols.zip",
              "browser_download_url": "https://github.com/1knth/ring-wm/releases/download/v0.4/ring-symbols.zip",
              "digest": "md5:1234"
            },
            {
              "name": "ring.app.zip",
              "browser_download_url": "https://github.com/1knth/ring-wm/releases/download/v0.4/ring.app.zip",
              "digest": "sha256:\(validDigest)"
            }
          ]
        }
        """
        let release = try Updater.parseRelease(data: Data(payload.utf8))
        #expect(release.assetName == "ring.app.zip")
        #expect(release.sha256 == validDigest)
    }

    @Test func parseReleaseRejectsUnrelatedGitHubRepositoryURLs() throws {
        let foreignHTML = """
        {
          "tag_name": "v0.4",
          "html_url": "https://github.com/other/repo/releases/tag/v0.4",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "ring.app.zip",
              "browser_download_url": "https://github.com/1knth/ring-wm/releases/download/v0.4/ring.app.zip"
            }
          ]
        }
        """
        #expect(throws: UpdateError.untrustedURL("https://github.com/other/repo/releases/tag/v0.4")) {
            _ = try Updater.parseRelease(data: Data(foreignHTML.utf8))
        }

        for badDownload in [
            "https://github.com/other/repo/releases/download/v0.4/ring.app.zip",
            "https://github.com/1knth/ring-wm-evil/releases/download/v0.4/ring.app.zip",
            "https://github.com/1knth/ring-wm/../other/releases/download/v0.4/ring.app.zip",
        ] {
            let payload = """
            {
              "tag_name": "v0.4",
              "html_url": "https://github.com/1knth/ring-wm/releases/tag/v0.4",
              "draft": false,
              "prerelease": false,
              "assets": [
                {
                  "name": "ring.app.zip",
                  "browser_download_url": "\(badDownload)"
                }
              ]
            }
            """
            #expect(throws: UpdateError.untrustedURL(badDownload)) {
                _ = try Updater.parseRelease(data: Data(payload.utf8))
            }
        }

        let mixedCasePayload = """
        {
          "tag_name": "v0.4",
          "html_url": "https://github.com/1KNTH/Ring-WM/releases/tag/v0.4",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "ring.app.zip",
              "browser_download_url": "https://github.com/1KNTH/Ring-WM/releases/download/v0.4/ring.app.zip"
            }
          ]
        }
        """
        let release = try Updater.parseRelease(data: Data(mixedCasePayload.utf8))
        #expect(release.assetName == "ring.app.zip")
    }

    @Test func parseReleaseRejectsMalformedNonNullDigestAndAllowsAbsentOrNull() throws {
        for badDigestJSON in [#""sha256:short""#, #""md5:55e90592139d4640f4911e15ef9fe14f""#, #""""#, "12345"] {
            let payload = """
            {
              "tag_name": "v0.4",
              "html_url": "https://github.com/1knth/ring-wm/releases/tag/v0.4",
              "draft": false,
              "prerelease": false,
              "assets": [
                {
                  "name": "ring.app.zip",
                  "browser_download_url": "https://github.com/1knth/ring-wm/releases/download/v0.4/ring.app.zip",
                  "digest": \(badDigestJSON)
                }
              ]
            }
            """
            #expect(throws: UpdateError.invalidResponse("Release asset has an invalid SHA-256 digest")) {
                _ = try Updater.parseRelease(data: Data(payload.utf8))
            }
        }

        let nullDigestPayload = """
        {
          "tag_name": "v0.4",
          "html_url": "https://github.com/1knth/ring-wm/releases/tag/v0.4",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "ring.app.zip",
              "browser_download_url": "https://github.com/1knth/ring-wm/releases/download/v0.4/ring.app.zip",
              "digest": null
            }
          ]
        }
        """
        #expect(try Updater.parseRelease(data: Data(nullDigestPayload.utf8)).sha256 == nil)

        let absentDigestPayload = """
        {
          "tag_name": "v0.4",
          "html_url": "https://github.com/1knth/ring-wm/releases/tag/v0.4",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "ring.app.zip",
              "browser_download_url": "https://github.com/1knth/ring-wm/releases/download/v0.4/ring.app.zip"
            }
          ]
        }
        """
        #expect(try Updater.parseRelease(data: Data(absentDigestPayload.utf8)).sha256 == nil)
    }

    @Test func trustedURLAllowlistRejectsHTTPAndArbitrarySubdomains() throws {
        #expect(Updater.isTrustedGitHubURL(try #require(URL(string: "https://github.com/1knth/ring-wm/releases/download/v0.3/Ring-0.3.dmg"))))
        #expect(Updater.isTrustedGitHubURL(try #require(URL(string: "https://release-assets.githubusercontent.com/github-production-release-asset/1"))))
        #expect(Updater.isTrustedGitHubURL(try #require(URL(string: "https://objects.githubusercontent.com/1"))))
        #expect(!Updater.isTrustedGitHubURL(try #require(URL(string: "https://github.com/other/repo/releases/download/v0.3/Ring-0.3.dmg"))))
        #expect(!Updater.isTrustedGitHubURL(try #require(URL(string: "http://github.com/1knth/ring-wm"))))
        #expect(!Updater.isTrustedGitHubURL(try #require(URL(string: "https://raw.githubusercontent.com/1knth/ring-wm/main/Ring.dmg"))))
        #expect(!Updater.isTrustedGitHubURL(try #require(URL(string: "https://evilgithub.com/Ring.dmg"))))
    }

    @Test func fetchLatestReleaseBlocksUntrustedRedirectBeforeContactingHost() async throws {
        let token = UUID().uuidString
        let untrustedURL = try #require(URL(string: "https://evil.example/latest-\(token)"))
        MockUpdaterURLProtocol.resetRequests(matching: Updater.latestReleaseURL.absoluteString)
        MockUpdaterURLProtocol.register(Updater.latestReleaseURL, action: .redirect(location: untrustedURL, statusCode: 302))
        MockUpdaterURLProtocol.register(untrustedURL, action: .response(statusCode: 200, headers: [:], body: Data("{}".utf8)))
        defer {
            MockUpdaterURLProtocol.unregister([Updater.latestReleaseURL, untrustedURL])
            MockUpdaterURLProtocol.resetRequests(matching: Updater.latestReleaseURL.absoluteString)
            MockUpdaterURLProtocol.resetRequests(matching: token)
        }

        let result: Result<RemoteRelease, Error> = await withCheckedContinuation { continuation in
            Updater.fetchLatestRelease(userAgent: "ring/0.3", session: makeMockSession()) { result in
                continuation.resume(returning: result)
            }
        }
        if case .failure(let error as UpdateError) = result {
            #expect(error == .untrustedURL(untrustedURL.absoluteString))
        } else {
            Issue.record("expected fetchLatestRelease to reject untrusted redirect")
        }
        #expect(MockUpdaterURLProtocol.requestedURLs(matching: Updater.latestReleaseURL.absoluteString) == [Updater.latestReleaseURL])
        #expect(MockUpdaterURLProtocol.requestedURLs(matching: token).isEmpty)
    }

    @Test func downloadFileBlocksUntrustedRedirectBeforeContactingHost() throws {
        let token = UUID().uuidString
        let startURL = try #require(URL(string: "https://github.com/1knth/ring-wm/releases/download/v0.4/redirect-evil-\(token).zip"))
        let untrustedURL = try #require(URL(string: "https://evil.example/redirect-evil-\(token).zip"))
        MockUpdaterURLProtocol.register(startURL, action: .redirect(location: untrustedURL, statusCode: 302))
        MockUpdaterURLProtocol.register(untrustedURL, action: .response(statusCode: 200, headers: [:], body: Data("should-not-download".utf8)))
        defer {
            MockUpdaterURLProtocol.unregister([startURL, untrustedURL])
            MockUpdaterURLProtocol.resetRequests(matching: token)
        }

        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("ring-dl-\(token).zip")
        defer { try? FileManager.default.removeItem(at: destination) }

        #expect(throws: UpdateError.untrustedURL(untrustedURL.absoluteString)) {
            try Updater.downloadFile(from: startURL, to: destination, userAgent: "ring/0.3", session: makeMockSession())
        }
        #expect(MockUpdaterURLProtocol.requestedURLs(matching: token) == [startURL])
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func downloadFileFollowsTrustedGitHubRedirect() throws {
        let token = UUID().uuidString
        let startURL = try #require(URL(string: "https://github.com/1knth/ring-wm/releases/download/v0.4/redirect-ok-\(token).zip"))
        let trustedURL = try #require(URL(string: "https://objects.githubusercontent.com/redirect-ok-\(token).zip"))
        MockUpdaterURLProtocol.register(startURL, action: .redirect(location: trustedURL, statusCode: 302))
        MockUpdaterURLProtocol.register(trustedURL, action: .response(statusCode: 200, headers: [:], body: Data("trusted-bytes".utf8)))
        defer {
            MockUpdaterURLProtocol.unregister([startURL, trustedURL])
            MockUpdaterURLProtocol.resetRequests(matching: token)
        }

        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("ring-dl-\(token).zip")
        defer { try? FileManager.default.removeItem(at: destination) }

        try Updater.downloadFile(from: startURL, to: destination, userAgent: "ring/0.3", session: makeMockSession())
        #expect(MockUpdaterURLProtocol.requestedURLs(matching: token) == [startURL, trustedURL])
        #expect(try Data(contentsOf: destination) == Data("trusted-bytes".utf8))
    }

    @Test func sha256HexMatchesKnownDigest() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("ring-sha-\(UUID().uuidString)")
        try Data("ring-update-test".utf8).write(to: temp)
        defer { try? FileManager.default.removeItem(at: temp) }
        #expect(try Updater.sha256Hex(ofFile: temp) == "aabbb38ecc3656aebf4d6b355258c1eb6a6258d60f5beb37059050aeaa35e692")
    }

    @Test func installTargetValidatesBundleLocationAndWritability() {
        let app = URL(fileURLWithPath: "/Applications/ring-test-\(UUID().uuidString).app")
        #expect(Updater.installTarget(bundleURL: app, bundleIdentifier: Updater.bundleIdentifier, isWritable: { _ in true }) == .success(app))

        let bare = URL(fileURLWithPath: "/tmp/ring")
        if case .failure(.notInstalledAsApp) = Updater.installTarget(bundleURL: bare, bundleIdentifier: nil, isWritable: { _ in true }) {
        } else {
            Issue.record("expected non-bundle binary to be rejected")
        }

        let dmg = URL(fileURLWithPath: "/Volumes/Ring 0.4/ring.app")
        if case .failure(.notInstalledAsApp) = Updater.installTarget(bundleURL: dmg, bundleIdentifier: Updater.bundleIdentifier, isWritable: { _ in true }) {
        } else {
            Issue.record("expected mounted volume bundle to be rejected")
        }

        let translocated = URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/abc/d/ring.app")
        if case .failure(.notInstalledAsApp) = Updater.installTarget(bundleURL: translocated, bundleIdentifier: Updater.bundleIdentifier, isWritable: { _ in true }) {
        } else {
            Issue.record("expected translocated bundle to be rejected")
        }

        if case .failure(.notWritable) = Updater.installTarget(bundleURL: app, bundleIdentifier: Updater.bundleIdentifier, isWritable: { _ in false }) {
        } else {
            Issue.record("expected non-writable parent to be rejected")
        }
    }

    @Test func validateBundleEnforcesBundleIDVersionAndSignature() throws {
        let v04 = try #require(ReleaseVersion("0.4"))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ring-bundle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let wrongID = root.appendingPathComponent("wrong-id.app")
        try createDummyBundle(at: wrongID, bundleIdentifier: "com.other.app", shortVersion: "0.4", withExecutable: true)
        #expect(throws: UpdateError.self) {
            try Updater.validateBundle(at: wrongID, expectedVersion: v04)
        }

        let missingVersion = root.appendingPathComponent("missing-version.app")
        try createDummyBundle(at: missingVersion, bundleIdentifier: Updater.bundleIdentifier, shortVersion: nil, withExecutable: true, adHocSign: true)
        #expect(throws: UpdateError.self) {
            try Updater.validateBundle(at: missingVersion, expectedVersion: v04)
        }

        let unparseableVersion = root.appendingPathComponent("unparseable-version.app")
        try createDummyBundle(at: unparseableVersion, bundleIdentifier: Updater.bundleIdentifier, shortVersion: "VERSION", withExecutable: true, adHocSign: true)
        #expect(throws: UpdateError.self) {
            try Updater.validateBundle(at: unparseableVersion, expectedVersion: v04)
        }

        let mismatchedVersion = root.appendingPathComponent("mismatched-version.app")
        try createDummyBundle(at: mismatchedVersion, bundleIdentifier: Updater.bundleIdentifier, shortVersion: "0.3", withExecutable: true, adHocSign: true)
        #expect(throws: UpdateError.self) {
            try Updater.validateBundle(at: mismatchedVersion, expectedVersion: v04)
        }

        let missingExec = root.appendingPathComponent("missing-exec.app")
        try createDummyBundle(at: missingExec, bundleIdentifier: Updater.bundleIdentifier, shortVersion: "0.4", withExecutable: false)
        do {
            try Updater.validateBundle(at: missingExec, expectedVersion: v04)
            Issue.record("expected missing executable to throw")
        } catch let error as UpdateError {
            #expect(error.localizedDescription == "The update could not be verified. Your current version is unchanged.")
        }

        let validApp = root.appendingPathComponent("valid.app")
        try createDummyBundle(at: validApp, bundleIdentifier: Updater.bundleIdentifier, shortVersion: "0.4.0", withExecutable: true, adHocSign: true)
        try Updater.validateBundle(at: validApp, expectedVersion: v04)
        try Updater.validateBundle(at: validApp, expectedVersion: v04, expectedTeamID: nil)

        let stagedNoExt = root.appendingPathComponent("ring-staged")
        try FileManager.default.copyItem(at: validApp, to: stagedNoExt)
        try Updater.validateBundle(at: stagedNoExt, expectedVersion: v04)
        try Updater.validateBundle(at: stagedNoExt, expectedVersion: v04, expectedTeamID: nil)

        #expect(throws: UpdateError.self) {
            try Updater.validateBundle(at: validApp, expectedVersion: v04, expectedTeamID: "AB12CD34EF")
        }

        let symlinkApp = root.appendingPathComponent("symlink.app")
        try FileManager.default.createSymbolicLink(at: symlinkApp, withDestinationURL: validApp)
        #expect(throws: UpdateError.self) {
            try Updater.validateBundle(at: symlinkApp, expectedVersion: v04)
        }

        let wrongExec = root.appendingPathComponent("wrong-exec.app")
        try createDummyBundle(
            at: wrongExec,
            bundleIdentifier: Updater.bundleIdentifier,
            shortVersion: "0.4",
            withExecutable: true,
            executableName: "other",
            adHocSign: true
        )
        #expect(throws: UpdateError.self) {
            try Updater.validateBundle(at: wrongExec, expectedVersion: v04)
        }
    }

    @MainActor
    @Test func alertPresentationBlocksReentryWhileQueuedOrModalAndResetsAfterDismiss() async throws {
        let suiteName = "ring-updater-reentry-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let payload = """
        {
          "tag_name": "v0.5",
          "html_url": "https://github.com/1knth/ring-wm/releases/tag/v0.5",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "ring.app.zip",
              "browser_download_url": "https://github.com/1knth/ring-wm/releases/download/v0.5/ring.app.zip"
            }
          ]
        }
        """
        MockUpdaterURLProtocol.register(Updater.latestReleaseURL, action: .response(statusCode: 200, headers: [:], body: Data(payload.utf8)))
        defer {
            MockUpdaterURLProtocol.unregister([Updater.latestReleaseURL])
            MockUpdaterURLProtocol.resetRequests(matching: Updater.latestReleaseURL.absoluteString)
        }

        var queuedAlerts: [() -> Void] = []
        var alertCalls = 0
        var updaterRef: Updater?

        let updater = Updater(
            currentVersion: { "0.4" },
            defaults: defaults,
            session: makeMockSession(),
            scheduleAlert: { block in
                queuedAlerts.append(block)
            },
            runAlert: { _, _, _, _, _ in
                alertCalls += 1
                updaterRef?.handleMenuAction { _ in }
                updaterRef?.checkInBackgroundIfDue()
                if case .available(let release) = updaterRef?.state {
                    updaterRef?.install(release) { _ in }
                }
                return .alertThirdButtonReturn
            }
        )
        updaterRef = updater

        updater.handleMenuAction { _ in }
        let deadline = Date().addingTimeInterval(2)
        while queuedAlerts.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(queuedAlerts.count == 1)

        updater.handleMenuAction { _ in }
        updater.checkInBackgroundIfDue()
        #expect(queuedAlerts.count == 1)

        let first = try #require(queuedAlerts.first)
        queuedAlerts.removeFirst()
        first()
        #expect(alertCalls == 1)
        #expect(queuedAlerts.isEmpty)

        updater.handleMenuAction { _ in }
        #expect(queuedAlerts.count == 1)
        let second = try #require(queuedAlerts.first)
        queuedAlerts.removeFirst()
        second()
        #expect(alertCalls == 2)
    }

    @MainActor
    @Test func installBlocksDuplicateCallsWhileBusyAndDoesNotQuitOnSpawnFailure() async throws {
        let fm = FileManager.default
        let release = RemoteRelease(
            tagName: "v0.5",
            version: try #require(ReleaseVersion("0.5")),
            releaseURL: try #require(URL(string: "https://github.com/1knth/ring-wm/releases/tag/v0.5")),
            assetName: "ring.app.zip",
            downloadURL: try #require(URL(string: "https://github.com/1knth/ring-wm/releases/download/v0.5/ring.app.zip")),
            sha256: nil
        )
        let stageGate = DispatchSemaphore(value: 0)
        let stagedTemp = fm.temporaryDirectory.appendingPathComponent("ring-spawn-fail-\(UUID().uuidString)")
        let stagedApp = stagedTemp.appendingPathComponent("ring-staged")
        try fm.createDirectory(at: stagedApp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagedTemp) }

        var stageCalls = 0
        var prepareQuitCalled = false
        var errorTitle: String?

        let updater = Updater(
            currentVersion: { "0.4" },
            scheduleAlert: { $0() },
            runAlert: { title, _, _, _, _ in
                errorTitle = title
                return .alertFirstButtonReturn
            },
            resolveInstallTarget: { .success(URL(fileURLWithPath: "/Applications/ring.app")) },
            stageRelease: { _, _, _, _, onUnpacking in
                stageCalls += 1
                stageGate.wait()
                onUnpacking()
                return (stagedApp, stagedTemp)
            },
            spawnSwap: { _, _, _ in
                throw UpdateError.swapFailed("simulated spawn failure")
            }
        )

        updater.install(release) { _ in prepareQuitCalled = true }
        #expect(updater.state == .downloading(release))

        updater.install(release) { _ in prepareQuitCalled = true }
        updater.handleMenuAction { _ in prepareQuitCalled = true }
        stageGate.signal()

        let deadline = Date().addingTimeInterval(2)
        while errorTitle == nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        #expect(stageCalls == 1)
        #expect(!prepareQuitCalled)
        #expect(errorTitle == "Update failed")
        #expect(updater.state == .available(release))
        #expect(!fm.fileExists(atPath: stagedTemp.path))
    }

    @MainActor
    @Test func installSpawnsSwapHelperBeforeCallingPrepareQuit() async throws {
        let fm = FileManager.default
        let release = RemoteRelease(
            tagName: "v0.5",
            version: try #require(ReleaseVersion("0.5")),
            releaseURL: try #require(URL(string: "https://github.com/1knth/ring-wm/releases/tag/v0.5")),
            assetName: "ring.app.zip",
            downloadURL: try #require(URL(string: "https://github.com/1knth/ring-wm/releases/download/v0.5/ring.app.zip")),
            sha256: nil
        )
        let stagedTemp = fm.temporaryDirectory.appendingPathComponent("ring-spawn-order-\(UUID().uuidString)")
        let stagedApp = stagedTemp.appendingPathComponent("ring-staged")
        try fm.createDirectory(at: stagedApp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagedTemp) }

        var events: [String] = []
        let updater = Updater(
            currentVersion: { "0.4" },
            scheduleAlert: { $0() },
            runAlert: { _, _, _, _, _ in .alertFirstButtonReturn },
            resolveInstallTarget: { .success(URL(fileURLWithPath: "/Applications/ring.app")) },
            stageRelease: { _, _, _, _, onUnpacking in
                onUnpacking()
                return (stagedApp, stagedTemp)
            },
            spawnSwap: { _, _, _ in
                events.append("spawnSwap")
                return getpid()
            }
        )

        updater.install(release) { _ in
            events.append("prepareQuit")
        }

        let deadline = Date().addingTimeInterval(2)
        while events.count < 2, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(events == ["spawnSwap", "prepareQuit"])
    }

    @MainActor
    @Test func alertRunLoopPresentationDoesNotStallMainQueue() async {
        var drainedWhileModal = false
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                Updater.presentOnRunLoop {
                    DispatchQueue.main.async {
                        drainedWhileModal = true
                    }
                    let deadline = Date().addingTimeInterval(0.3)
                    while !drainedWhileModal, Date() < deadline {
                        RunLoop.current.run(mode: .modalPanel, before: Date().addingTimeInterval(0.01))
                    }
                    continuation.resume()
                }
            }
        }
        #expect(drainedWhileModal)
    }

    @Test func swapAndRelaunchPassesPathsAsPositionalArgumentsAndRefusesLivePID() throws {
        let target = URL(fileURLWithPath: "/Applications/ring.app")
        let staged = URL(fileURLWithPath: "/tmp/ring-update/ring-staged")
        let temp = URL(fileURLWithPath: "/tmp/ring-update")
        let args = Updater.swapAndRelaunchArguments(oldPID: 1234, targetApp: target, stagedApp: staged, tempDir: temp)
        #expect(args.count == 8)
        #expect(args[0] == "-c")
        #expect(!args[1].contains(target.path))
        #expect(args[1].contains("trap '' HUP TERM"))
        #expect(args[1].contains("unregister \"$staged\""))
        #expect(args[1].contains("unregister \"$backup\""))
        #expect(args[1].contains("cleanup()"))
        #expect(args[1].contains(#"[ "$i" -lt 400 ]"#))
        #expect(args[1].contains("if kill -0 \"$old_pid\" 2>/dev/null; then\n  cleanup\n  exit 1\nfi"))
        #expect(args[1].contains("rm -rf \"$target\""))
        #expect(args[1].contains("if ! mv \"$backup\" \"$target\"; then\n      unregister \"$staged\"\n      exit 1\n    fi"))
        #expect(args[1].components(separatedBy: #""$open_bin" -n "$target""#).count == 4)
        #expect(args[3] == "1234")
        #expect(args[4] == target.path)
        #expect(args[5] == staged.path)
        #expect(args[6] == "/tmp/ring-update/ring-backup")
        #expect(args[7] == temp.path)

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ring-swap-live-\(UUID().uuidString)")
        let liveTarget = root.appendingPathComponent("ring.app")
        let updateTemp = root.appendingPathComponent("tmp")
        let liveStaged = updateTemp.appendingPathComponent("ring-staged")
        try fm.createDirectory(at: liveTarget, withIntermediateDirectories: true)
        try fm.createDirectory(at: liveStaged, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let targetMarker = liveTarget.appendingPathComponent("marker.txt")
        try Data("original".utf8).write(to: targetMarker)
        try Data("staged".utf8).write(to: liveStaged.appendingPathComponent("marker.txt"))

        let helperPID = try Updater.spawnSwapAndRelaunch(
            targetApp: liveTarget,
            stagedApp: liveStaged,
            tempDir: updateTemp,
            waitIterations: 1
        )
        #expect(helperPID > 0)
        #expect(getsid(helperPID) == helperPID)
        var status: Int32 = 0
        #expect(waitpid(helperPID, &status, 0) == helperPID)
        #expect((status & 0x7f) == 0)
        #expect((status >> 8) == 1)
        #expect(!Updater.isHelperAlive(helperPID))
        #expect(try Data(contentsOf: targetMarker) == Data("original".utf8))
        #expect(!fm.fileExists(atPath: updateTemp.path))
    }

    @Test func swapRenamesNonAppStagedBundleToTargetApp() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ring-swap-ok-\(UUID().uuidString)")
        let targetApp = root.appendingPathComponent("ring.app")
        let tempDir = root.appendingPathComponent(".ring-update-test")
        let stagedApp = tempDir.appendingPathComponent("ring-staged")
        try fm.createDirectory(at: targetApp, withIntermediateDirectories: true)
        try fm.createDirectory(at: stagedApp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try Data("original".utf8).write(to: targetApp.appendingPathComponent("marker.txt"))
        try Data("updated".utf8).write(to: stagedApp.appendingPathComponent("marker.txt"))

        let deadChild = Process()
        deadChild.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try deadChild.run()
        deadChild.waitUntilExit()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = Updater.swapAndRelaunchArguments(
            oldPID: deadChild.processIdentifier,
            targetApp: targetApp,
            stagedApp: stagedApp,
            tempDir: tempDir,
            waitIterations: 1,
            openPath: "/usr/bin/true"
        )
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()

        #expect(process.terminationStatus == 0)
        #expect(try Data(contentsOf: targetApp.appendingPathComponent("marker.txt")) == Data("updated".utf8))
        #expect(!fm.fileExists(atPath: tempDir.path))
    }

    @Test func spawnSwapAndRelaunchDoesNotInheritOpenPipeWriteFD() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ring-swap-cloexec-\(UUID().uuidString)")
        let targetApp = root.appendingPathComponent("ring.app")
        let tempDir = root.appendingPathComponent(".ring-update-cloexec")
        let stagedApp = tempDir.appendingPathComponent("ring-staged")
        try fm.createDirectory(at: targetApp, withIntermediateDirectories: true)
        try fm.createDirectory(at: stagedApp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let pipe = Pipe()
        defer {
            try? pipe.fileHandleForReading.close()
            try? pipe.fileHandleForWriting.close()
        }
        let writeFD = pipe.fileHandleForWriting.fileDescriptor
        let fdFlags = fcntl(writeFD, F_GETFD)
        #expect(fdFlags >= 0)
        #expect(fcntl(writeFD, F_SETFD, fdFlags & ~FD_CLOEXEC) == 0)

        let helperPID = try Updater.spawnSwapAndRelaunch(
            targetApp: targetApp,
            stagedApp: stagedApp,
            tempDir: tempDir,
            waitIterations: 200
        )
        defer {
            _ = kill(-helperPID, SIGKILL)
            var status: Int32 = 0
            _ = waitpid(helperPID, &status, 0)
        }

        #expect(Updater.isHelperAlive(helperPID))
        try pipe.fileHandleForWriting.close()

        var pfd = pollfd(fd: pipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN | POLLHUP), revents: 0)
        let ready = poll(&pfd, 1, 1000)
        #expect(ready == 1)
        var byte: UInt8 = 0
        #expect(read(pipe.fileHandleForReading.fileDescriptor, &byte, 1) == 0)
        #expect(Updater.isHelperAlive(helperPID))
    }

    @Test func swapRollbackRemovesPartialTargetWithoutNestingBackup() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ring-swap-rollback-\(UUID().uuidString)")
        let targetApp = root.appendingPathComponent("ring.app")
        let tempDir = root.appendingPathComponent(".ring-update-test")
        let stagedApp = tempDir.appendingPathComponent("ring-staged")
        let fakeBin = root.appendingPathComponent("bin")
        try fm.createDirectory(at: targetApp, withIntermediateDirectories: true)
        try fm.createDirectory(at: stagedApp, withIntermediateDirectories: true)
        try fm.createDirectory(at: fakeBin, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try Data("original".utf8).write(to: targetApp.appendingPathComponent("marker.txt"))
        try Data("staged".utf8).write(to: stagedApp.appendingPathComponent("marker.txt"))

        let countFile = root.appendingPathComponent("mv-count")
        let fakeMV = fakeBin.appendingPathComponent("mv")
        let fakeMVScript = """
            #!/bin/sh
            n=0
            if [ -f "\(countFile.path)" ]; then
              n=$(cat "\(countFile.path)")
            fi
            n=$((n + 1))
            printf '%s' "$n" > "\(countFile.path)"
            if [ "$n" -eq 2 ]; then
              mkdir -p "$2"
              printf 'partial' > "$2/partial.txt"
              exit 1
            fi
            exec /bin/mv "$@"
            """
        try Data(fakeMVScript.utf8).write(to: fakeMV)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeMV.path)

        let deadChild = Process()
        deadChild.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try deadChild.run()
        deadChild.waitUntilExit()
        let deadPID = deadChild.processIdentifier

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = Updater.swapAndRelaunchArguments(
            oldPID: deadPID,
            targetApp: targetApp,
            stagedApp: stagedApp,
            tempDir: tempDir,
            waitIterations: 1,
            openPath: "/usr/bin/true"
        )
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "\(fakeBin.path):\(env["PATH"] ?? "/usr/bin:/bin")"
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()

        #expect(process.terminationStatus == 1)
        #expect(try Data(contentsOf: targetApp.appendingPathComponent("marker.txt")) == Data("original".utf8))
        #expect(!fm.fileExists(atPath: targetApp.appendingPathComponent("partial.txt").path))
        #expect(!fm.fileExists(atPath: targetApp.appendingPathComponent("ring-backup").path))
        #expect(!fm.fileExists(atPath: tempDir.path))
    }
}
