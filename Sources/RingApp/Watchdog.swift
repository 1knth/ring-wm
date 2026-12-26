import AppKit
import Darwin
import Foundation
import RingPolicy

struct WatchdogMessage: Codable, Equatable {
    var stages: Stages?
    var statePath: String?
    var disarm: Bool?
}

struct WatchdogState: Equatable {
    var stages = Stages()
    var statePath: String?
    var disarmed = false

    mutating func apply(_ line: Data) {
        guard !line.isEmpty, let message = try? JSONDecoder().decode(WatchdogMessage.self, from: line) else { return }
        if let stages = message.stages { self.stages = stages }
        if let statePath = message.statePath { self.statePath = statePath }
        if message.disarm == true { disarmed = true }
    }
}

final class WatchdogClient {
    private var process: Process?
    private var writeHandle: FileHandle?
    private var lastSentStages: Stages?

    init(statePath: String, stages: Stages) {
        signal(SIGPIPE, SIG_IGN)
        let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        let pipe = Pipe()
        let child = Process()
        child.executableURL = executable
        child.arguments = ["--watchdog", String(ProcessInfo.processInfo.processIdentifier)]
        child.standardInput = pipe
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.standardError
        do {
            try child.run()
            try? pipe.fileHandleForReading.close()
            process = child
            writeHandle = pipe.fileHandleForWriting
            send(WatchdogMessage(stages: stages, statePath: statePath))
            lastSentStages = stages
        } catch {
            try? pipe.fileHandleForReading.close()
            try? pipe.fileHandleForWriting.close()
            Log.warn("could not start watchdog: \(error.localizedDescription)")
        }
    }

    func update(stages: Stages) {
        guard writeHandle != nil, stages != lastSentStages else { return }
        lastSentStages = stages
        send(WatchdogMessage(stages: stages))
    }

    func disarm() {
        guard writeHandle != nil else { return }
        send(WatchdogMessage(disarm: true))
        try? writeHandle?.close()
        writeHandle = nil
        process = nil
    }

    private func send(_ message: WatchdogMessage) {
        guard let writeHandle, var data = try? JSONEncoder().encode(message) else { return }
        data.append(0x0A)
        try? writeHandle.write(contentsOf: data)
    }
}

enum Watchdog {
    static func run(arguments: [String]) -> Int32 {
        signal(SIGINT, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        let parentPID = arguments.first.flatMap(Int32.init) ?? 0
        var state = WatchdogState()
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)

        while true {
            let count = Darwin.read(STDIN_FILENO, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            if count == 0 { break }
            pending.append(contentsOf: buffer.prefix(count))
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = Data(pending[..<newline])
                pending.removeSubrange(...newline)
                state.apply(line)
                if state.disarmed { return 0 }
            }
        }
        if !pending.isEmpty { state.apply(pending) }
        guard !state.disarmed else { return 0 }

        if parentPID > 0 {
            for _ in 0..<20 where kill(parentPID, 0) == 0 {
                usleep(10_000)
            }
        }
        guard !state.stages.created.isEmpty || !state.stages.backstage.isEmpty else { return 0 }

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let scheduler = MainScheduler()
        let server = SkyLightServer(scheduler: scheduler)
        DispatchQueue.main.async {
            Log.info("watchdog: parent ended without cleaning up; restoring Spaces")
            recover(stages: state.stages, server: server, scheduler: scheduler,
                    processStart: Session.processStart, statePath: state.statePath) {
                Darwin.exit(0)
            }
        }
        app.run()
        return 0
    }

    static func recover(
        stages initialStages: Stages,
        server: WindowServer,
        scheduler: Scheduler,
        processStart: @escaping (Int32) -> TimeInterval?,
        statePath: String? = nil,
        limit: TimeInterval = 2.0,
        done: @escaping () -> Void
    ) {
        guard server.capabilities.moveToSpace else { return done() }
        var stages = initialStages
        let hadCreated = !stages.created.isEmpty
        let dockStartedAt = stages.dockStartedAt
        var claimed: [String: TimeInterval] = [:]
        var removing: Set<UInt64> = []
        let deadline = scheduler.now + limit

        func step() {
            let timeIsUp = scheduler.now >= deadline
            var waiting: [String] = []
            var displaySpaces: [DisplaySpaces] = []
            if let listed = server.displaySpaces(), !listed.isEmpty {
                displaySpaces = listed
                stages.update(listed, exists: server.spaceExists)
            } else {
                waiting.append("the displays' Spaces")
            }

            let seen = server.windows(known: [])
            if seen == nil { waiting.append("the windows") }

            var moves: [UInt64: [UInt32]] = [:]
            var occupied: Set<UInt64> = []
            if let seen {
                for id in seen.keys.sorted() {
                    guard let facts = seen[id] else { continue }
                    let space = facts.spaceID
                    guard stages.owns(space) else { continue }
                    let key = stages.display[space]
                        ?? displaySpaces.first(where: { $0.spaces.contains { $0.id == space } })?.display
                    guard let key, let home = stages.home[key], space != home else { continue }
                    occupied.insert(space)
                    moves[home, default: []].append(id)
                }
            }
            for space in moves.keys.sorted() { _ = server.move(moves[space] ?? [], toSpace: space) }
            if !moves.isEmpty { waiting.append("\(moves.values.joined().count) windows on their way") }

            for display in displaySpaces where stages.owns(display.shown) {
                guard let home = stages.home[display.display] else { continue }
                waiting.append("display \(display.display)")
                if claimed[display.display].map({ scheduler.now - $0 >= WindowManager.claimGrace }) ?? true {
                    server.setCurrentSpace(home, forDisplay: display.display)
                    claimed[display.display] = scheduler.now
                }
            }

            let current = Set(displaySpaces.map(\.shown))
            for space in stages.removable {
                guard timeIsUp || (!occupied.contains(space) && !current.contains(space)) else { continue }
                if server.destroySpace(space) {
                    stages.forget(space: space)
                    removing.insert(space)
                }
            }
            removing = removing.filter(server.spaceExists)
            let left = stages.removable.count + removing.count
            if left > 0 { waiting.append("\(left) Spaces to remove") }

            if !waiting.isEmpty, !timeIsUp {
                scheduler.after(WindowManager.releaseInterval) { step() }
                return
            }
            if !waiting.isEmpty {
                Log.warn("watchdog: finished before the desktop was all put back: \(waiting.joined(separator: ", "))")
            }
            if hadCreated, server.dockPID().flatMap(processStart) != dockStartedAt {
                Log.info("watchdog: restarting the Dock, which started while ring's Spaces were there")
                server.restartDock()
            }
            if let statePath {
                try? FileManager.default.removeItem(atPath: statePath)
            }
            done()
        }

        step()
    }
}
