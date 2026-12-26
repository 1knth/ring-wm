import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingRender

// i3's render_con_split and precalculate_sizes: shares, rounding, nesting, outputs.

@Test func splitSizesRoundLikeI3() {
    #expect(splitSizes(percents: [1.0 / 3, 1.0 / 3, 1.0 / 3], total: 100) == [34, 33, 33])
    // lround rounds 50.5 up for both; the extra point comes off the first child.
    #expect(splitSizes(percents: [0.5, 0.5], total: 101) == [50, 51])
    #expect(splitSizes(percents: [0.25, 0.25, 0.25, 0.25], total: 1001) == [251, 250, 250, 250])
    #expect(splitSizes(percents: [0.7, 0.3], total: 999) == [699, 300])
    #expect(splitSizes(percents: [1], total: 37) == [37])
    #expect(splitSizes(percents: [], total: 100) == [])
}

@Test func splitSizesGiveChildrenWithoutAShareAnEqualOne() {
    #expect(splitSizes(percents: [0, 0, 0], total: 10) == [4, 3, 3])
    #expect(splitSizes(percents: [.nan, 0.5], total: 10) == [5, 5])
    #expect(splitSizes(percents: [-1, 0.5], total: 10) == [5, 5])
}

@Test func splitSizesScaleSharesThatDoNotSumToOne() {
    #expect(splitSizes(percents: [2, 2], total: 100) == [50, 50])
    // 0.6 and an equal share of 0.5, scaled to 0.545 and 0.455.
    #expect(splitSizes(percents: [0.6, 0], total: 90) == [49, 41])
}

@Test func splitSizesAlwaysAddUpToTheTotal() {
    var lottery = Lottery(seed: 7)
    var failures: [String] = []
    for _ in 0..<3000 {
        let count = lottery.pick(1...12)
        let total = lottery.pick(1...3000)
        let shares = lottery.shares(count)
        let sizes = splitSizes(percents: shares, total: total)
        if sizes.reduce(0, +) != total { failures.append("\(shares) of \(total) gave \(sizes)") }
        for (size, share) in zip(sizes, shares) where abs(Double(size) - share * Double(total)) > 1.5 {
            failures.append("\(share) of \(total) gave \(size)")
        }
    }
    #expect(failures.isEmpty, "\(failures.prefix(5))")
}

@Test func twoWindowsShareAHorizontalSplit() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace)
    let b = fixture.window("B", in: workspace)
    let result = fixture.render()

    #expect(workspace.rect == rect(0, 0, 1000, 600))
    #expect(a.rect == rect(0, 0, 500, 600))
    #expect(b.rect == rect(500, 0, 500, 600))
    #expect(a.windowRect == rect(2, 2, 496, 596))
    #expect(b.windowRect == rect(502, 2, 496, 596))
    #expect(a.decoRect == .zero)
    #expect(result.placement(of: a)?.frame == a.windowRect)
    #expect(result.placement(of: b)?.frame == b.windowRect)
    #expect(result.windows.map(\.con) == [a.id, b.id])
}

@Test func verticalSplitFollowsPercents() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace(layout: .splitv)
    let a = fixture.window("A", in: workspace, percent: 0.5)
    let b = fixture.window("B", in: workspace, percent: 0.25)
    let c = fixture.window("C", in: workspace, percent: 0.25)
    fixture.render()

    #expect(a.rect == rect(0, 0, 1000, 300))
    #expect(b.rect == rect(0, 300, 1000, 150))
    #expect(c.rect == rect(0, 450, 1000, 150))
}

@Test func nestedSplitsDivideTheCellTheirParentGaveThem() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace)
    let column = fixture.container(.splitv, in: workspace)
    let b = fixture.window("B", in: column)
    let c = fixture.window("C", in: column)
    fixture.render()

    #expect(a.rect == rect(0, 0, 500, 600))
    #expect(column.rect == rect(500, 0, 500, 600))
    #expect(column.windowRect == .zero)
    #expect(column.decoRect == .zero)
    #expect(b.rect == rect(500, 0, 500, 300))
    #expect(c.rect == rect(500, 300, 500, 300))
    #expect(c.windowRect == rect(502, 302, 496, 296))
}

