import CoreGraphics
import Foundation

// Where every window has to be after a commit: on which Space and at which frame. The layout pass says what
// each window's frame is and whether it is on screen; `Stages` says which Space it belongs on. This compares
// that with where WindowServer has the windows now, so a commit moves only what is in the wrong place.
//
// A hidden window with no Space to go to (Spaces cannot be used on this macOS, or `hide_method corner`) is
// hidden the way AeroSpace does it: moved to a corner of its display with one point left on screen. macOS
// refuses to put a window entirely off every display, and a corner is the place where that last point matters
// least.

public struct WindowTarget: Equatable, Sendable {
    public var id: UInt32
    /// The frame the layout gives the window.
    public var frame: CGRect
    /// On screen: on the visible workspace of its display and not behind a tab or a fullscreen window.
    public var visible: Bool
    /// The Space it belongs on, nil when there is none for it.
    public var space: UInt64?
    /// The frame of the screen it belongs to, for parking it at a corner. Nil when there is no screen.
    public var screen: CGRect?

    public init(id: UInt32, frame: CGRect, visible: Bool, space: UInt64?, screen: CGRect?) {
        self.id = id
        self.frame = frame
        self.visible = visible
        self.space = space
        self.screen = screen
    }
}

public struct PlacementPlan: Equatable, Sendable {
    /// Windows to move to another Space, by destination, in the order the targets were given.
    public var moves: [UInt64: [UInt32]] = [:]
    /// The frame every window should have. A parked window's frame is its corner frame.
    public var frames: [UInt32: CGRect] = [:]
    /// The windows hidden at a corner rather than on a Space.
    public var parked: Set<UInt32> = []

    public init() {}
}

public enum Placement {
    /// - Parameters:
    ///   - spaces: the Space each window is on now, as WindowServer reports it. A window missing here is moved
    ///     if it has a destination.
    ///   - screens: every screen's frame, to choose a corner no other screen is next to.
    public static func plan(targets: [WindowTarget], spaces: [UInt32: UInt64], screens: [CGRect]) -> PlacementPlan {
        var plan = PlacementPlan()
        for target in targets {
            if let destination = target.space {
                if spaces[target.id] != destination { plan.moves[destination, default: []].append(target.id) }
                plan.frames[target.id] = target.frame
            } else if target.visible {
                // On screen with no Space of ring's choosing: it stays on the Space it is on.
                plan.frames[target.id] = target.frame
            } else if let screen = target.screen {
                let origin = parkedOrigin(size: target.frame.size, on: screen, others: screens.filter { $0 != screen })
                plan.frames[target.id] = CGRect(origin: origin, size: target.frame.size)
                plan.parked.insert(target.id)
            } else {
                plan.frames[target.id] = target.frame
            }
        }
        return plan
    }

    /// Where the top-left of a hidden window of `size` goes on `screen`: a corner, one point of the window
    /// inside. The bottom right is preferred. When another screen lies beside or below so that the rest of the
    /// window would show up there, the corner that shows least of it on other screens is used.
    public static func parkedOrigin(size: CGSize, on screen: CGRect, others: [CGRect]) -> CGPoint {
        let candidates = [
            CGPoint(x: screen.maxX - 1, y: screen.maxY - 1),
            CGPoint(x: screen.minX + 1 - size.width, y: screen.maxY - 1),
            CGPoint(x: screen.maxX - 1, y: screen.minY + 1 - size.height),
            CGPoint(x: screen.minX + 1 - size.width, y: screen.minY + 1 - size.height),
        ]
        func exposed(_ origin: CGPoint) -> CGFloat {
            let window = CGRect(origin: origin, size: size)
            return others.reduce(0) { total, other in
                let overlap = other.intersection(window)
                return overlap.isNull ? total : total + overlap.width * overlap.height
            }
        }
        var best = candidates[0]
        var least = exposed(best)
        for candidate in candidates.dropFirst() where least > 0 {
            let area = exposed(candidate)
            if area < least {
                best = candidate
                least = area
            }
        }
        return best
    }
}
