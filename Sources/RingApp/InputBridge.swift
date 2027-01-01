import CoreGraphics
import RingInput
import RingLang
import Foundation

// Key and mouse bindings through RingInput's event tap. The config names keys (`bindsym $mod+Return`); the
// keymap turns names into key codes for the keyboard layout in use, again whenever the layout changes.

final class InputBridge: Input {
    var onAction: ((InputAction) -> Void)?
    var areaAt: ((CGPoint) -> PointerArea?)?
    var claimsDrag: ((DragKind, CGPoint) -> Bool)?
    /// Called when a change of keyboard layout moved bindings to other keys, with what could not be bound.
    var onRebind: (([String]) -> Void)?
    var isThreeFingerDragEnabled = { TrackpadSettings.threeFingerDragEnabled() }

    private let tap = InputTap()
    private let keymap = Keymap()
    private var config = Config()
    private var sets: [String: BindingSet] = [:]
    private var table: [String: [BindingID: Binding]] = [:]
    private(set) var mode = BindingMode.defaultName

    /// The key a `bindsym` name stands for on the keyboard layout in use.
    func keyCode(named name: String) -> CGKeyCode? {
        try? keymap.resolve(keysym: name).keyCode
    }

    init() {
        tap.onEvent = { [weak self] event in self?.handle(event) }
        tap.pointerRegion = { [weak self] point in
            switch self?.areaAt?(point) {
            case .border: return .border
            case .content: return .content
            case .root: return .root
            case nil: return nil
            }
        }
        tap.shouldBeginDrag = { [weak self] button, point in
            self?.claimsDrag?(button == .left ? .move : .resize, point) ?? false
        }
        keymap.onLayoutChange = { [weak self] _ in
            guard let self else { return }
            self.onRebind?(self.resolve())
        }
    }

    /// Starts the event tap. False without Accessibility permission.
    func start() -> Bool { tap.start() }

    func stop() { tap.stop() }

    var isRunning: Bool { tap.isRunning }
    var isEnabled: Bool { tap.isEnabled }
    var isGestureTapRunning: Bool { tap.isGestureTapRunning }

    var onGestureTapFailed: (() -> Void)? {
        get { tap.onGestureTapFailed }
        set { tap.onGestureTapFailed = newValue }
    }

    func checkGestureTap() { tap.checkGestureTap() }

    func resetTrackpadSwipe() { tap.resetTrackpadSwipe() }

    var shouldReenable: (() -> Bool)? {
        get { tap.shouldReenable }
        set { tap.shouldReenable = newValue }
    }

    var reportsPointerMoves: Bool {
        get { tap.reportsMouseMoves }
        set { tap.reportsMouseMoves = newValue }
    }

    var isSuspended: Bool {
        get { tap.isSuspended }
        set { tap.isSuspended = newValue }
    }

    var allowedPointerRects: [CGRect] {
        get { tap.allowedPointerRects }
        set { tap.allowedPointerRects = newValue }
    }

    var isSecureInput: Bool { tap.isSecureInputEnabled }

    var userActedRecently: Bool {
        tap.userInputHappened(within: 0.5) || tap.commandTabHappened(within: 1)
    }

    func mousePressed(since time: TimeInterval) -> Bool {
        tap.activity.lastMouseDown.map { $0 > time } ?? false
    }

    /// A binding's key as the menu shows it: `⌥⇧H`.
    func displayString(for binding: Binding) -> String? {
        switch binding.trigger {
        case .keysym(let name):
            guard let key = try? keymap.resolve(keysym: name) else { return nil }
            return keymap.displayString(keyCode: key.keyCode, modifiers: modifiers(binding.modifiers))
        case .keycode(let code):
            return keymap.displayString(keyCode: CGKeyCode(code), modifiers: modifiers(binding.modifiers))
        case .button:
            return nil
        }
    }

    // MARK: Bindings

    func load(_ config: Config) -> [String] {
        self.config = config
        tap.dragModifier = modifiers(config.floatingModifier)
        tap.trackpadSwipeFingers = config.trackpadSwipe.fingers
        tap.trackpadSwipeNatural = config.trackpadSwipeNatural
        return resolve()
    }

    func setMode(_ name: String) -> Bool {
        guard let set = sets[name] else { return false }
        mode = name
        tap.setBindings(set)
        return true
    }

