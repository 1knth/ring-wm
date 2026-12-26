import Foundation
import Testing
@testable import RingApp

@Suite struct RestartTests {
    @Test func appBundleRelaunchUsesOpenAndPositionalArguments() {
        let app = URL(fileURLWithPath: "/Applications/ring.app")
        let config = "/tmp/my ring config.conf"
        let args = Ring.relaunchArguments(
            oldPID: 4321,
            bundleURL: app,
            executablePath: "/Applications/ring.app/Contents/MacOS/ring",
            configPath: config,
            verbose: true
        )

        #expect(args[0] == "-c")
        #expect(args[1].contains(#"/usr/bin/open -n -g "$target" --args "$@""#))
        #expect(!args[1].contains(app.path))
        #expect(!args[1].contains(config))
        #expect(args[2] == "ring-restart")
        #expect(args[3] == "4321")
        #expect(args[4] == app.resolvingSymlinksInPath().path)
        #expect(Array(args.dropFirst(5)) == ["-c", config, "-V", "-a"])

        let minimal = Ring.relaunchArguments(
            oldPID: 99,
            bundleURL: app,
            executablePath: "/Applications/ring.app/Contents/MacOS/ring",
            configPath: nil,
            verbose: false
        )
        #expect(Array(minimal.dropFirst(5)) == ["-a"])

        let relative = Ring.relaunchArguments(
            oldPID: 99,
            bundleURL: app,
            executablePath: "/Applications/ring.app/Contents/MacOS/ring",
            configPath: "custom/ring.conf",
            verbose: false
        )
        #expect(Array(relative.dropFirst(5)) == ["-c", ConfigLoader.absolute("custom/ring.conf"), "-a"])
    }

    @Test func bareExecutableRelaunchUsesExecWithRestartMarkerAndPositionalArguments() {
        let exe = "/tmp/build dir/ring"
        let config = "/tmp/ring.conf"
        let args = Ring.relaunchArguments(
            oldPID: 5678,
            bundleURL: URL(fileURLWithPath: "/tmp/build dir"),
            executablePath: exe,
            configPath: config,
            verbose: false
        )

        #expect(args[0] == "-c")
        #expect(args[1].contains(#"\#(Ring.restartMarker)=1 exec "$target" "$@""#))
        #expect(!args[1].contains(exe))
        #expect(!args[1].contains(config))
        #expect(args[2] == "ring-restart")
        #expect(args[3] == "5678")
        #expect(args[4] == exe)
        #expect(Array(args.dropFirst(5)) == ["-c", config, "-a"])
    }

    @Test func bareExecutableRelaunchRunsInNewPIDAfterOldPIDExits() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("ring-restart-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let probe = tempDir.appendingPathComponent("probe.sh")
        let probeSource = """
            #!/bin/sh
            printf '%s\\n' "$$" "$RING_RESTARTED" "$@"
            """
        try Data(probeSource.utf8).write(to: probe)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: probe.path)

        let blocker = Process()
        blocker.executableURL = URL(fileURLWithPath: "/bin/sh")
        blocker.arguments = ["-c", "sleep 0.05"]
        try blocker.run()
        let oldPID = blocker.processIdentifier
        defer {
            if blocker.isRunning { blocker.terminate() }
            blocker.waitUntilExit()
        }

        let configPath = "/tmp/custom config.conf"
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = Ring.relaunchArguments(
            oldPID: oldPID,
            bundleURL: nil,
            executablePath: probe.path,
            configPath: configPath,
            verbose: true
        )
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: Ring.restartMarker)
        relaunch.environment = env
        let stdout = Pipe()
        relaunch.standardOutput = stdout
        relaunch.standardError = FileHandle.nullDevice
        try relaunch.run()

        blocker.waitUntilExit()
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        relaunch.waitUntilExit()

        #expect(relaunch.terminationStatus == 0)
        let lines = try #require(String(data: data, encoding: .utf8))
            .split(separator: "\n", omittingEmptySubsequences: false)
            .dropLast()
            .map(String.init)
        let launchedPID = try #require(lines.first.flatMap(pid_t.init))
        #expect(launchedPID != getpid())
        #expect(launchedPID != oldPID)
        #expect(lines.count == 6)
        #expect(lines[1] == "1")
        #expect(Array(lines.dropFirst(2)) == ["-c", configPath, "-V", "-a"])
    }
}
