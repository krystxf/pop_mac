import Foundation

/// A saved tiling layout, so that Pop Mac can rebuild its trees after a restart.
///
/// Windows are saved by their window number. The number stays the same while
/// the window's app keeps running, so a restart of Pop Mac finds every window
/// again. Windows that are gone by then drop out, and their neighbors fill the space.
public struct SavedLayout: Codable, Equatable {
    public var trees: [SavedTree]
    /// The names and colors of stack tabs. Layouts from older versions have none.
    public var tabs: [TabLabel]?
    /// The bundle identifiers of apps that use native tabs. Layouts from older versions have none.
    public var tabbedApps: [String]?
    /// The smallest sizes that windows took. Layouts from older versions have none.
    public var minimums: [SavedMinimum]?

    public init(trees: [SavedTree], tabs: [TabLabel]? = nil, tabbedApps: [String]? = nil, minimums: [SavedMinimum]? = nil) {
        self.trees = trees
        self.tabs = tabs
        self.tabbedApps = tabbedApps
        self.minimums = minimums
    }

    public static var defaultURL: URL {
        Settings.defaultURL.deletingLastPathComponent().appendingPathComponent("layout.json")
    }

    public static func load(from url: URL = defaultURL) -> SavedLayout? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SavedLayout.self, from: data)
    }

    public func save(to url: URL = defaultURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

/// The smallest size that a window took. A side of zero has no known minimum.
public struct SavedMinimum: Codable, Equatable {
    public var window: WindowID
    public var size: Size
    /// The bundle identifier of the window's app, or its name if it has none. After a restart of the Mac, another app's
    /// window can have the same number. A minimum without an app is not used.
    public var app: String?

    public init(window: WindowID, size: Size, app: String?) {
        self.window = window
        self.size = size
        self.app = app
    }
}

/// The name and color that the user gave to a window's stack tab.
public struct TabLabel: Codable, Equatable {
    public var window: WindowID
    /// Shown instead of the window's title. Nil shows the title.
    public var name: String?
    public var color: TabColor?

    public init(window: WindowID, name: String? = nil, color: TabColor? = nil) {
        self.window = window
        self.name = name
        self.color = color
    }

    /// True if the label changes nothing, so it need not be kept.
    public var isEmpty: Bool { name == nil && color == nil }

    private enum CodingKeys: String, CodingKey { case window, name, color }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        window = try container.decode(WindowID.self, forKey: .window)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        // A color that this version does not know drops out, instead of the whole layout.
        color = try? container.decodeIfPresent(TabColor.self, forKey: .color)
    }
}

/// The pastel colors a stack tab can have.
public enum TabColor: String, Codable, CaseIterable {
    case red, orange, yellow, green, teal, blue, purple, pink

    /// The pastel colors of earlier versions, by the color that replaced them.
    private static let legacy: [String: TabColor] = [
        "rose": .red, "peach": .orange, "butter": .yellow, "mint": .green,
        "aqua": .teal, "sky": .blue, "lavender": .purple, "lilac": .pink,
    ]

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let color = TabColor(rawValue: raw) ?? Self.legacy[raw] else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown tab color \(raw)"))
        }
        self = color
    }
}

/// The tree of one display on one Space.
public struct SavedTree: Codable, Equatable {
    public var monitor: MonitorID
    public var space: SpaceID
    public var root: SavedFork

    public var key: WorkspaceKey { WorkspaceKey(monitor: monitor, space: space) }

    /// Every window of the tree.
    public var windows: [WindowID] {
        func windows(_ node: SavedNode) -> [WindowID] {
            switch node {
            case let .window(window): [window]
            case let .stack(windows, _): windows
            case let .fork(fork): windows(fork.left) + (fork.right.map(windows) ?? [])
            }
        }
        return windows(.fork(root))
    }

    /// True if both trees hold the same windows in the same places: the same forks, orientations
    /// and stacks, and the same splits. The selected tab of a stack does not count.
    ///
    /// Splits may differ by the rounding to whole points, and no more: a split that the user
    /// moved by a little is a change too.
    public static func sameLayout(_ a: SavedTree?, _ b: SavedTree?) -> Bool {
        func same(_ a: SavedNode, _ b: SavedNode) -> Bool {
            switch (a, b) {
            case let (.window(a), .window(b)): a == b
            case let (.stack(a, _), .stack(b, _)): a == b
            case let (.fork(a), .fork(b)): same(a, b)
            default: false
            }
        }
        func same(_ a: SavedFork, _ b: SavedFork) -> Bool {
            guard a.orientation == b.orientation, same(a.left, b.left) else { return false }
            switch (a.right, b.right) {
            case (nil, nil): return true
            case let (right?, other?): return abs(a.ratio - b.ratio) <= 0.002 && same(right, other)
            default: return false
            }
        }
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return a.key == b.key && same(a.root, b.root)
        default: return false
        }
    }
}