    private func modifiers(_ set: ModifierSet) -> Modifiers {
        var result: Modifiers = []
        if set.contains(.shift) { result.insert(.shift) }
        if set.contains(.control) { result.insert(.control) }
        if set.contains(.option) { result.insert(.option) }
        if set.contains(.command) { result.insert(.command) }
        return result
    }

    /// Turns every mode's bindings into key codes and buttons and installs the current mode's.
    private func resolve() -> [String] {
        var problems: [String] = []
        var next = 0
        sets = [:]
        table = [:]
        for bindingMode in config.modes {
            var keys: [KeyBinding] = []
            var mouse: [MouseBinding] = []
            var bindings: [BindingID: Binding] = [:]
            for binding in bindingMode.bindings {
                next += 1
                let id = BindingID(next)
                let held = modifiers(binding.modifiers)
                let place = "\((binding.location.file as NSString).lastPathComponent):\(binding.location.line)"
                switch binding.trigger {
                case .button(let number):
                    var flags: MouseBinding.Flags = []
                    if binding.options.contains(.release) { flags.insert(.onRelease) }
                    if binding.options.contains(.wholeWindow) { flags.insert(.wholeWindow) }
                    if binding.options.contains(.border) { flags.insert(.border) }
                    if binding.options.contains(.excludeTitlebar) { flags.insert(.excludeTitlebar) }
                    mouse.append(MouseBinding(button: number, modifiers: held, flags: flags, id: id))
                case .keysym, .keycode:
                    let resolved: ResolvedKey
                    do {
                        if case .keysym(let name) = binding.trigger {
                            resolved = try keymap.resolve(keysym: name)
                        } else if case .keycode(let code) = binding.trigger, let keyCode = CGKeyCode(exactly: code) {
                            resolved = try keymap.resolve(bindcode: keyCode)
                        } else {
                            problems.append("\(place): \(binding.keyDescription) is not a key code")
                            continue
                        }
                    } catch {
                        problems.append("\(place): \(binding.keyDescription): \(error)")
                        continue
                    }
                    if let note = resolved.note { Log.info("\(place): \(binding.keyDescription): \(note)") }
                    var flags: KeyBinding.Flags = []
                    if binding.options.contains(.release) { flags.insert(.onRelease) }
                    if binding.options.contains(.noRepeat) { flags.insert(.noRepeat) }
                    keys.append(KeyBinding(keyCode: resolved.keyCode, modifiers: held, flags: flags, id: id))
                }
                bindings[id] = binding
            }
            sets[bindingMode.name] = BindingSet(keys: keys, mouse: mouse)
            table[bindingMode.name] = bindings
        }
        if sets[mode] == nil { mode = BindingMode.defaultName }
        tap.setBindings(sets[mode] ?? BindingSet(keys: [], mouse: []))
        return problems
    }

    // MARK: Events

    func handle(_ event: InputEvent) {
        switch event {
        case .keyBinding(let key):
            // The binding is looked up in the mode it was installed with: ids are unique across modes, so a key
            // that fired just before a mode switch still finds its command.
            if let binding = table.values.lazy.compactMap({ $0[key.id] }).first { onAction?(.binding(binding)) }
        case .mouseBinding(let mouse, _, _):
            if let binding = table.values.lazy.compactMap({ $0[mouse.id] }).first { onAction?(.binding(binding)) }
        case .dragBegan(let button, let location):
            onAction?(.dragBegan(button == .left ? .move : .resize, at: location))
        case .dragMoved(let button, let location):
            onAction?(.dragMoved(button == .left ? .move : .resize, to: location))
        case .dragEnded(let button, let location):
            onAction?(.dragEnded(button == .left ? .move : .resize, at: location))
        case .leftMouseUp(let location):
            onAction?(.leftMouseUp(at: location))
        case .mouseMoved(let location):
            onAction?(.pointerMoved(to: location))
        case .mouseDown(let press):
            if press.button == MouseButton.left { onAction?(.leftMouseDown(at: press.location)) }
        case .scroll:
            break
        case .trackpadSwipe(let direction):
            if config.trackpadSwipe == .threeFinger, isThreeFingerDragEnabled() { return }
            onAction?(.trackpadSwipe(direction))
        }
    }
}