@Test func childrenTileTheirParentExactlyForAwkwardSizes() {
    var lottery = Lottery(seed: 42)
    var failures: [String] = []

    for round in 0..<60 {
        let fixture = Fixture()
        let size = CGSize(width: lottery.pick(601...2049), height: lottery.pick(401...1301))
        let output = fixture.output(frame: CGRect(origin: CGPoint(x: lottery.pick(-3000...3000),
                                                                  y: lottery.pick(-900...900)), size: size))
        let workspace = fixture.workspace(on: output, layout: round % 2 == 0 ? .splith : .splitv)

        func fill(_ parent: Con, depth: Int) {
            let count = lottery.pick(1...4)
            let weights = (0..<count).map { _ in Double(lottery.pick(300...1000)) }
            let sum = weights.reduce(0, +)
            for weight in weights {
                if depth < 3, lottery.pick(0...2) == 0 {
                    let child = fixture.container(lottery.pick(0...1) == 0 ? .splith : .splitv, in: parent,
                                                  percent: weight / sum)
                    fill(child, depth: depth + 1)
                } else {
                    fixture.window("W", in: parent, percent: weight / sum)
                }
            }
        }
        fill(workspace, depth: 0)
        fixture.render()

        for parent in [workspace] + workspace.descendants where !parent.nodes.isEmpty {
            let horizontal = parent.layout == .splith
            let rects = parent.nodes.map(\.rect)
            let first = rects.first!, last = rects.last!
            let tiles = horizontal
                ? first.minX == parent.rect.minX && last.maxX == parent.rect.maxX
                    && zip(rects, rects.dropFirst()).allSatisfy { $0.maxX == $1.minX }
                    && rects.allSatisfy { $0.minY == parent.rect.minY && $0.height == parent.rect.height }
                : first.minY == parent.rect.minY && last.maxY == parent.rect.maxY
                    && zip(rects, rects.dropFirst()).allSatisfy { $0.maxY == $1.minY }
                    && rects.allSatisfy { $0.minX == parent.rect.minX && $0.width == parent.rect.width }
            if !tiles { failures.append("round \(round): \(parent) \(parent.rect) split into \(rects)") }
            for rect in rects where rect.minX.rounded() != rect.minX || rect.width.rounded() != rect.width
                || rect.minY.rounded() != rect.minY || rect.height.rounded() != rect.height {
                failures.append("round \(round): \(rect) is not in whole points")
            }
        }
        let area = workspace.windowLeaves.map { $0.rect.width * $0.rect.height }.reduce(0, +)
        if area != size.width * size.height { failures.append("round \(round): leaves cover \(area)") }
        for leaf in workspace.windowLeaves where leaf.windowRect != leaf.rect.insetBy(dx: 2, dy: 2) {
            failures.append("round \(round): \(leaf.windowRect) inside \(leaf.rect)")
        }
    }
    #expect(failures.isEmpty, "\(failures.prefix(5))")
}

@Test func outputsAreLaidOutInGlobalCoordinates() {
    let fixture = Fixture()
    let left = fixture.output("Left", frame: rect(0, 0, 1000, 600))
    let right = fixture.output("Right", frame: rect(1000, -200, 800, 1000), visibleFrame: rect(1000, -175, 800, 975),
                               primary: false)
    let one = fixture.workspace("1", on: left)
    let two = fixture.workspace("2", on: right)
    let a = fixture.window("A", in: two)
    let b = fixture.window("B", in: two)
    let result = fixture.render()

    #expect(fixture.tree.root.rect == rect(0, -200, 1800, 1000))
    #expect(right.rect == rect(1000, -200, 800, 1000))
    #expect(two.rect == rect(1000, -175, 800, 975))
    #expect(a.rect == rect(1000, -175, 400, 975))
    #expect(b.rect == rect(1400, -175, 400, 975))
    #expect(result.outputs.map(\.con) == [left.id, right.id])
    #expect(result.outputs[0].workspace == one.id)
    #expect(result.outputs[1].workspace == two.id)
    #expect(result.outputs[1].uuid == "uuid-Right")
    #expect(result.outputs[1].usableFrame == rect(1000, -175, 800, 975))
    #expect(result.placement(of: a)?.outputUUID == "uuid-Right")
    #expect(result.output(right.id)?.name == "Right")
}

@Test func fractionalFramesRoundToWholePoints() {
    let fixture = Fixture()
    let output = fixture.output(frame: rect(0, 0, 1000, 600), visibleFrame: rect(0, 24.5, 1000, 575.5))
    let workspace = fixture.workspace(on: output, layout: .splitv)
    let a = fixture.window("A", in: workspace)
    let b = fixture.window("B", in: workspace)
    fixture.render()

    #expect(workspace.rect == rect(0, 25, 1000, 575))
    #expect(a.rect == rect(0, 25, 1000, 287))
    #expect(b.rect == rect(0, 312, 1000, 288))
}

