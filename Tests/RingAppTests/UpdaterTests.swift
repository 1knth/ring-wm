import Foundation
import Testing
@testable import RingApp

@Suite struct UpdaterTests {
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

    @Test func trustedURLAllowlistRejectsHTTPAndArbitrarySubdomains() throws {
        #expect(Updater.isTrustedGitHubURL(try #require(URL(string: "https://github.com/1knth/ring-wm/releases/download/v0.3/Ring-0.3.dmg"))))
        #expect(Updater.isTrustedGitHubURL(try #require(URL(string: "https://release-assets.githubusercontent.com/github-production-release-asset/1"))))
        #expect(Updater.isTrustedGitHubURL(try #require(URL(string: "https://objects.githubusercontent.com/1"))))
        #expect(!Updater.isTrustedGitHubURL(try #require(URL(string: "http://github.com/1knth/ring-wm"))))
        #expect(!Updater.isTrustedGitHubURL(try #require(URL(string: "https://raw.githubusercontent.com/1knth/ring-wm/main/Ring.dmg"))))
        #expect(!Updater.isTrustedGitHubURL(try #require(URL(string: "https://evilgithub.com/Ring.dmg"))))
    }

    @Test func sha256HexMatchesKnownDigest() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("ring-sha-\(UUID().uuidString)")
        try Data("ring-update-test".utf8).write(to: temp)
        defer { try? FileManager.default.removeItem(at: temp) }
        #expect(try Updater.sha256Hex(ofFile: temp) == "aabbb38ecc3656aebf4d6b355258c1eb6a6258d60f5beb37059050aeaa35e692")
    }

    @Test func installTargetValidatesBundleLocationAndWritability() {
        let app = URL(fileURLWithPath: "/Applications/ring.app")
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

    @Test func validateBundleRejectsWrongBundleIDAndMissingExecutable() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("ring-bundle-\(UUID().uuidString).app")
        let contents = temp.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        let wrongPlist: NSDictionary = ["CFBundleIdentifier": "com.other.app"]
        wrongPlist.write(to: contents.appendingPathComponent("Info.plist"), atomically: true)
        #expect(throws: UpdateError.self) {
            try Updater.validateBundle(at: temp)
        }

        let rightPlist: NSDictionary = ["CFBundleIdentifier": Updater.bundleIdentifier]
        rightPlist.write(to: contents.appendingPathComponent("Info.plist"), atomically: true)
        do {
            try Updater.validateBundle(at: temp)
            Issue.record("expected missing executable to throw")
        } catch let error as UpdateError {
            #expect(error.localizedDescription == "The update could not be verified. Your current version is unchanged.")
        }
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

    @Test func swapAndRelaunchPassesPathsAsPositionalArguments() {
        let target = URL(fileURLWithPath: "/Applications/ring.app")
        let staged = URL(fileURLWithPath: "/tmp/ring-update/ring.app")
        let temp = URL(fileURLWithPath: "/tmp/ring-update")
        let args = Updater.swapAndRelaunchArguments(oldPID: 1234, targetApp: target, stagedApp: staged, tempDir: temp)
        #expect(args.count == 8)
        #expect(args[0] == "-c")
        #expect(!args[1].contains(target.path))
        #expect(args[1].contains("\"$lsreg\" -u \"$staged\""))
        #expect(args[1].contains("\"$lsreg\" -u \"$backup\""))
        #expect(args[1].contains("cleanup()"))
        #expect(args[1].components(separatedBy: #"/usr/bin/open -n "$target""#).count == 4)
        #expect(args[3] == "1234")
        #expect(args[4] == target.path)
        #expect(args[5] == staged.path)
        #expect(args[6] == "/tmp/ring-update/ring-backup.app")
        #expect(args[7] == temp.path)
    }
}
