import Darwin

// Other tiling window managers. Two of them move the same windows back and forth, and to the user that looks
// like ring cannot tile: frames snap back and focus jumps. Snapping tools (Rectangle, Magnet) only move a
// window when asked and are left out.

enum OtherTilers {
    /// By lowercased process name, the name to show. Process names cover apps and plain daemons (yabai) alike.
    private static let known = ["aerospace": "AeroSpace", "amethyst": "Amethyst", "dinky": "Dinky", "yabai": "yabai", "kiwidesk": "KiwiDesk"]

    /// The other tiling window managers running now.
    static func running() -> [String] {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var name = [CChar](repeating: 0, count: 64)
        var found: Set<String> = []
        for pid in pids.prefix(Int(max(count, 0))) where pid > 0 && pid != getpid() && proc_name(pid, &name, UInt32(name.count)) > 0 {
            if let tiler = known[String(cString: name).lowercased()] { found.insert(tiler) }
        }
        return found.sorted()
    }

    /// The warning for the menu, the log and `ring doctor`. Nil when ring is the only one.
    static func warning() -> String? {
        let names = running()
        guard !names.isEmpty else { return nil }
        let verb = names.count == 1 ? "is" : "are"
        let object = names.count == 1 ? "it" : "them"
        return "\(names.joined(separator: " and ")) \(verb) also arranging windows; quit \(object) or the two will undo each other's layouts"
    }
}
