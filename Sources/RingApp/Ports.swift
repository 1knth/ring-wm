import CoreGraphics
import RingLang
import RingPolicy
import Foundation

// What the window manager needs from macOS, as protocols. The real implementations wrap RingPrivate (SkyLight),
// RingAX (Accessibility), RingInput (the event tap) and RingOverlay (borders and title bars); the tests put a
// simulated desktop behind the same protocols, so window lifecycles, workspace switches and focus are tested
// without a screen. Everything here is called on the main thread and calls back on the main thread.

// MARK: WindowServer

struct ServerCapabilities: Equatable {
    /// Windows of other apps can be moved to another Space.
    var moveToSpace = true
    var createSpace = true
    var destroySpace = true
    /// A window can be made key with or without raising it.
    var focus = true
    /// A Space can be slid off screen and drawn beside the current one, and a display told which Space is
    /// current: what a workspace needs to live on a Space of its own.
    var stages = true
    var spaceShape = true
}

struct SpaceClip: Equatable {
    var window: UInt32
    var frame: CGRect
    var topLeft: CGFloat
    var topRight: CGFloat
    var bottomRight: CGFloat
    var bottomLeft: CGFloat
    var borderTop: CGFloat
    var borderRight: CGFloat
    var borderBottom: CGFloat
    var borderLeft: CGFloat
}

struct SpaceWindowRect: Equatable {
    var window: UInt32
    var frame: CGRect
}

struct SpaceShapeSpec: Equatable {
    var clips: [SpaceClip]
    var windows: [SpaceWindowRect]
}

/// What WindowServer reports. Every case is a hint to look at the present state, never the state itself.
enum ServerEvent: Equatable {
    /// A window appeared, went away, was shown, hidden, minimized or changed Space.
    case windowsChanged
    /// A window came up on a Space: opened, shown again, or moved there.
    case windowAppeared(UInt32, pid: Int32)
    case frameChanged(UInt32)
    case windowReordered(UInt32)
    /// A display shows another Space, or a Space was added or removed.
    case spacesChanged
    case frontAppChanged
    /// Mission Control may have opened or closed.
    case missionControlChanged
}

/// What an agent does to a window of an app it started. Points are from the top left of the window's frame.
enum AgentInput: Equatable {
    case click(CGPoint, right: Bool, count: Int)
    /// The pointer the app is shown goes to a point with no button down: what hovering is.
    case move(CGPoint)
    /// The left button goes down at the first point and up at the second.
    case drag(CGPoint, to: CGPoint)
    /// Positive lines scroll up.
    case scroll(CGPoint, lines: Int)
    case text(String)
    case key(CGKeyCode, CGEventFlags)
    /// The app is told it is the active one, or that it no longer is. Nothing else about the desktop changes.
    case active(Bool)
}

protocol WindowServer: AnyObject {
    var capabilities: ServerCapabilities { get }
    var onEvent: ((ServerEvent) -> Void)? { get set }

    /// Each display's Spaces and the one it shows, in Mission Control's order. Nil when WindowServer did not
    /// answer, which says nothing about the Spaces: what was known before still holds.
    func displaySpaces() -> [DisplaySpaces]?
    /// Whether WindowServer still has a Space, whether or not a display lists it at the moment.
    func spaceExists(_ space: UInt64) -> Bool
    /// Every top-level window of every app that is on a Space, shown or not, and whichever of `known` still
    /// exist. WindowServer does not list a window that is on no Space (the unselected tab of a native tab
    /// group), so one that was seen before has to be asked about by number. Nil when WindowServer did not
    /// answer, which says nothing about the windows: a window that is missing from an answer is gone, one
    /// that is missing because there was no answer is not.
    func windows(known: Set<UInt32>) -> [UInt32: ServerFacts]?
    func facts(_ window: UInt32) -> ServerFacts?
    /// Every window an app shows on a Space, of any kind and level: its menus, popups and tooltips too.
    func windows(of pid: Int32) -> [UInt32: ServerFacts]
    /// The windows whose moves, resizes and reordering are to be reported. Replaces the previous set.
    func watch(_ windows: Set<UInt32>)
    /// The corner radius of a window's outline, for drawing a border around it.
    func cornerRadius(_ window: UInt32) -> CGFloat

