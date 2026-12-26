import Foundation

/// Describes how a window should be placed when it attaches to a fork.
public enum MoveBy {
    /// Placement chosen by where the cursor is relative to the target.
    case cursor(orientation: Orientation, swap: Bool)
    /// Placement chosen by where the window was before the keyboard move.
    case keyboard(src: Rect)
    /// Default placement: the new window goes on the right branch.
    case auto
}

/// A collection of forks separated into trees.
///
/// Each display on each workspace has its own tree. A tree starts at a
/// top-level fork, and branches into nested sub-forks. Each fork holds two
/// nodes and an orientation. Forks are created and removed as windows attach
/// and detach.
public final class Forest {
    /// The top-level fork of each workspace on each display.
    public private(set) var toplevels: [WorkspaceKey: Fork] = [:]

    /// The fork that each tiled window is attached to.
    public private(set) var attached: [WindowID: Fork] = [:]

    /// Window positions that were calculated, but not yet applied.
    public var requested: [(WindowID, Rect)] = []

    /// The tile that each window was last measured into.
    public private(set) var tileRects: [WindowID: Rect] = [:]

    public var gapInner: Double = 8
    /// The height of the tab bar above a stack.
    public var tabHeight: Double = 24

    /// Set while the user resizes a window, so that forks remember their ratio.
    public var manuallyMoved = false

    /// Called when a window becomes attached to the tree.
    public var onAttach: ((WindowID) -> Void)?

    /// Called when a window is detached from the tree.
    public var onDetach: ((WindowID) -> Void)?

    /// The smallest size that a window accepts, if known.
    public var minimumSize: ((WindowID) -> Size?)?

    /// The largest length that a window takes along an axis, at a depth across it, if known.
    public var maximumLength: ((WindowID, _ horizontal: Bool, _ depth: Double) -> Double?)?

    private var nextID = 1

    public init() {}

    // MARK: - Bookkeeping

    /// Records the fork as the owner of the node's contents.
    func adopt(_ node: Node, into fork: Fork) {
        switch node {
        case let .fork(child):
            child.parent = fork
        case let .window(window):
            setAttached(window, fork)
        case let .stack(stack):
            for window in stack.entities { setAttached(window, fork) }
        }
    }

    func setAttached(_ window: WindowID, _ fork: Fork) {
        let isNew = attached[window] == nil
        attached[window] = fork
        if isNew { onAttach?(window) }
    }

    /// Removes the window's attachment record, and returns its previous fork.
    @discardableResult
    public func takeAttached(_ window: WindowID) -> Fork? {
        tileRects.removeValue(forKey: window)
        return attached.removeValue(forKey: window)
    }

    func record(_ window: WindowID, _ rect: Rect) {
        tileRects[window] = rect
        if let idx = requested.firstIndex(where: { $0.0 == window }) {
            requested[idx].1 = rect
        } else {
            requested.append((window, rect))
        }
    }

    private func newID() -> Int {
        defer { nextID += 1 }
        return nextID
    }

    // MARK: - Fork creation

    @discardableResult
    public func createFork(left: Node, right: Node?, area: Rect, workspace: WorkspaceKey) -> Fork {
        let orientation: Orientation = area.width > area.height ? .horizontal : .vertical
        return Fork(id: newID(), forest: self, left: left, right: right, area: area, workspace: workspace, orientation: orientation)
    }

    public func createToplevel(window: WindowID, area: Rect, workspace: WorkspaceKey) -> Fork {
        let fork = createFork(left: .window(window), right: nil, area: area, workspace: workspace)
        fork.isToplevel = true
        toplevels[workspace] = fork
        return fork
    }

    public func createStack(window: WindowID) -> StackNode {
        StackNode(id: newID(), window: window)
    }

    /// Makes a fork the top-level fork of its workspace.
    func setToplevel(_ fork: Fork) {
        fork.isToplevel = true
        toplevels[fork.workspace] = fork
    }

    func deleteFork(_ fork: Fork) {
        fork.isDeleted = true
        if fork.isToplevel, toplevels[fork.workspace] === fork {
            toplevels.removeValue(forKey: fork.workspace)
        }
    }

    public func findToplevel(_ key: WorkspaceKey) -> Fork? {
        toplevels[key]
    }

    /// The top-level fork that a fork belongs to.
    public func toplevel(of fork: Fork) -> Fork {
        var current = fork
        while let parent = current.parent { current = parent }
        return current
    }

    // MARK: - Traversal

    /// Walks the tree below a fork, and yields every node.
    public func iter(_ fork: Fork) -> [Node] {
        var nodes: [Node] = []
        var pending: [Fork] = [fork]
        while let current = pending.popLast() {
            if case let .fork(f) = current.left { pending.append(f) }
            nodes.append(current.left)
            if let right = current.right {
                if case let .fork(f) = right { pending.append(f) }
                nodes.append(right)
            }
        }
        return nodes
    }

    /// Every window in the tree below a fork, including stacked windows.
    public func windows(in fork: Fork) -> [WindowID] {
        iter(fork).flatMap { node -> [WindowID] in
            switch node {
            case let .window(w): [w]
            case let .stack(s): s.entities
            case .fork: []
            }
        }
    }

