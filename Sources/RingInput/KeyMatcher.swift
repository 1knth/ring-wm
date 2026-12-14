import CoreGraphics

/// Decides, for each key event, whether ring takes it and which binding it fires. Pure state machine:
/// no clock, no system calls, so the tap can ask it synchronously and tests can drive it directly.
///
/// The rules are i3's, with X11's key grab as the model for who owns a key:
///
/// - A key belongs to ring from its key down when some binding has exactly that key and those
///   modifiers. Its down, its auto-repeats and its up are then swallowed, whatever happens to the
///   modifiers or the binding set meanwhile. A key that went down unbound stays the app's until it
///   comes up, even if a modifier pressed later would make it match.
/// - A press binding fires on the key down and again on every auto-repeat, unless it is `noRepeat`.
///   Repeats match the modifiers held at that moment, so adding Shift while holding moves on to the
///   Shift binding, as it does in i3.
/// - A `--release` binding fires on the key up when it was armed by its own key down and the modifiers
///   have at most been let go since (i3's `B_UPON_KEYRELEASE_IGNORE_MODS`), or when the modifiers at the
///   key up are exactly its own. Pressing another bound key disarms it; it then needs the exact
///   modifiers again, as in i3.
/// - A key held across a change of binding set (mode switch, reload) is inert until pressed again:
///   it repeats nothing and releases nothing, it is only swallowed to the end.
public struct KeyMatcher: Sendable {
    public struct Decision: Equatable, Sendable {
        /// The event must not reach the focused app.
        public var swallow: Bool
        /// The binding to run, if the event fired one.
        public var fired: KeyBinding?

        public init(swallow: Bool, fired: KeyBinding? = nil) {
            self.swallow = swallow
            self.fired = fired
        }

        public static let pass = Decision(swallow: false)
        public static let swallowed = Decision(swallow: true)
    }

    public private(set) var bindings: [KeyBinding] = []
    /// While true nothing new is matched: every key passes through. Keys already taken are still
    /// swallowed until they come up, so the app never sees half a key press.
    public var isSuspended = false {
        didSet { if isSuspended { armed.removeAll() } }
    }

    /// Positions in `bindings`, in config order, by key code.
    private var indicesByKey: [CGKeyCode: [Int]] = [:]
    /// Counts binding sets, so a key held across a swap can tell.
    private var generation = 0
    /// Keys whose down was swallowed, with the generation they went down in.
    private var held: [CGKeyCode: Int] = [:]
    /// Release bindings whose key went down with their modifiers, and no bound key was pressed since.
    private var armed: Set<Int> = []

    public init(bindings: [KeyBinding] = []) {
        replaceBindings(bindings)
    }

    /// The keys ring currently owns: their down was swallowed and their up has not arrived.
    public var swallowedKeys: Set<CGKeyCode> {
        Set(held.keys)
    }

    /// Installs a new set (mode switch, reload) in one step. Keys held right now stay swallowed until
    /// released, but neither repeat into the new set nor fire a release binding from either set.
    public mutating func replaceBindings(_ bindings: [KeyBinding]) {
        self.bindings = bindings
        indicesByKey = [:]
        for (index, binding) in bindings.enumerated() {
            indicesByKey[binding.keyCode, default: []].append(index)
        }
        generation += 1
        armed.removeAll()
    }

    /// Forgets one held key, for when its up was lost (the tap was disabled while it came up).
    public mutating func forgetKey(_ keyCode: CGKeyCode) {
        held[keyCode] = nil
    }

    /// Forgets every held key. For when events were lost and the ups may never come.
    public mutating func reset() {
        held.removeAll()
        armed.removeAll()
    }

    public mutating func keyDown(_ keyCode: CGKeyCode, modifiers: Modifiers, isRepeat: Bool) -> Decision {
        isRepeat ? repeated(keyCode, modifiers: modifiers) : pressed(keyCode, modifiers: modifiers)
    }

    public mutating func keyUp(_ keyCode: CGKeyCode, modifiers: Modifiers) -> Decision {
        guard let downGeneration = held.removeValue(forKey: keyCode) else { return .pass }
        guard !isSuspended, downGeneration == generation else { return .swallowed }
        let releases = (indicesByKey[keyCode] ?? []).filter { bindings[$0].onRelease }
        // The binding this key went down for comes first; only then one whose modifiers happen to match now.
        let fired = releases.first { armed.contains($0) && modifiers.isSubset(of: bindings[$0].modifiers) }
            ?? releases.first { bindings[$0].modifiers == modifiers }
        guard let fired else { return .swallowed }
        armed.remove(fired)
        return Decision(swallow: true, fired: bindings[fired])
    }

    private mutating func pressed(_ keyCode: CGKeyCode, modifiers: Modifiers) -> Decision {
        let matches = isSuspended ? [] : matching(keyCode, modifiers)
        guard !matches.isEmpty else {
            // An unbound press. If an earlier up was lost, this is also where the stale entry goes.
            held[keyCode] = nil
            return .pass
        }
        // i3 sees this press through its grab: it disarms every release binding, then arms the ones
        // for this key so their modifiers may be let go first.
        armed.removeAll()
        var fired: KeyBinding?
        for index in matches {
            if bindings[index].onRelease {
                armed.insert(index)
            } else if fired == nil {
                fired = bindings[index]
            }
        }
        held[keyCode] = generation
        return Decision(swallow: true, fired: fired)
    }

    private func repeated(_ keyCode: CGKeyCode, modifiers: Modifiers) -> Decision {
        guard let downGeneration = held[keyCode] else { return .pass }
        // After a mode switch the held key is inert: `$mod+r` bound to "mode resize" in one mode and
        // "mode default" in the other must not flip back and forth at the repeat rate.
        guard !isSuspended, downGeneration == generation else { return .swallowed }
        guard let index = matching(keyCode, modifiers).first(where: { !bindings[$0].onRelease }),
              !bindings[index].noRepeat else { return .swallowed }
        return Decision(swallow: true, fired: bindings[index])
    }

    private func matching(_ keyCode: CGKeyCode, _ modifiers: Modifiers) -> [Int] {
        (indicesByKey[keyCode] ?? []).filter { bindings[$0].modifiers == modifiers }
    }
}