    /// Asks for windows to be moved to a Space. True when the request was sent; where they are is read back
    /// with `windows()`.
    func move(_ windows: [UInt32], toSpace space: UInt64) -> Bool
    func createSpace(forDisplay key: String) -> UInt64?
    func destroySpace(_ space: UInt64) -> Bool
    /// Slides a Space and everything on it off screen, or back into place. One request whatever is on it.
    func setStage(_ space: UInt64, away: Bool)
    /// Has Spaces drawn besides the current one of their display. A Space that is slid away draws nothing.
    /// Asking for one that is drawn already changes nothing.
    func show(_ spaces: [UInt64])
    /// Stops drawing Spaces that `show` had drawn.
    func hide(_ spaces: [UInt64])
    /// Makes a Space the current one of a display without a Space switch on screen: new windows open on it
    /// and its windows are the ones apps and Accessibility take to be on the active Space.
    func setCurrentSpace(_ space: UInt64, forDisplay key: String)
    /// Has every window an app shows from now on come up on a Space, whichever one its display shows. A Space
    /// of 0 ends that.
    func assign(_ pid: Int32, toSpace space: UInt64)
    /// Tells WindowServer which app is in front on a Space. It brings that app forward whenever the Space
    /// becomes current, so it has to be the app of the window that has focus there.
    func setFrontApp(_ pid: Int32, ofSpace space: UInt64)
    func setSpaceShape(_ space: UInt64, shape: SpaceShapeSpec?)

    func frontPID() -> Int32
    /// Makes a window key. `raise` also brings it to the front; without it the stacking order is kept.
    /// `previous` is the window that is key now, for a handoff inside one app.
    func focus(_ window: UInt32, pid: Int32, raise: Bool, previous: UInt32?)
    /// Gives the keyboard to the desktop of the screen with this frame, so that no window is key: what
    /// clicking the desktop does. Used when the focused workspace has no window.
    func focusDesktop(ofScreen frame: CGRect)
    /// The process the desktop belongs to (the Finder), 0 if it is not running. With it in front and none of
    /// its windows key, the keyboard is the desktop's.
    func desktopPID() -> Int32

    /// Sends input to one window's app and to nothing else: the pointer, the front app and the key window
    /// stay as they are, wherever the window is. False when this macOS lacks what that takes.
    @discardableResult func post(_ input: AgentInput, to window: UInt32, pid: Int32) -> Bool
    /// Writes a PNG of a window, shown or not: one pixel per point, or with `native` the pixels the window has
    /// on its display. Completes with what went wrong, nil when the file is written.
    func capture(_ window: UInt32, to path: String, native: Bool, completion: @escaping (String?) -> Void)
    /// Starts recording a window to a QuickTime movie, shown or not: no pointer, 30 frames a second at most,
    /// in the pixels of its display. One recording a window. Completes with what went wrong, nil when it runs.
    func record(_ window: UInt32, to path: String, completion: @escaping (String?) -> Void)
    /// Ends a window's recording. Completes with what went wrong, nil when the file is closed and plays.
    func stopRecording(_ window: UInt32, completion: @escaping (String?) -> Void)

    /// The topmost window at a point that does not belong to ring.
    func window(at point: CGPoint) -> UInt32?
    var cursor: CGPoint { get }
    func warpCursor(to point: CGPoint)
    var isLeftMouseDown: Bool { get }
    /// Whether Mission Control is on screen at this moment. One reading can be wrong while it opens or closes.
    var isMissionControlShowing: Bool { get }
}

// MARK: Accessibility

/// What an app says about one of its windows.
struct WindowDescription: Equatable {
    var facts: AccessibilityFacts
    var frame: CGRect
}

enum AppEvent: Equatable {
    case focusChanged(pid: Int32, window: UInt32? = nil, appLevel: Bool = false)
    case windowsChanged(pid: Int32)
    case frameChanged(UInt32)
    case titleChanged(UInt32, title: String)
}

protocol Accessibility: AnyObject {
    var isTrusted: Bool { get }
    var onEvent: ((AppEvent) -> Void)? { get set }

    /// Starts listening to an app. Safe to call again for a known pid.
    func track(pid: Int32)
    func untrack(pid: Int32)

    /// Nil when the app does not answer or has no such window.
    func describe(_ window: UInt32, pid: Int32, completion: @escaping (WindowDescription?) -> Void)
    func describe(_ windows: [UInt32], pid: Int32, checkFullscreenButton: Bool,
                  completion: @escaping ([UInt32: WindowDescription]) -> Void)
    /// Whether the window shows a native tab bar with more than one tab, which makes it one tab of a tab
    /// group. False when the app does not answer.
    func isTabbed(_ window: UInt32, pid: Int32, completion: @escaping (Bool) -> Void)
    /// The app's key window, nil when it has none or does not answer.
    func focusedWindow(pid: Int32, completion: @escaping (UInt32?) -> Void)
    /// Writes a frame; the newest request for a window wins. Completes with the frame the window ended up
    /// with, or nil when the write failed. A request that a newer one replaced before it was written never
    /// completes.
    func setFrame(_ window: UInt32, pid: Int32, to frame: CGRect, completion: @escaping (CGRect?) -> Void)
    func setFrame(_ window: UInt32, pid: Int32, to frame: CGRect, current: CGRect?,
                  completion: @escaping (CGRect?) -> Void)
    func raise(_ window: UInt32, pid: Int32)
    /// Presses the window's close button. False when it has none.
    func close(_ window: UInt32, pid: Int32, completion: @escaping (Bool) -> Void)
    func setMinimized(_ window: UInt32, pid: Int32, _ minimized: Bool)
    func setNativeFullscreen(_ window: UInt32, pid: Int32, _ fullscreen: Bool)
    /// A window is gone: drop what is cached about it.
    func forget(_ window: UInt32, pid: Int32)
}

