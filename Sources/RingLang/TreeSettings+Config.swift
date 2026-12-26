import CoreGraphics
import RingModel
import Foundation

extension Config {
    /// What the tree operations and the layout pass need from this config.
    ///
    /// `workspaceGaps` holds each configured workspace's effective gaps: the global gaps with the sides its
    /// `workspace <name> gaps` lines set replaced, which is how i3 combines them.
    public var treeSettings: TreeSettings {
        var settings = TreeSettings()
        settings.defaultOrientation = defaultOrientation
        settings.workspaceLayout = workspaceLayout
        settings.workspaceScope = workspaceScope
        settings.defaultBorderStyle = defaultBorder.style
        settings.defaultBorderWidth = defaultBorder.width
        settings.defaultFloatingBorderStyle = defaultFloatingBorder.style
        settings.defaultFloatingBorderWidth = defaultFloatingBorder.width
        settings.hideEdgeBorders = hideEdgeBorders
        settings.smartBorders = smartBorders
        settings.smartGaps = smartGaps
        settings.gaps = gaps
        settings.workspaceGaps = Dictionary(workspaceGaps.map { ($0.workspace, $0.applied(to: gaps)) },
                                            uniquingKeysWith: { $1 })
        settings.reserved = reserved
        settings.focusWrapping = focusWrapping
        settings.workspaceAutoBackAndForth = workspaceAutoBackAndForth
        settings.popupDuringFullscreen = popupDuringFullscreen
        settings.floatingMinimumSize = CGSize(width: floatingMinimumSize.width, height: floatingMinimumSize.height)
        settings.floatingMaximumSize = CGSize(width: floatingMaximumSize.width, height: floatingMaximumSize.height)
        settings.workspaceAssignments = workspaceOutputs
        settings.bindingWorkspaceNames = Self.bindingWorkspaceNames(bindings)
        settings.titleAlign = titleAlign
        settings.titleBarHeight = Self.titleBarHeight(font: font)
        settings.showMarks = showMarks
        settings.tabBars = tabBars
        settings.accordionPadding = accordionPadding
        return settings
    }

    /// The workspace names the bindings switch to, in order, as i3's `extract_workspace_names_from_bindings`
    /// finds them: commands that start with `workspace`, minus `next`, `prev`, `next_on_output`,
    /// `prev_on_output`, `back_and_forth` and `current`, with `--no-auto-back-and-forth` and `number` skipped,
    /// and without i3-internal names starting with `__`. Duplicates are kept, as in i3.
    public static func bindingWorkspaceNames(_ bindings: [Binding]) -> [String] {
        var names: [String] = []
        let keyword = Array("workspace".utf8)
        for binding in bindings {
            let command = Array(binding.command.utf8)
            guard command.count >= keyword.count + 1, Lex.hasLiteral(command, at: 0, keyword) else { continue }
            var position = keyword.count + 1
            func skipBlanks() { while Byte.isBlank(Lex.at(command, position)) { position += 1 } }
            func starts(_ word: String) -> Bool { Lex.hasLiteral(command, at: position, Array(word.utf8)) }
            skipBlanks()
            if ["next", "prev", "next_on_output", "prev_on_output", "back_and_forth", "current"].contains(where: starts) {
                continue
            }
            if starts("--no-auto-back-and-forth") {
                position += "--no-auto-back-and-forth".utf8.count
                skipBlanks()
            }
            if starts("number") {
                position += "number".utf8.count
                skipBlanks()
            }
            guard let name = Lex.commandString(command, &position, asWord: false), !name.hasPrefix("__") else {
                continue
            }
            names.append(name)
        }
        return names
    }

    /// The title bar height for a font description: i3's font height plus 4, rounded up to even, with a pango
    /// size in points taken at i3's 96 dpi (a pixel size as is). 22 when there is no font or it has no size.
    public static func titleBarHeight(font: String?) -> Int {
        guard let font, let last = font.split(whereSeparator: { $0 == " " || $0 == "\t" }).last else { return 22 }
        let isPixels = last.lowercased().hasSuffix("px")
        guard let size = Double(isPixels ? last.dropLast(2) : last), size > 0, size < 200 else { return 22 }
        let fontHeight = Int((size * (isPixels ? 1 : 4.0 / 3.0) * 1.25).rounded(.up))
        let height = fontHeight + 4
        return height + (height & 1)
    }
}
