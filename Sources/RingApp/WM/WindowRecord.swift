import CoreGraphics
import RingModel
import RingPolicy
import RingTree
import Foundation

/// What ring knows about one window of another app, in or out of the tree.
final class WindowRecord {
    enum Stage: Equatable {
        /// It exists and there is nothing to manage: minimized or hidden when first seen, an unselected tab of
        /// a native tab group, or a window that left the tree and may come back.
        case dormant
        /// Its app is being asked what it is.
        case describing
        /// A popup or panel that is left alone.
        case ignored
        /// Possibly the next tab of a window in the tree; see `TabTracker`.
        case held
        /// A leaf in the tree.
        case managed
        /// Was in the tree and will go back where it was: minimized, its app hidden, or in macOS full screen.
        case suspended(SuspendReason)
    }

    let id: UInt32
    let pid: Int32
    let appName: String
    let bundleID: String
    var stage = Stage.dormant
    /// WindowServer's facts as of the last look.
    var facts: ServerFacts
    /// What the app said about the window when it was asked.
    var description: WindowDescription?
    /// How the window enters the tree when no rule says otherwise.
    var floats = false
    /// Counts the questions put to the app, so that a late answer to an earlier one is dropped.
    var generation = 0
    var describeAttempts = 0
    static let patience = 6
    /// The user is moving or resizing it with the mouse: nothing is written to it until the button is released.
    var isDragged = false
    /// When a `no_focus` rule kept it from taking focus as it opened. macOS gives a new window the keyboard
    /// anyway; for a moment after this, that is undone.
    var deniedFocusAt: TimeInterval?
    /// The corner radius of its outline, once asked of WindowServer.
    var cornerRadius: CGFloat?
    var cornerRadiusAttempts = 0

    init(id: UInt32, facts: ServerFacts, appName: String, bundleID: String) {
        self.id = id
        self.pid = facts.pid
        self.facts = facts
        self.appName = appName
        self.bundleID = bundleID
    }

    var isLeftAlone: Bool {
        stage == .ignored || stage == .describing && describeAttempts >= Self.patience
    }

    /// The window as the tree stores it.
    var info: WindowInfo {
        let ax = description?.facts ?? AccessibilityFacts()
        let type: WindowType
        switch WindowClassifier.kind(ax) {
        case .normal: type = .normal
        case .dialog: type = .dialog
        case .utility: type = .utility
        case .popup: type = .popupMenu
        case .unknown: type = .unknown
        }
        return WindowInfo(id: id, pid: pid, appName: appName, bundleID: bundleID, title: ax.title, role: ax.subrole,
                          type: type, isResizable: ax.isResizable, hasFullscreenButton: ax.hasFullscreenButton,
                          identifier: ax.identifier)
    }
}