    /// Every stack in the forest.
    public func allStacks() -> [StackNode] {
        toplevels.values.flatMap { iter($0).compactMap(\.stack) }
    }

    /// Finds the largest tilable window below a fork.
    public func largestWindow(in fork: Fork, rect: (WindowID) -> Rect?) -> WindowID? {
        var largest: WindowID?
        var largestSize = 0.0

        func compare(_ window: WindowID) {
            if let r = rect(window), r.area > largestSize {
                largestSize = r.area
                largest = window
            }
        }

        for window in windows(in: fork) {
            compare(window)
        }
        return largest
    }

    // MARK: - Measurement

    /// The smallest length that a node needs along one axis.
    ///
    /// Forks along the same axis add up their branches and the gap between them.
    /// Forks across the axis need as much as their larger branch.
    func minimumLength(of node: Node, horizontal: Bool) -> Double {
        switch node {
        case let .window(window):
            guard let size = minimumSize?(window) else { return 0 }
            return horizontal ? size.width : size.height
        case let .stack(stack):
            // Every window must fit, below the tab bar.
            let length = stack.entities.map { minimumLength(of: .window($0), horizontal: horizontal) }.max() ?? 0
            return length > 0 && !horizontal ? length + tabHeight : length
        case let .fork(fork):
            let left = minimumLength(of: fork.left, horizontal: horizontal)
            guard let right = fork.right else { return left }
            let rightLength = minimumLength(of: right, horizontal: horizontal)
            if fork.isHorizontal == horizontal {
                return left + rightLength + (left > 0 || rightLength > 0 ? gapInner : 0)
            }
            return max(left, rightLength)
        }
    }

    /// The largest length that a node takes along an axis, at `depth` across the axis.
    ///
    /// A node that can grow without a limit returns infinity.
    func maximumLength(of node: Node, horizontal: Bool, depth: Double) -> Double {
        switch node {
        case let .window(window):
            return maximumLength?(window, horizontal, depth) ?? .infinity
        case let .stack(stack):
            // The stacked windows share the tile below the tab bar. The largest of them fills it.
            let windowDepth = horizontal ? depth - tabHeight : depth
            let length = stack.entities.map { maximumLength(of: .window($0), horizontal: horizontal, depth: windowDepth) }.max() ?? .infinity
            return horizontal ? length : length + tabHeight
        case let .fork(fork):
            guard let right = fork.right else { return maximumLength(of: fork.left, horizontal: horizontal, depth: depth) }
            // Across the axis, the branches share the depth, and their parts of it are not known yet.
            guard fork.isHorizontal == horizontal else { return .infinity }
            return maximumLength(of: fork.left, horizontal: horizontal, depth: depth)
                + maximumLength(of: right, horizontal: horizontal, depth: depth) + gapInner
        }
    }

    public func measure(_ fork: Fork, area: Rect) {
        fork.measure(self, area: area)
    }

    // MARK: - Attaching

    /// Attaches a window to a fork, on the left or the right branch.
    ///
    /// Used to restore a window to its previous place after it was minimized.
    public func attachFork(_ fork: Fork, window: WindowID, isLeft: Bool) {
        let node = Node.window(window)
        if isLeft {
            if let right = fork.right {
                let child = createFork(left: fork.left, right: right, area: fork.areaOfRight(), workspace: fork.workspace)
                fork.right = .fork(child)
            } else {
                fork.right = fork.left
            }
            fork.left = node
        } else {
            if let right = fork.right {
                let child = createFork(left: fork.left, right: right, area: fork.areaOfLeft(), workspace: fork.workspace)
                fork.left = .fork(child)
            }
            fork.right = node
        }
    }

    /// Adds a window to a stack, and makes it the active window.
    public func attachStack(_ stack: StackNode, fork: Fork, window: WindowID, atEnd: Bool) {
        if atEnd {
            stack.entities.append(window)
        } else {
            stack.entities.insert(window, at: 0)
        }
        stack.active = window
        setAttached(window, fork)
    }

