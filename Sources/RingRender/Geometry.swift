import CoreGraphics
import Foundation

/// A rect in whole points: i3's `Rect`.
///
/// The layout pass does all of its arithmetic on these, so children fill their parent exactly: no one-point
/// holes and no overlaps. `CGRect`s only appear at the edges, where output frames come in and the finished
/// rects are written to the tree.
struct IntRect: Equatable, Sendable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int

    static let zero = IntRect(x: 0, y: 0, width: 0, height: 0)

    init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// Rounds each edge to the nearest point, so two rects that share an edge still share it afterwards.
    /// A rect that is not finite (`CGRect.null`, `.infinite`) becomes `.zero`.
    init(_ rect: CGRect) {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.size.width.isFinite, rect.size.height.isFinite
        else {
            self = .zero
            return
        }
        let standardized = rect.standardized
        let left = IntRect.round(standardized.minX)
        let top = IntRect.round(standardized.minY)
        self.init(x: left, y: top,
                  width: IntRect.round(standardized.maxX) - left,
                  height: IntRect.round(standardized.maxY) - top)
    }

    /// Rounds half away from zero, like C's `lround`, and keeps the value far inside `Int`'s range.
    static func round(_ value: CGFloat) -> Int {
        let limit: CGFloat = 1_000_000_000
        return Int(min(max(value, -limit), limit).rounded(.toNearestOrAwayFromZero))
    }

    var maxX: Int { x + width }
    var maxY: Int { y + height }

    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    /// Moves each edge inward by the given number of points. A negative amount moves the edge outward.
    func inset(top: Int = 0, left: Int = 0, bottom: Int = 0, right: Int = 0) -> IntRect {
        IntRect(x: x + left, y: y + top, width: width - left - right, height: height - top - bottom)
    }

    func inset(by widths: EdgeWidths) -> IntRect {
        inset(top: widths.top, left: widths.left, bottom: widths.bottom, right: widths.right)
    }

    /// i3's `rect_sanitize_dimensions`: no side is ever shorter than one point, however little room there is.
    var sanitized: IntRect {
        IntRect(x: x, y: y, width: max(width, 1), height: max(height, 1))
    }
}

/// How a split container's length is shared among its children. i3's `precalculate_sizes`.
///
/// Each child gets its `percent` of `total`, rounded to a whole point; the rounding error is then handed out
/// one point at a time from the first child on, so the sizes always add up to exactly `total`. A child
/// without a share (`percent <= 0`) gets an equal one, as in i3. Unlike i3, shares that do not sum to 1 are
/// scaled so that they do, which keeps the result sane for a tree whose percents were never normalized.
func splitSizes(percents: [Double], total: Int) -> [Int] {
    let count = percents.count
    guard count > 0 else { return [] }
    if count == 1 { return [total] }

    let fallback = 1 / Double(count)
    var sum = 0.0
    for percent in percents {
        sum += (percent > 0 && percent.isFinite) ? percent : fallback
    }
    let scale = abs(sum - 1) > 1e-9 ? (1.0 / sum) : 1.0
    let totalDouble = Double(total)

    var sizes: [Int] = []
    sizes.reserveCapacity(count)
    var assigned = 0
    for percent in percents {
        let share = ((percent > 0 && percent.isFinite) ? percent : fallback) * scale
        let size = Int((share * totalDouble).rounded(.toNearestOrAwayFromZero))
        sizes.append(size)
        assigned += size
    }

    let step = assigned < total ? 1 : -1
    while assigned != total {
        for index in 0..<count where assigned != total {
            sizes[index] += step
            assigned += step
        }
    }
    return sizes
}