extension Accessibility {
    func describe(_ windows: [UInt32], pid: Int32, checkFullscreenButton: Bool,
                  completion: @escaping ([UInt32: WindowDescription]) -> Void) {
        guard !windows.isEmpty else { return completion([:]) }
        var remaining = windows.count
        var collected: [UInt32: WindowDescription] = [:]
        for window in windows {
            describe(window, pid: pid) { description in
                if let description { collected[window] = description }
                remaining -= 1
                if remaining == 0 { completion(collected) }
            }
        }
    }

    func setFrame(_ window: UInt32, pid: Int32, to frame: CGRect, current: CGRect?,
                  completion: @escaping (CGRect?) -> Void) {
        setFrame(window, pid: pid, to: frame, completion: completion)
    }
}

// MARK: Overlays

struct RGBA: Equatable {
    var red: Double, green: Double, blue: Double, alpha: Double

    static let clear = RGBA(red: 0, green: 0, blue: 0, alpha: 0)
}

/// A border ring around one window. Widths and colours run top, right, bottom, left.
struct BorderDrawing: Equatable {
    var window: UInt32
    /// The window's own frame; the ring is drawn outside it.
    var frame: CGRect
    var widths: [CGFloat]
    var colors: [RGBA]
    var radius: CGFloat
    var roundedRadius: CGFloat = 0
    /// The window is on screen. A window of a hidden workspace keeps the border it was given while it was.
    var isOnScreen = true
}

struct TabDrawing: Equatable {
    enum Alignment: Equatable { case left, center, right }

    /// The container the tab stands for.
    var con: Int
    var rect: CGRect
    var title: String
    /// Marks to show beside the title, each drawn as `[mark]`.
    var marks: [String]
    var border: RGBA
    var background: RGBA
    var text: RGBA
    var alignment: Alignment
}

/// The title row of a tabbed or stacked container, or the title bar of a window with a normal border.
struct TitleBarDrawing: Equatable {
    /// The container whose title bar this is.
    var con: Int
    var rect: CGRect
    /// A window the bar is stacked just above, so it shares the window's place among other windows.
    var above: UInt32?
    var tabs: [TabDrawing]
    /// The bar's workspace is on screen. One of a hidden workspace keeps the bar it was given while it was.
    var isOnScreen = true
    /// The window whose own title bar this is. Nil for the tabs of a tabbed or stacked container.
    var window: UInt32?

    /// The bar as it is when its window is at `frame` rather than at `layout`, where the layout has it: moved
    /// along with the window and as much wider or narrower as the window is.
    func fitted(to frame: CGRect, from layout: CGRect) -> TitleBarDrawing {
        guard frame != layout, rect.width > 0 else { return self }
        var bar = self
        bar.rect.origin.x += frame.minX - layout.minX
        bar.rect.origin.y += frame.minY - layout.minY
        bar.rect.size.width = max(rect.width + frame.width - layout.width, 1)
        let scale = bar.rect.width / rect.width
        for index in bar.tabs.indices {
            let tab = tabs[index].rect
            bar.tabs[index].rect = CGRect(x: bar.rect.minX + (tab.minX - rect.minX) * scale,
                                          y: tab.minY + frame.minY - layout.minY,
                                          width: tab.width * scale, height: tab.height)
        }
        return bar
    }
}

enum TitleBarEvent: Equatable {
    /// Buttons are numbered as in X11: 1 left, 2 middle, 3 right.
    case clicked(tab: Int, button: Int)
    /// A scroll step over a bar: 4 up, 5 down, 6 left, 7 right.
    case scrolled(bar: Int, button: Int)
    /// A tab was dragged and dropped at a point on screen.
    case dropped(tab: Int, at: CGPoint)
}

/// One of ring's own windows that decorates another app's.
struct OverlayWindow: Equatable {
    var id: UInt32
    /// The window it is stacked against.
    var target: UInt32
    var isBorder: Bool
}