/// A tree as it was before windows left it, and as it was right after.
public struct LeftTree {
    public var before: SavedTree
    /// Nil if the tree went with its last window.
    public var after: SavedTree?

    public init(before: SavedTree, after: SavedTree?) {
        self.before = before
        self.after = after
    }
}

public struct SavedFork: Codable, Equatable {
    public var orientation: Orientation
    /// The share of the fork's length that the left branch takes.
    public var ratio: Double
    public var left: SavedNode
    public var right: SavedNode?
}

public indirect enum SavedNode: Codable, Equatable {
    case window(WindowID)
    case stack(windows: [WindowID], active: WindowID)
    case fork(SavedFork)
}

extension Forest {
    /// Every tree, in a form that can be saved.
    public func snapshot() -> SavedLayout {
        func save(_ fork: Fork) -> SavedFork {
            let ratio = fork.length > 0 ? fork.lengthLeft / fork.length : 0.5
            return SavedFork(orientation: fork.orientation, ratio: ratio, left: save(fork.left), right: fork.right.map(save))
        }
        func save(_ node: Node) -> SavedNode {
            switch node {
            case let .window(window): .window(window)
            case let .stack(stack): .stack(windows: stack.entities, active: stack.active)
            case let .fork(fork): .fork(save(fork))
            }
        }
        let trees = toplevels.map { key, fork in SavedTree(monitor: key.monitor, space: key.space, root: save(fork)) }
        return SavedLayout(trees: trees.sorted { ($0.monitor, $0.space) < ($1.monitor, $1.space) })
    }

    /// Forgets a tree, without a word to anyone that its windows left it.
    func removeTree(_ top: Fork) {
        for window in windows(in: top) { takeAttached(window) }
        var pending = [top]
        while let fork = pending.popLast() {
            if case let .fork(child) = fork.left { pending.append(child) }
            if let right = fork.right, case let .fork(child) = right { pending.append(child) }
            deleteFork(fork)
        }
    }

    /// Rebuilds a saved tree in `area`, with only the windows that `keep` accepts.
    ///
    /// A fork that lost one branch becomes its other branch, and a stack of one becomes a window.
    /// `reuse` can name a stack that holds some of a saved stack's windows already. It is used again,
    /// with its selected tab, so whatever follows that stack, as its tab bar, stays with it.
    /// Returns the new top-level fork, or nil if no window is left or the workspace has a tree already.
    func rebuild(
        _ tree: SavedTree,
        area: Rect,
        keep: (WindowID) -> Bool,
        reuse: ([WindowID]) -> StackNode? = { _ in nil }
    ) -> Fork? {
        let key = tree.key
        guard findToplevel(key) == nil else { return nil }

        func usable(_ window: WindowID) -> Bool {
            keep(window) && attached[window] == nil
        }

        func build(_ node: SavedNode, area: Rect) -> Node? {
            switch node {
            case let .window(window):
                return usable(window) ? .window(window) : nil
            case let .stack(windows, active):
                let kept = windows.filter(usable)
                guard let first = kept.first else { return nil }
                // A stack that is there already stays a stack, also with one window left.
                if let stack = reuse(kept) {
                    stack.entities = kept
                    if !kept.contains(stack.active) { stack.active = kept.contains(active) ? active : first }
                    return .stack(stack)
                }
                guard kept.count > 1 else { return .window(first) }
                let stack = createStack(window: first)
                stack.entities = kept
                stack.active = kept.contains(active) ? active : first
                return .stack(stack)
            case let .fork(saved):
                let ratio = saved.ratio.isFinite && saved.ratio > 0 && saved.ratio < 1 ? saved.ratio : 0.5
                let horizontal = saved.orientation == .horizontal
                let split = ((horizontal ? area.width : area.height) * ratio).rounded()
                let leftArea = horizontal ? Rect(area.x, area.y, split, area.height) : Rect(area.x, area.y, area.width, split)
                let rightArea = horizontal
                    ? Rect(area.x + split, area.y, area.width - split, area.height)
                    : Rect(area.x, area.y + split, area.width, area.height - split)

                let left = build(saved.left, area: leftArea)
                let right = saved.right.flatMap { build($0, area: rightArea) }
                guard let left, let right else { return left ?? right }

                let fork = createFork(left: left, right: right, area: area, workspace: key)
                fork.orientation = saved.orientation
                fork.lengthLeft = split
                fork.prevRatio = ratio
                return .fork(fork)
            }
        }

        guard let node = build(.fork(tree.root), area: area) else { return nil }
        let root: Fork = if case let .fork(fork) = node {
            fork
        } else {
            createFork(left: node, right: nil, area: area, workspace: key)
        }
        setToplevel(root)
        return root
    }
}
