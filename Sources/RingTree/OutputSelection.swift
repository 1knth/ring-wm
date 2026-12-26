import CoreGraphics
import RingModel
import Foundation

// Finding an output the way commands name them: by direction, by turn, by role or by name. After i3's
// `get_output_next`, `get_output_next_wrap` and `get_output_from_string`.

/// An output as a command names it.
public enum OutputSelector: Equatable, Sendable {
    /// The nearest output that way, wrapping round to the farthest one the other way.
    case direction(Direction)
    case current
    /// The next or previous output in the order they were connected, wrapping round.
    case next, prev
    case primary
    /// The first output that is not the primary one.
    case nonprimary
    case name(String)
}

public extension Tree {
    var orderedOutputs: [Con] {
        outputs.sorted { lhs, rhs in
            let lhsPrimary = lhs.output?.isPrimary == true
            let rhsPrimary = rhs.output?.isPrimary == true
            if lhsPrimary != rhsPrimary { return lhsPrimary }
            let lhsFrame = lhs.output?.frame ?? lhs.rect
            let rhsFrame = rhs.output?.frame ?? rhs.rect
            if lhsFrame.minX != rhsFrame.minX { return lhsFrame.minX < rhsFrame.minX }
            if lhsFrame.minY != rhsFrame.minY { return lhsFrame.minY < rhsFrame.minY }
            return lhs.name < rhs.name
        }
    }

    func monitorIndex(of output: Con) -> Int? {
        orderedOutputs.firstIndex { $0 === output }.map { $0 + 1 }
    }

    /// The nearest (or with `farthest`, the farthest) output in a direction from `current` that overlaps it
    /// across that direction. Nil when there is none. i3's `get_output_next`.
    func output(_ direction: Direction, of current: Con, farthest: Bool = false) -> Con? {
        guard let from = current.output?.frame else { return nil }
        var best: Con?
        for candidate in outputs where candidate !== current {
            guard let other = candidate.output?.frame else { continue }
            switch direction {
            case .right where other.minX > from.minX, .left where other.minX < from.minX:
                if other.maxY <= from.minY || from.maxY <= other.minY { continue }
            case .down where other.minY > from.minY, .up where other.minY < from.minY:
                if other.maxX <= from.minX || from.maxX <= other.minX { continue }
            default:
                continue
            }
            guard let chosen = best?.output?.frame else {
                best = candidate
                continue
            }
            let nearer: Bool
            switch direction {
            case .right: nearer = other.minX < chosen.minX
            case .left: nearer = other.minX > chosen.minX
            case .down: nearer = other.minY < chosen.minY
            case .up: nearer = other.minY > chosen.minY
            }
            if nearer != farthest { best = candidate }
        }
        return best
    }

    /// As `output(_:of:)`, wrapping round: with nothing that way, the farthest output the other way, and with
    /// nothing there either, `current` itself. i3's `get_output_next_wrap`.
    func outputWrapping(_ direction: Direction, of current: Con) -> Con {
        output(direction, of: current) ?? output(direction.opposite, of: current, farthest: true) ?? current
    }

    /// The output a selector means, seen from `current`. Nil when a name matches nothing.
    func output(_ selector: OutputSelector, from current: Con) -> Con? {
        let all = outputs
        switch selector {
        case .direction(let direction):
            return outputWrapping(direction, of: current)
        case .current:
            return current
        case .next, .prev:
            guard let index = all.firstIndex(where: { $0 === current }), !all.isEmpty else { return all.first }
            let step = selector == .next ? 1 : all.count - 1
            return all[(index + step) % all.count]
        case .primary:
            return primaryOutput
        case .nonprimary:
            return all.first { $0.output?.isPrimary != true } ?? all.first
        case .name(let name):
            if let exact = all.first(where: { $0.name.lowercased() == name.lowercased() }) {
                return exact
            }
            if !name.isEmpty, name.allSatisfy({ $0.isASCII && $0.isNumber }), let index = Int(name) {
                let ordered = orderedOutputs
                return index >= 1 && index <= ordered.count ? ordered[index - 1] : nil
            }
            return output(named: name)
        }
    }

    /// The output a list of selectors means, as in `focus output left DELL`: the one after `current` in the
    /// list when `current` is in it, else the first that exists. i3's `user_output_names_find_next`.
    func output(_ selectors: [OutputSelector], from current: Con) -> Con? {
        let resolved = selectors.compactMap { output($0, from: current) }
        guard !resolved.isEmpty else { return nil }
        if selectors.count > 1, let index = resolved.firstIndex(where: { $0 === current }) {
            return resolved[(index + 1) % resolved.count]
        }
        return resolved.first
    }
}