@Test func renderingTwiceGivesTheSameResult() {
    let fixture = Fixture { $0.gaps = Gaps(inner: 7, top: 3, right: 3, bottom: 3, left: 3) }
    let workspace = fixture.singleWorkspace()
    fixture.window("A", in: workspace, border: .normal)
    let tabs = fixture.container(.tabbed, in: workspace)
    fixture.window("B", in: tabs)
    fixture.window("C", in: tabs)
    fixture.floatingWindow("F", frame: rect(100, 100, 300, 200), on: workspace)
    let first = fixture.render()
    let rects = fixture.tree.allCons.map { [$0.rect, $0.windowRect, $0.decoRect] }
    let second = fixture.render()
    #expect(first == second)
    #expect(fixture.tree.allCons.map { [$0.rect, $0.windowRect, $0.decoRect] } == rects)
}

@Test func horizontalSplitRebalancesForMinimumWidthWindow() {
    let fixture = Fixture {
        $0.gaps = Gaps(inner: 8)
        $0.defaultBorderWidth = 4
    }
    let output = fixture.output(frame: rect(0, 0, 1512, 982))
    let workspace = fixture.workspace("1", on: output, layout: .splith)
    let chrome = fixture.window("Chrome", in: workspace, percent: 0.5)
    let roblox = fixture.window("Roblox", in: workspace, percent: 0.5)

    let result = fixture.render(minSizes: [roblox.windowID: CGSize(width: 800, height: 400)])
    let chromeFrame = result.placement(of: chrome)!.frame
    let robloxFrame = result.placement(of: roblox)!.frame

    #expect(robloxFrame.width == 800)
    #expect(chromeFrame.width == 672)
    #expect(chrome.rect.maxX + 8 == roblox.rect.minX)
    #expect(chromeFrame.maxX < robloxFrame.minX)
    #expect(robloxFrame.maxX <= 1512)
    #expect(roblox.rect.maxX == 1504)
}

@Test func verticalSplitRebalancesForMinimumHeightWindow() {
    let fixture = Fixture {
        $0.gaps = Gaps(inner: 8)
        $0.defaultBorderWidth = 4
    }
    let output = fixture.output(frame: rect(0, 0, 1000, 1000))
    let workspace = fixture.workspace("1", on: output, layout: .splitv)
    let top = fixture.window("Top", in: workspace, percent: 0.5)
    let bottom = fixture.window("Bottom", in: workspace, percent: 0.5)

    let result = fixture.render(minSizes: [bottom.windowID: CGSize(width: 0, height: 600)])
    let topFrame = result.placement(of: top)!.frame
    let bottomFrame = result.placement(of: bottom)!.frame

    #expect(bottomFrame.height == 600)
    #expect(topFrame.height == 360)
    #expect(top.rect.maxY + 8 == bottom.rect.minY)
    #expect(topFrame.maxY < bottomFrame.minY)
    #expect(bottomFrame.maxY <= 1000)
}

@Test func minimumSizeRebalancingLeavesTreePercentsUntouched() {
    let fixture = Fixture {
        $0.gaps = Gaps(inner: 8)
        $0.defaultBorderWidth = 4
    }
    let output = fixture.output(frame: rect(0, 0, 1512, 982))
    let workspace = fixture.workspace("1", on: output, layout: .splith)
    let chrome = fixture.window("Chrome", in: workspace, percent: 0.5)
    let roblox = fixture.window("Roblox", in: workspace, percent: 0.5)
    let minSizes: [WindowID: CGSize] = [roblox.windowID: CGSize(width: 800, height: 400)]

    let narrow = fixture.render(minSizes: minSizes)
    #expect(narrow.placement(of: roblox)!.frame.width == 800)
    #expect(chrome.percent == 0.5)
    #expect(roblox.percent == 0.5)

    output.output?.frame = rect(0, 0, 2000, 1000)
    output.output?.visibleFrame = rect(0, 0, 2000, 1000)
    let wide = fixture.render(minSizes: minSizes)
    #expect(wide.placement(of: chrome)!.frame.width == 980)
    #expect(wide.placement(of: roblox)!.frame.width == 980)
    #expect(chrome.percent == 0.5)
    #expect(roblox.percent == 0.5)

    workspace.nodes.removeAll { $0 === roblox }
    workspace.focusOrder.removeAll { $0 === roblox }
    let other = fixture.window("Other", in: workspace, percent: 0.5)
    let replaced = fixture.render(minSizes: minSizes)
    #expect(replaced.placement(of: chrome)!.frame.width == 980)
    #expect(replaced.placement(of: other)!.frame.width == 980)
}
