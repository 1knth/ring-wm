import CoreGraphics
import RingModel
import Foundation

public extension RenderResult {
    func target(at point: CGPoint) -> HitTarget? {
        regions.first { $0.rect.contains(point) }?.target
    }

    func window(at point: CGPoint) -> WindowPlacement? {
        guard case let .window(con, _) = target(at: point) else { return nil }
        return windows.first { $0.con == con }
    }

    func output(at point: CGPoint) -> OutputLayout? {
        outputs.first { $0.frame.contains(point) }
    }

    func workspace(at point: CGPoint) -> ConID? {
        output(at: point)?.workspace
    }
}
