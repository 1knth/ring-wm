import RingIPC
import RingLang
import Foundation

// The `ring` command: start the window manager, or talk to the one that is running.

public enum CommandLineTool {
    static let usage = """
        ring [-c <config>] [-V]      start the window manager
        ring --replace               start it in place of the one that is running, keeping the layout
        ring <command>               send a command to the running ring: ring workspace 3
        ring msg [-t <type>] [-q] [-m] [-r] [-s <socket>] [<message>]
        \(Listing.usage)
        ring doctor [-c <config>]    check the config, permissions and what this macOS provides
        ring update [--check]        check for a newer GitHub release, or download and install it
        ring skill [show|install|uninstall] [--dir <path>]
                                     show, install, or remove the Ring agent skill
        ring -C [-c <config>]        check a config file
        ring --get-socketpath
        ring --version
        """

    /// Runs the command line and returns the exit status. Starting the window manager does not return.
    public static func run(_ arguments: [String]) -> Int32 {
        var arguments = arguments
        var configPath: String?
        var check = false
        var replace = false
        var noAutostart = false

        // Options that go with starting ring or checking a config.
        while let first = arguments.first {
            if first == "-c" || first == "--config", arguments.count >= 2 {
                configPath = arguments[1]
                arguments.removeFirst(2)
            } else if first == "-V" || first == "--verbose" {
                Log.verbose = true
                arguments.removeFirst()
            } else if first == "-C" {
                check = true
                arguments.removeFirst()
            } else if first == "--replace" {
                replace = true
                arguments.removeFirst()
            } else if first == "-a" {
                noAutostart = true
                arguments.removeFirst()
            } else {
                break
            }
        }
        if check { return checkConfig(configPath) }

        guard let verb = arguments.first else {
            Ring.launch(configPath: configPath, replace: replace, noAutostart: noAutostart)
        }
        let rest = Array(arguments.dropFirst())
        switch verb {
        case "-h", "--help", "help":
            print(usage)
            return 0
        case "-v", "--version":
            print("ring version \(Ring.version)")
            return 0
        case "--get-socketpath":
            print(IPCSocketPath.resolve())
            return 0
        case "--watchdog":
            return Watchdog.run(arguments: rest)
        case "doctor":
            return Doctor.run(configPath: configPath ?? optionValue("-c", in: rest))
        case "update":
            return Updater.runCLI(arguments: rest)
        case "skill":
            return AgentSkill.runCLI(arguments: rest)
        case "msg":
            return MsgCommand.run(arguments: rest, version: Ring.version)
        case "list-workspaces", "list-windows", "list-outputs":
            return list(verb, rest)
        default:
            if verb.hasPrefix("-") {
                FileHandle.standardError.write(Data("ring: unknown option \(verb)\n\(usage)\n".utf8))
                return 1
            }
            // Anything else is a command for the running ring, as `i3 <command>` is.
            return MsgCommand.run(arguments: arguments, version: Ring.version)
        }
    }

    private static func optionValue(_ name: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    /// `ring -C`: every error and warning with its place, like `i3 -C`. Status 1 when there are errors.
    private static func checkConfig(_ path: String?) -> Int32 {
        let loaded = ConfigLoader.load(path: path)
        for diagnostic in loaded.errors + loaded.warnings {
            FileHandle.standardError.write(Data("\(diagnostic)\n".utf8))
        }
        // Keys are bound at run time, with the keyboard layout; say now which names mean nothing.
        let input = InputBridge()
        for problem in input.load(loaded.config) {
            FileHandle.standardError.write(Data("warning: \(problem)\n".utf8))
        }
        if loaded.errors.isEmpty {
            print("\(loaded.path): no errors" + (loaded.warnings.isEmpty ? "" : ", \(loaded.warnings.count) warnings"))
            return 0
        }
        print("\(loaded.path): \(loaded.errors.count) errors")
        return 1
    }

    /// The list-* queries: views of the i3 replies, formatted here in the client.
    private static func list(_ verb: String, _ arguments: [String]) -> Int32 {
        func fail(_ message: String) -> Int32 {
            FileHandle.standardError.write(Data("ring: \(message)\n".utf8))
            return 1
        }
        do {
            let client = try IPCClient(path: IPCSocketPath.resolve(), connectTimeout: 2, timeout: 5)
            defer { client.close() }
            func json(_ type: IPCMessageType) throws -> Any {
                try JSONSerialization.jsonObject(with: client.request(type: type))
            }
            let text: String
            switch verb {
            case "list-workspaces":
                let workspaces = try json(.getWorkspaces) as? [[String: Any]] ?? []
                let tree = try json(.getTree) as? [String: Any] ?? [:]
                // The workspaces the config names, read from the file the running ring loaded.
                let version = try json(.getVersion) as? [String: Any] ?? [:]
                let configPath = version["loaded_config_file_name"] as? String ?? ""
                let configured: [String]
                if !configPath.isEmpty, let text = try? String(contentsOfFile: configPath, encoding: .utf8) {
                    configured = ConfigLoader.mentionedWorkspaces(ConfigLoader.parse(text, path: configPath).config)
                } else {
                    configured = []
                }
                text = try Listing.workspaces(arguments: arguments, workspaces: workspaces, tree: tree, configured: configured)
            case "list-windows":
                text = try Listing.windows(arguments: arguments, tree: try json(.getTree) as? [String: Any] ?? [:])
            default:
                text = try Listing.outputs(arguments: arguments, outputs: try json(.getOutputs) as? [[String: Any]] ?? [],
                                           workspaces: try json(.getWorkspaces) as? [[String: Any]] ?? [])
            }
            if !text.isEmpty { print(text) }
            return 0
        } catch let error as ListingError {
            return fail(error.description)
        } catch let error as IPCClientError {
            return fail("\(error)")
        } catch {
            return fail("\(error)")
        }
    }
}