    /// Attaches a new window to the fork that `onto` is attached to.
    ///
    /// A window that attaches onto a stacked window joins the stack.
    /// Returns the fork that must be re-tiled.
    public func attachWindow(onto: WindowID, new: WindowID, placeBy: MoveBy, stackAtEnd: Bool = true) -> Fork? {
        guard let fork = attached[onto] else { return nil }

        func halves(_ fork: Fork) -> (Rect, Rect) {
            let a = fork.area
            return fork.isHorizontal
                ? (Rect(a.x, a.y, a.width / 2, a.height), Rect(a.x + a.width / 2, a.y, a.width / 2, a.height))
                : (Rect(a.x, a.y, a.width, a.height / 2), Rect(a.x, a.y + a.height / 2, a.width, a.height / 2))
        }

        // Place a window in a fork based on where the window was originally located.
        func placeByKeyboard(_ fork: Fork, _ src: Rect) {
            let (left, right) = halves(fork)
            let from = src.center
            if Geom.shortestSide(from, left) < Geom.shortestSide(from, right) {
                fork.swapBranches()
            }
        }

        func place(_ fork: Fork) {
            switch placeBy {
            case let .cursor(orientation, swap):
                fork.setOrientation(orientation)
                if swap { fork.swapBranches() }
            case let .keyboard(src):
                placeByKeyboard(fork, src)
            case .auto:
                break
            }
        }

        let rightNode = Node.window(new)

        if fork.left.isWindow(onto) {
            if fork.right != nil {
                let child = createFork(left: fork.left, right: rightNode, area: fork.areaOfLeft(), workspace: fork.workspace)
                fork.left = .fork(child)
                place(child)
            } else {
                fork.right = rightNode
                fork.setRatio(fork.length / 2)
                if case let .keyboard(src) = placeBy { placeByKeyboard(fork, src) }
            }
            return fork
        } else if let right = fork.right, right.isWindow(onto) {
            let child = createFork(left: right, right: rightNode, area: fork.areaOfRight(), workspace: fork.workspace)
            fork.right = .fork(child)
            place(child)
            return fork
        } else if let stack = fork.stack(holding: onto) {
            attachStack(stack, fork: fork, window: new, atEnd: stackAtEnd)
            return fork
        }

        return nil
    }

    // MARK: - Detaching

    /// Detaches a window from a fork, and re-arranges the tree as necessary.
    ///
    /// Returns the fork that must be re-tiled.
    public func detach(_ fork: Fork, window: WindowID) -> Fork? {
        var reflow: Fork?
        let parent = fork.parent

        let inLeft = fork.left.holds(window)
        let inRight = fork.right?.holds(window) == true

        // A stack that keeps other windows stays in the tree, and a single window left
        // in it becomes a plain window. A stack of one leaves like a window.
        if let stack = (inLeft ? fork.left : inRight ? fork.right : nil)?.stack {
            stack.entities.removeAll { $0 == window }
            if let last = stack.entities.first {
                stack.autoActivate()
                if stack.entities.count == 1 {
                    if inLeft { fork.left = .window(last) } else { fork.right = .window(last) }
                }
                onDetach?(window)
                return fork
            }
        }

        if inLeft {
            if let parent, let right = fork.right {
                reflow = reassignChildToParent(child: fork, parent: parent, branch: right)
            } else if let right = fork.right {
                reflow = fork
                if case let .fork(child) = right {
                    reassignChildrenToParent(fork, child: child)
                } else {
                    fork.left = right
                    fork.right = nil
                }
            } else {
                deleteFork(fork)
            }
        } else if inRight {
            if let parent {
                reflow = reassignChildToParent(child: fork, parent: parent, branch: fork.left)
            } else {
                reflow = fork
                if case let .fork(child) = fork.left {
                    reassignChildrenToParent(fork, child: child)
                } else {
                    fork.right = nil
                }
            }
        }

        onDetach?(window)
        // A fork that still splits keeps its orientation, so the windows stay where they are.
        // A fork with one window left splits along its longer side when the next window comes.
        if let reflow, reflow.right == nil {
            reflow.rebalanceOrientation()
        }

        return reflow
    }

    /// Replaces the child fork in its parent with `branch`.
    private func reassignChildToParent(child: Fork, parent: Fork, branch: Node) -> Fork {
        if parent.left.isFork(child) {
            parent.left = branch
        } else {
            parent.right = branch
        }
        deleteFork(child)
        return parent
    }

    /// Moves the children of `child` into `fork`, with the child's orientation and split.
    private func reassignChildrenToParent(_ fork: Fork, child: Fork) {
        let ratio = child.lengthLeft / child.length
        fork.left = child.left
        fork.right = child.right
        fork.orientation = child.orientation
        if ratio.isFinite, ratio > 0 {
            fork.lengthLeft = (ratio * fork.length).rounded()
        }
        deleteFork(child)
    }

    // MARK: - Debugging

    public func debugDescription(rect: (WindowID) -> Rect?) -> String {
        var out = ""
        for (key, fork) in toplevels {
            out += "Workspace \(key):\n" + describe(fork, scope: 1, rect: rect) + "\n"
        }
        return out
    }

    private func describe(_ fork: Fork, scope: Int, rect: (WindowID) -> Rect?) -> String {
        let pad = String(repeating: "  ", count: scope)
        var out = "Fork(\(fork.id)) \(fork.orientation) \(fork.area) {\n"
        out += pad + "  left: " + describe(fork.left, scope: scope + 1, rect: rect) + "\n"
        if let right = fork.right {
            out += pad + "  right: " + describe(right, scope: scope + 1, rect: rect) + "\n"
        }
        return out + pad + "}"
    }

    private func describe(_ node: Node, scope: Int, rect: (WindowID) -> Rect?) -> String {
        switch node {
        case let .fork(f): describe(f, scope: scope, rect: rect)
        case let .window(w): "Window(\(w)) \(rect(w).map { "\($0)" } ?? "?")"
        case let .stack(s): "Stack(\(s.entities.map(String.init).joined(separator: ", "))) active \(s.active)"
        }
    }
}
