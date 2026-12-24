import CoreGraphics
import Foundation

// How ring uses native Spaces. Its workspaces are its own, and each one that has windows lives on a Space of
// its own, its stage. Every stage is drawn all the time; the stage of the workspace a display shows is in
// place, and every other stage is slid far off screen. Sliding a Space is one WindowServer call whatever is
// on it, so a workspace switch costs the same with one window or twenty, never asks an app, and needs no Dock.
//
// Each display has:
//   home       the user Space the Dock believes the display is on. ring keeps nothing there by choice.
//   backstage  a Space that is never drawn, for windows that are in a workspace but not to be seen in it: the
//              unselected tabs of a tabbed container, what a fullscreen container covers, the scratchpad.
//   stages     one per workspace, made when the workspace first needs one and removed after it is gone.
//   a spare    one empty stage kept ready, so a new workspace does not wait for a Space to be made.
//   anchor     a Space that nothing is ever put on, never slid, and drawn after every other. WindowServer
//              draws a window that is on every Space (a launcher's panel, the desktop's icons, Notification
//              Center's) with the Space it was last asked to draw, wherever that Space is (measured on macOS
//              15.7.7). Without the anchor that is a stage slid away, and those windows go off screen with it.
//
// Where a stage cannot be had (the Space could not be made, or `hide_method space`), a workspace does without:
// while it is visible its windows are on home, and while it is not they are on the backstage, moved there one
// by one. That is how ring worked before stages, and it is the fallback.
//
// Nothing here calls macOS: the caller passes in what the displays report and performs what comes back.

public enum SpaceKind: String, Codable, Sendable {
    case user, fullscreen, system
}

public struct SpaceEntry: Equatable, Sendable {
    public var id: UInt64
    public var kind: SpaceKind
    public var uuid: String
    public init(id: UInt64, kind: SpaceKind = .user, uuid: String = "") {
        self.id = id
        self.kind = kind
        self.uuid = uuid
    }
}

/// A display as WindowServer reports it: its Spaces in order and its current one.
public struct DisplaySpaces: Equatable, Sendable {
    /// The name WindowServer has for the display's set of Spaces: the display's UUID, or one name for all
    /// displays with "Displays have separate Spaces" off.
    public var display: String
    /// The display's own UUID, whatever its set of Spaces is called.
    public var uuid: String
    public var shown: UInt64
    public var spaces: [SpaceEntry]
    public init(display: String, uuid: String? = nil, shown: UInt64, spaces: [SpaceEntry]) {
        self.display = display
        self.uuid = uuid ?? display
        self.shown = shown
        self.spaces = spaces
    }

    var userSpaces: [UInt64] { spaces.filter { $0.kind == .user }.map(\.id) }

    /// Whether the display's current Space is a full-screen app's.
    public var showsFullscreen: Bool { spaces.contains { $0.id == shown && $0.kind == .fullscreen } }
}

/// A workspace that wants a stage, and the display it is on.
public struct StageNeed: Equatable, Sendable {
    public var workspace: Int
    public var display: String
    public init(workspace: Int, display: String) {
        self.workspace = workspace
        self.display = display
    }
}

/// The Spaces the caller has to make before every need is met.
public struct StageRequests: Equatable, Sendable {
    /// Displays without a backstage.
    public var backstages: [String] = []
    /// Workspaces without a stage, in the order they were asked for.
    public var stages: [StageNeed] = []
    /// Displays without an anchor.
    public var anchors: [String] = []
    public init() {}
    public var isEmpty: Bool { backstages.isEmpty && stages.isEmpty && anchors.isEmpty }
}

/// What every stage should be doing, and which Space each display should have as its current one.
public struct StageDirections: Equatable, Sendable {
    /// Stages in place: their windows are on screen.
    public var on: Set<UInt64> = []
    /// Stages slid away.
    public var away: Set<UInt64> = []
    /// The current Space each display should have. A display that shows a full-screen app has no entry.
    public var current: [String: UInt64] = [:]
    public init() {}
}