/// Where one of ring's own windows is, as far as ring knows.
struct OverlayPlace: Equatable {
    /// The Space it is on: what WindowServer last said, or what ring asked for since. Nil when it has not
    /// been read since it came on screen.
    var space: UInt64?
    /// Set while that is not what WindowServer said: the time from which its answer counts.
    var readAfter: TimeInterval?
}

protocol Overlays: AnyObject {
    var onTitleBar: ((TitleBarEvent) -> Void)? { get set }
    var pinsToSpaces: Bool { get set }
    /// The borders and title bars that are up.
    var windows: [OverlayWindow] { get }
    /// Those that were put on screen since the last call: each is on the Space that was current then,
    /// wherever it was kept before.
    func takeFreshWindows() -> [UInt32]
    /// Shows exactly these borders and title bars. With `restack` each one is put next to its window in the
    /// stacking order again; without it only those that are new are.
    func show(borders: [BorderDrawing], titleBars: [TitleBarDrawing], font: String, fontSize: CGFloat, restack: Bool)
    /// Moves a window's border along with it while it is dragged.
    func follow(_ window: UInt32, to frame: CGRect)
    /// Gives a title bar that is up a new place and size, while its window is dragged or resized.
    func follow(_ bar: TitleBarDrawing)
    /// A window was raised: put its border back next to it.
    func restack(_ window: UInt32)
    func holdAbove(_ window: UInt32?)
    func setHidden(_ hidden: Bool)
}

// MARK: Input

/// What a point on screen is part of, for mouse bindings.
enum PointerArea: Equatable {
    case titlebar, border, content
    /// The desktop: no managed window is there.
    case root
}

/// A `floating_modifier` drag: the left button moves, the right button resizes.
enum DragKind: Equatable {
    case move, resize
}

enum InputAction: Equatable {
    /// A key or mouse binding of the current mode fired.
    case binding(Binding)
    case dragBegan(DragKind, at: CGPoint)
    case dragMoved(DragKind, to: CGPoint)
    case dragEnded(DragKind, at: CGPoint)
    /// The left button went down, wherever: the start of a native window drag or resize, if the pointer is
    /// on a window's title bar or edge.
    case leftMouseDown(at: CGPoint)
    /// The left button was released, wherever: the end of a native window drag or resize, if one was going on.
    case leftMouseUp(at: CGPoint)
    case pointerMoved(to: CGPoint)
}

protocol Input: AnyObject {
    var onAction: ((InputAction) -> Void)? { get set }
    /// Asked while a mouse event waits, so answered from memory: what is at a point. Nil lets the event through
    /// without looking for a binding.
    var areaAt: ((CGPoint) -> PointerArea?)? { get set }
    /// Asked when a button goes down with the floating modifier held: whether ring takes the drag.
    var claimsDrag: ((DragKind, CGPoint) -> Bool)? { get set }

    /// Installs a config's bindings, keeping the current mode if the config still has it. Returns what could
    /// not be bound, one line each.
    func load(_ config: Config) -> [String]
    /// Switches the binding mode. False when there is no such mode.
    func setMode(_ name: String) -> Bool
    var mode: String { get }
    /// Whether `pointerMoved` is reported, for focus-follows-mouse.
    var reportsPointerMoves: Bool { get set }
    /// The user pressed a key or a mouse button, or switched apps with Cmd-Tab, a moment ago.
    var userActedRecently: Bool { get }
    /// Whether a mouse button went down after a time on the scheduler's clock.
    func mousePressed(since time: TimeInterval) -> Bool
    /// A password field has the keyboard to itself: no key reaches ring's bindings.
    var isSecureInput: Bool { get }
    var isSuspended: Bool { get set }
}

// MARK: Time

/// A piece of delayed work that can be called off.
final class ScheduledWork {
    private(set) var isCancelled = false
    func cancel() { isCancelled = true }
}

/// The main run loop as the window manager uses it. The tests drive a virtual one.
protocol Scheduler: AnyObject {
    /// Seconds on a clock that never goes backwards.
    var now: TimeInterval { get }
    /// Runs `work` on the next turn of the main loop.
    func soon(_ work: @escaping () -> Void)
    @discardableResult func after(_ delay: TimeInterval, _ work: @escaping () -> Void) -> ScheduledWork
}

final class MainScheduler: Scheduler {
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func soon(_ work: @escaping () -> Void) {
        DispatchQueue.main.async(execute: work)
    }

    @discardableResult func after(_ delay: TimeInterval, _ work: @escaping () -> Void) -> ScheduledWork {
        let scheduled = ScheduledWork()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            if !scheduled.isCancelled { work() }
        }
        return scheduled
    }
}
