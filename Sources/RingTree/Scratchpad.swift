import CoreGraphics
import RingModel
import Foundation

// The scratchpad, after i3's scratchpad.c and the `move scratchpad` and `scratchpad show` commands. Hidden
// scratchpad windows are floating containers of the internal workspace `__i3_scratch`. Whether a floating
// container is a scratchpad window, and whether it still has its default size, is the `scratchpadState` of the
// container it wraps (in i3 it is the floating container's own state).

public extension Tree {
    /// `move scratchpad`: floats the container if it is tiled, and moves it to the scratchpad workspace
    /// (`tree.scratchpadWorkspace`), where nothing is shown. Focus goes to what follows it on its workspace.
    /// A container already there is left alone. Moving a workspace moves everything on it, one container at a
    /// time, as i3 does. Throws when focus is inside a fullscreen container that it may not leave.
    /// i3's `scratchpad_move`.
    func moveToScratchpad(_ con: Con) throws(TreeError) {
        if con.kind == .workspace {
            guard !con.isInternal else { return }
            for child in con.focusOrder { try moveToScratchpad(child) }
            return
        }
        guard con.kind == .con || con.kind == .floatingCon, let workspace = con.workspace else { return }
        let scratch = scratchpadWorkspace
        if workspace === scratch { return }

        // A scratchpad window is never fullscreen.
        if focused.kind != .workspace, focused.fullscreenMode != .none {
            disableFullscreen(focused)
        }
        for fullscreen in ([con] + con.descendants) where fullscreen.fullscreenMode != .none {
            disableFullscreen(fullscreen)
        }
        guard fullscreenPermitsFocusing(scratch) else {
            throw TreeError("Cannot move out of a fullscreen container.")
        }

        // 1: the container floats. The user chose to have it there, so it is not automatic.
        let wasFloating = con.floatingWrapper != nil
        if !wasFloating, !floatingEnable(con, automatic: false) { return }
        guard let wrapper = con.floatingWrapper, let child = wrapper.nodes.first else { return }

        // 2: off to the scratchpad, keeping its coordinates.
        move(wrapper, toWorkspace: scratch, fixCoordinates: true, dontWarp: true, ignoreFocus: false)

        // 3: a container that was tiled until now gets the default size when it is shown; one that floated
        // keeps the frame it had.
        if !wasFloating {
            child.scratchpadState = .fresh
        } else if child.scratchpadState == .none {
            child.scratchpadState = .changed
        }
    }

    /// `scratchpad show`. Without criteria (`con` nil), the first that applies of: the focused window is a
    /// scratchpad window: it is hidden; a scratchpad window is on the focused workspace without focus: it gets
    /// focus; one is on the workspace another output shows: it comes here; else the scratchpad window that has
    /// been hidden longest is shown, so that repeated calls cycle through them. With criteria, `con` is the
    /// window they matched: it is hidden if it is on the focused workspace, else brought here. It must be a
    /// scratchpad window. A window shown from the scratchpad while it still has its default size is sized to
    /// half the width and three quarters of the height of the workspace and centred there; one shown from
    /// another display keeps its place relative to the display. Throws when there is nothing to show, or when
    /// `con` is not a scratchpad window. i3's `scratchpad_show`.
    func scratchpadShow(_ con: Con? = nil) throws(TreeError) {
        guard let active = focusedWorkspace, !active.isInternal else {
            throw TreeError("You don't have any scratchpad windows yet.")
        }
        let scratch = scratchpadWorkspace

        if let con {
            guard con.scratchpadState != .none, let wrapper = con.parent, isScratchpadWrapper(wrapper),
                  let current = wrapper.workspace else {
                throw TreeError("Window is not in the scratchpad, doing nothing.")
            }
            disableFocusedFullscreen()
            if current === active {
                try moveToScratchpad(con)
            } else {
                show(scratchpadWrapper: wrapper, on: active)
            }
            return
        }

        // Hide the focused scratchpad window.
        if let wrapper = focused.floatingWrapper, isScratchpadWrapper(wrapper) {
            try moveToScratchpad(focused)
            return
        }

        let focusedWrapper = focused.floatingWrapper
        let here = active.floatingNodes.first { isScratchpadWrapper($0) && $0 !== focusedWrapper }
        let elsewhere = outputs.lazy.compactMap { self.visibleWorkspace(of: $0) }.filter { $0 !== active }
            .flatMap(\.floatingNodes).first { self.isScratchpadWrapper($0) }
        let hidden = scratch.focusOrder.first { $0.kind == .floatingCon }
        guard here != nil || elsewhere != nil || hidden != nil else {
            throw TreeError("You don't have any scratchpad windows yet.")
        }
        disableFocusedFullscreen()

        if let here {
            activate(here.descendTilingFocused())
        } else if let elsewhere {
            guard move(elsewhere, toWorkspace: active, fixCoordinates: true, dontWarp: false, ignoreFocus: false) else { return }
            activate(elsewhere.descendFocused())
        } else if let hidden {
            show(scratchpadWrapper: hidden, on: active)
        }
    }

    /// Whether a floating container is a scratchpad window, hidden or shown.
    private func isScratchpadWrapper(_ wrapper: Con) -> Bool {
        wrapper.kind == .floatingCon && (wrapper.nodes.first?.scratchpadState ?? .none) != .none
    }

    /// Showing anything from the scratchpad ends the fullscreen that focus is in.
    private func disableFocusedFullscreen() {
        var fullscreen: Con? = focused
        while let current = fullscreen, current.fullscreenMode == .none { fullscreen = current.parent }
        if let fullscreen, fullscreen.kind != .workspace, fullscreen.kind != .output, fullscreen.kind != .root {
            disableFullscreen(fullscreen)
        }
    }

    /// Brings a scratchpad window to the focused workspace `active` and focuses it.
    private func show(scratchpadWrapper wrapper: Con, on active: Con) {
        guard let child = wrapper.nodes.first else { return }
        let fromScratchpad = wrapper.workspace?.isInternal == true
        // The scratchpad has no display: the window's frame still tells which one it was hidden from.
        let hiddenFrom = fromScratchpad ? output(containing: CGPoint(x: wrapper.rect.midX, y: wrapper.rect.midY)) : nil
        guard move(wrapper, toWorkspace: active, fixCoordinates: true, dontWarp: false, ignoreFocus: false) else { return }

        if child.scratchpadState == .fresh {
            let area = active.rect == .zero ? (active.outputCon?.output?.visibleFrame ?? .zero) : active.rect
            wrapper.rect.size = CGSize(width: (area.width * 0.5).rounded(.down), height: (area.height * 0.75).rounded(.down))
            checkFloatingSize(wrapper)
            centerFloating(wrapper, in: area)
        } else if let hiddenFrom, let destination = active.outputCon, hiddenFrom !== destination,
                  let from = hiddenFrom.output?.frame, let to = destination.output?.frame {
            fixFloatingCoordinates(wrapper, from: from, to: to)
        }
        activate(wrapper.descendFocused())
    }
}