public extension Array where Element == DisplaySpaces {
    /// The name of the set of Spaces an output's display has: its own display's, or, with "Displays have
    /// separate Spaces" off, the one set there is, which has a name of its own and every output shares.
    /// Nil for a display that is not listed. One display being listed alone does not make its Spaces
    /// everyone's: while displays come and go the others can be missing for a moment.
    func spaceKey(forOutput uuid: String) -> String? {
        if let own = first(where: { $0.uuid.caseInsensitiveCompare(uuid) == .orderedSame }) { return own.display }
        if count == 1, let shared = first, shared.display.caseInsensitiveCompare(shared.uuid) != .orderedSame { return shared.display }
        return nil
    }
}

public struct Stages: Codable, Equatable, Sendable {
    public private(set) var home: [String: UInt64] = [:]
    public private(set) var backstage: [String: UInt64] = [:]
    /// The stage of each workspace, by the workspace's container id.
    public private(set) var stage: [Int: UInt64] = [:]
    public private(set) var spare: [String: UInt64] = [:]
    /// Each display's anchor, the Space drawn last so that windows on every Space are drawn in place.
    public private(set) var anchor: [String: UInt64] = [:]
    /// The display each Space ring uses is on.
    public private(set) var display: [UInt64: String] = [:]
    /// Spaces ring made itself. They are removed when ring quits.
    public private(set) var created: Set<UInt64> = []
    public private(set) var createdUUIDs: Set<String> = []
    public var dockStartedAt: TimeInterval?

    private enum CodingKeys: String, CodingKey {
        case home, backstage, stage, spare, anchor, display, created, createdUUIDs, dockStartedAt
    }

    public init() {}

    public init(createdUUIDs: Set<String>) {
        self.createdUUIDs = createdUUIDs
    }

