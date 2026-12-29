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

public struct ScreenArea: Equatable, Sendable {
    public var frame: CGRect
    public var visibleFrame: CGRect

    public init(frame: CGRect, visibleFrame: CGRect? = nil) {
        self.frame = frame
        self.visibleFrame = visibleFrame ?? frame
    }

    public var area: CGRect {
        let clipped = visibleFrame.intersection(frame)
        return clipped.isNull || clipped.isEmpty ? frame : clipped
    }
}

public struct WindowTarget: Equatable, Sendable {
    public var id: UInt32
    /// The frame the layout gives the window.
    public var frame: CGRect
    /// On screen: on the visible workspace of its display and not behind a tab or a fullscreen window.
    public var visible: Bool
    /// The Space it belongs on, nil when there is none for it.
    public var space: UInt64?
    public var screen: ScreenArea?
    public var actualSize: CGSize?
    public var minSize: CGSize?

    public init(id: UInt32, frame: CGRect, visible: Bool, space: UInt64?, screen: ScreenArea?,
                actualSize: CGSize? = nil, minSize: CGSize? = nil) {
        self.id = id
        self.frame = frame
        self.visible = visible
        self.space = space
        self.screen = screen
        self.actualSize = actualSize
        self.minSize = minSize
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
    public static func plan(targets: [WindowTarget], spaces: [UInt32: UInt64], screens: [ScreenArea],
                            avoiding: [CGRect] = []) -> PlacementPlan {
        var plan = PlacementPlan()
        for target in targets {
            if let destination = target.space {
                if spaces[target.id] != destination { plan.moves[destination, default: []].append(target.id) }
                plan.frames[target.id] = clampOrigin(target.frame, minSize: target.minSize, to: target.screen)
            } else if target.visible {
                // On screen with no Space of ring's choosing: it stays on the Space it is on.
                plan.frames[target.id] = clampOrigin(target.frame, minSize: target.minSize, to: target.screen)
            } else if let screen = target.screen {
                let effectiveSize = CGSize(
                    width: max(target.frame.width, target.actualSize?.width ?? 0, target.minSize?.width ?? 0),
                    height: max(target.frame.height, target.actualSize?.height ?? 0, target.minSize?.height ?? 0)
                )
                let origin = parkedOrigin(size: effectiveSize, on: screen, screens: screens, avoiding: avoiding)
                plan.frames[target.id] = CGRect(origin: origin, size: effectiveSize)
                plan.parked.insert(target.id)
            } else {
                plan.frames[target.id] = target.frame
            }
        }
        return plan
    }

    private static func clampOrigin(_ frame: CGRect, minSize: CGSize?, to screen: ScreenArea?) -> CGRect {
        guard let minSize, let area = screen?.area else { return frame }
        var clamped = frame
        let effectiveWidth = max(frame.width, minSize.width)
        if frame.minX + effectiveWidth > area.maxX {
            clamped.origin.x = max(area.minX, area.maxX - effectiveWidth)
        }
        let effectiveHeight = max(frame.height, minSize.height)
        if frame.minY + effectiveHeight > area.maxY {
            clamped.origin.y = max(area.minY, area.maxY - effectiveHeight)
        }
        return clamped
    }

    public static func parkedOrigin(size: CGSize, on screen: ScreenArea, screens: [ScreenArea] = [],
                                    avoiding: [CGRect] = []) -> CGPoint {
        let ordered = [screen] + screens.filter { $0 != screen }
        var best: CGPoint?
        var least = (actual: CGFloat.infinity, clamped: CGFloat.infinity)
        for display in ordered {
            let area = display.area
            let others = ordered.filter { $0 != display }.map(\.frame) + avoiding
            let headroom = min(CGFloat(64), area.height)
            let candidates = [
                CGPoint(x: area.maxX - 1, y: area.maxY - 1),
                CGPoint(x: area.minX + 1 - size.width, y: area.maxY - 1),
            ]
            for candidate in candidates {
                let window = CGRect(origin: candidate, size: size)
                let clamped = CGRect(x: candidate.x, y: candidate.y - headroom, width: size.width, height: size.height + headroom)
                var actualExposed: CGFloat = 0
                var clampedExposed: CGFloat = 0
                for other in others {
                    let overlap = other.intersection(window)
                    if !overlap.isEmpty { actualExposed += overlap.width * overlap.height }
                    let clampedOverlap = other.intersection(clamped)
                    if !clampedOverlap.isEmpty { clampedExposed += clampedOverlap.width * clampedOverlap.height }
                }
                if clampedExposed == 0 { return candidate }
                let score = (actual: actualExposed, clamped: clampedExposed)
                if score < least {
                    least = score
                    best = candidate
                }
            }
        }
        return best ?? CGPoint(x: screen.area.maxX - 1, y: screen.area.maxY - 1)
    }

    public static func rescueFloatingFrame(_ frame: CGRect, on screens: [ScreenArea]) -> CGRect {
        guard !screens.isEmpty, frame.width >= 1, frame.height >= 1 else { return frame }
        let areas = screens.map(\.area)
        let onScreen = areas.contains { area in
            let overlap = area.intersection(frame)
            return !overlap.isNull && overlap.width > 8 && overlap.height > 8
        }
        guard !onScreen else { return frame }
        let area = areas.first { !$0.intersection(frame).isEmpty }
            ?? screens.first { !$0.frame.intersection(frame).isEmpty }?.area
            ?? areas[0]
        let width = min(frame.width, area.width)
        let height = min(frame.height, area.height)
        let x = min(max(frame.minX, area.minX), area.maxX - width)
        let y = min(max(frame.minY, area.minY), area.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