    /// What a ring from before anchors saved has none: one is made on the first commit.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        home = try container.decode([String: UInt64].self, forKey: .home)
        backstage = try container.decode([String: UInt64].self, forKey: .backstage)
        stage = try container.decode([Int: UInt64].self, forKey: .stage)
        spare = try container.decode([String: UInt64].self, forKey: .spare)
        anchor = try container.decodeIfPresent([String: UInt64].self, forKey: .anchor) ?? [:]
        display = try container.decode([UInt64: String].self, forKey: .display)
        created = try container.decode(Set<UInt64>.self, forKey: .created)
        createdUUIDs = try container.decodeIfPresent(Set<String>.self, forKey: .createdUUIDs) ?? []
        dockStartedAt = try container.decodeIfPresent(TimeInterval.self, forKey: .dockStartedAt)
    }

    /// From what a ring without stages kept: each display's home and its one hidden Space.
    public init(home: [String: UInt64], backstage: [String: UInt64], created: Set<UInt64>) {
        self.home = home
        self.backstage = backstage
        self.created = created
        for (key, space) in backstage { display[space] = key }
    }

    /// Whether a Space is one ring keeps windows on or made.
    public func owns(_ space: UInt64) -> Bool {
        created.contains(space) || backstage.values.contains(space)
    }

    /// The workspace whose stage a Space is.
    public func workspace(onStage space: UInt64) -> Int? {
        stage.first { $0.value == space }?.key
    }

    // MARK: What the displays report

    /// Brings the bookkeeping in line with the displays: which Space is home, and which of ring's Spaces are
    /// gone or have changed display. `exists` says whether WindowServer still has a Space that no display
    /// lists: while displays come and go a list can lack a display for a moment, and its Spaces with it.
    public mutating func update(_ displays: [DisplaySpaces], exists: (UInt64) -> Bool) {
        var located: [UInt64: String] = [:]
        for entry in displays {
            for space in entry.userSpaces { located[space] = entry.display }
        }
        // A Space no display lists and WindowServer no longer has is gone. A display that is unplugged takes
        // nothing with it: macOS hands its Spaces to a display that is left, and they are found there. One
        // that is only missing from the lists stays what it was, on the display it was on, until it is listed
        // again.
        var unlisted: Set<UInt64> = []
        for space in created.union(display.keys) where located[space] == nil {
            if exists(space) { unlisted.insert(space) } else { forget(space: space) }
        }
        for space in created where !unlisted.contains(space) { display[space] = located[space] }
        for (key, space) in backstage where !unlisted.contains(space) {
            if located[space] == key { display[space] = key } else { backstage[key] = nil }
        }
        for (key, space) in spare where !unlisted.contains(space) && located[space] != key { spare[key] = nil }
        for (key, space) in anchor where !unlisted.contains(space) && located[space] != key { anchor[key] = nil }

        for entry in displays {
            let own = entry.userSpaces.filter { !owns($0) }
            if own.contains(entry.shown) {
                home[entry.display] = entry.shown
            } else if home[entry.display].map(own.contains) != true {
                home[entry.display] = own.first
            }
        }

        let identified = displays.flatMap(\.spaces).filter { !$0.uuid.isEmpty }
        createdUUIDs.formUnion(identified.filter { created.contains($0.id) }.map(\.uuid))
        if unlisted.isEmpty { createdUUIDs.formIntersection(identified.map(\.uuid)) }
    }

    public mutating func adoptLeftovers(_ displays: [DisplaySpaces]) {
        for entry in displays {
            for space in entry.spaces where createdUUIDs.contains(space.uuid) && space.id != home[entry.display] {
                created.insert(space.id)
                display[space.id] = entry.display
            }
        }
    }

    /// A Space is gone: forget it wherever it was used.
    public mutating func forget(space: UInt64) {
        created.remove(space)
        display[space] = nil
        for (workspace, id) in stage where id == space { stage[workspace] = nil }
        for (key, id) in backstage where id == space { backstage[key] = nil }
        for (key, id) in spare where id == space { spare[key] = nil }
        for (key, id) in anchor where id == space { anchor[key] = nil }
        for (key, id) in home where id == space { home[key] = nil }
    }

    // MARK: Who needs what

    /// Gives every workspace in `needs` a stage on its display where one is to be had without making a Space:
    /// the one it has, or the display's spare. Stages of workspaces that are not in `needs`, or that are on
    /// another display now, are let go. Returns what is still missing; the caller makes those Spaces and hands
    /// them over with `adopt`. With `staged` false no workspace gets a stage, no display an anchor, and only
    /// backstages are asked for.
    public mutating func assign(_ needs: [StageNeed], displays: Set<String>, staged: Bool) -> StageRequests {
        var wanted: [Int: String] = [:]
        if staged {
            for need in needs { wanted[need.workspace] = need.display }
        }
        for (workspace, space) in stage where wanted[workspace] == nil || display[space] != wanted[workspace] {
            stage[workspace] = nil
            // The first one let go on a display is kept ready for the next workspace.
            if let key = display[space], created.contains(space), spare[key] == nil, staged { spare[key] = space }
        }
        var requests = StageRequests()
        if staged {
            for need in needs where stage[need.workspace] == nil {
                if let ready = spare[need.display] {
                    stage[need.workspace] = ready
                    spare[need.display] = nil
                } else {
                    requests.stages.append(need)
                }
            }
            requests.anchors = displays.filter { anchor[$0] == nil }.sorted()
        } else {
            spare = [:]
            anchor = [:]
        }
        requests.backstages = displays.filter { backstage[$0] == nil }.sorted()
        return requests
    }

    public mutating func adopt(created space: UInt64, on key: String, asStageOf workspace: Int) {
        created.insert(space)
        display[space] = key
        stage[workspace] = space
    }

    public mutating func adopt(createdBackstage space: UInt64, on key: String) {
        created.insert(space)
        display[space] = key
        backstage[key] = space
    }

    public mutating func adopt(createdSpare space: UInt64, on key: String) {
        created.insert(space)
        display[space] = key
        spare[key] = space
    }

    public mutating func adopt(createdAnchor space: UInt64, on key: String) {
        created.insert(space)
        display[space] = key
        anchor[key] = space
    }

    /// Uses an existing Space of the display as its backstage, for when one cannot be made: the last user Space
    /// that is not home. False if the display has no such Space.
    public mutating func borrowBackstage(for entry: DisplaySpaces) -> Bool {
        guard let currentHome = home[entry.display],
              let free = entry.userSpaces.last(where: { $0 != currentHome && !created.contains($0) }) else { return false }
        backstage[entry.display] = free
        display[free] = entry.display
        return true
    }

    /// Spaces ring made that have no use any more. The caller removes them and reports each with `forget`.
    public var idle: [UInt64] {
        let used = Set(stage.values).union(backstage.values).union(spare.values).union(anchor.values)
        return created.subtracting(used).sorted()
    }

    /// Displays that have stages and no spare one.
    public var displaysWithoutSpare: [String] {
        Set(stage.values.compactMap { display[$0] }).filter { spare[$0] == nil }.sorted()
    }

    // MARK: Where things go

    /// The Space a window belongs on.
    /// - Parameters:
    ///   - workspace: its workspace's container id, nil for the scratchpad.
    ///   - display: the key of the display its workspace is on; for the scratchpad, any display.
    ///   - shownInWorkspace: it is to be seen whenever its workspace is: not an unselected tab, not covered by
    ///     a fullscreen container.
    ///   - workspaceVisible: its workspace is the one its display shows.
    /// Nil when there is no Space for it: a visible window then stays where it is and a hidden one is hidden
    /// another way.
    public func space(workspace: Int?, display key: String, shownInWorkspace: Bool, workspaceVisible: Bool) -> UInt64? {
        if shownInWorkspace, let workspace {
            if let own = stage[workspace] { return own }
            if workspaceVisible { return home[key] }
        }
        return backstage[key]
    }

    /// What the stages should be doing when the workspaces in `visible` are the ones on screen. With several
    /// visible workspaces on one set of Spaces (displays that share their Spaces), the first one's stage is
    /// the current Space.
    public func directions(visible: [Int], displays: [DisplaySpaces]) -> StageDirections {
        var directions = StageDirections()
        let fullscreen = Set(displays.filter(\.showsFullscreen).map(\.display))
        let visibleStages = visible.compactMap { stage[$0] }.filter { space in
            display[space].map { !fullscreen.contains($0) } ?? false
        }
        directions.on = Set(visibleStages)
        directions.away = Set(stage.values).union(spare.values).subtracting(directions.on)
        for entry in displays where !fullscreen.contains(entry.display) {
            if let front = visibleStages.first(where: { display[$0] == entry.display }) {
                directions.current[entry.display] = front
            } else if owns(entry.shown), let home = home[entry.display] {
                // Nothing of ring's is to be current here: the display goes back to the Dock's Space.
                directions.current[entry.display] = home
            }
        }
        return directions
    }

    /// The Spaces ring made, to remove on the way out.
    public var removable: [UInt64] { created.sorted() }
}

/// A Space that is slid away, and what that does to the frames WindowServer reports.
public enum StageGeometry {
    /// How far a stage is slid to take it off screen: farther than any arrangement of displays reaches.
    public static let away = CGPoint(x: 0, y: 400_000)

    /// The frame a window has for its app, from the frame WindowServer reports. WindowServer reports a window
    /// on a slid Space moved by the slide the other way; a frame that far out can only be that.
    public static func actual(_ reported: CGRect) -> CGRect {
        reported.minY < -away.y / 2 ? reported.offsetBy(dx: away.x, dy: away.y) : reported
    }
}
