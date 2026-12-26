import Foundation
@testable import PopCore
import Testing

/// A fake world where windows move instantly to their requested rectangles.
final class FakeEnv: TilingEnvironment {
    var gapOuter: Double = 0
    var smartGaps = false
    var screens: [MonitorID: Rect] = [1: Rect(0, 0, 1600, 1000)]
    var rects: [WindowID: Rect] = [:]
    var keys: [WindowID: WorkspaceKey] = [:]
    var focusHistory: [WindowID] = []
    var minimums: [WindowID: Size] = [:]

    func workArea(_ monitor: MonitorID) -> Rect? { screens[monitor] }
    func windowRect(_ window: WindowID) -> Rect? { rects[window] }
    func workspaceKey(of window: WindowID) -> WorkspaceKey? { keys[window] }
    func previouslyFocused(excluding window: WindowID) -> WindowID? {
        focusHistory.last { $0 != window }
    }
    func isTilable(_ window: WindowID) -> Bool { rects[window] != nil }
    func isMinimized(_ window: WindowID) -> Bool { false }
    func windows(at point: Point, key: WorkspaceKey) -> [WindowID] {
        rects.filter { $0.value.contains(point) && keys[$0.key] == key }.map(\.key)
    }
    func minimumSize(_ window: WindowID) -> Size? { minimums[window] }
    var stacks: [StackNode] = []
    func updateStacks(_ stacks: [StackNode]) { self.stacks = stacks }
    var moved: [WindowID] = []
    func applyLayout(_ moves: [(WindowID, Rect)]) {
        for (w, r) in moves {
            rects[w] = r
            moved.append(w)
        }
    }

    let key = WorkspaceKey(monitor: 1, space: 1)

    /// Adds a window and tiles it onto the previously focused window.
    func open(_ tiler: AutoTiler, _ id: WindowID) {
        rects[id] = Rect(100, 100, 400, 300)
        keys[id] = key
        tiler.autoTile(id)
        focusHistory.append(id)
    }
}

struct AutoTilerTests {
    let env = FakeEnv()
    let tiler: AutoTiler

    init() {
        tiler = AutoTiler(env: env, gapInner: 0)
    }

    @Test func singleWindowFillsScreen() {
        env.open(tiler, 1)
        #expect(env.rects[1] == Rect(0, 0, 1600, 1000))
    }

    @Test func secondWindowSplitsHorizontally() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        #expect(env.rects[1] == Rect(0, 0, 800, 1000))
        #expect(env.rects[2] == Rect(800, 0, 800, 1000))
    }

    @Test func thirdWindowSplitsFocusedVertically() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        env.open(tiler, 3)
        #expect(env.rects[1] == Rect(0, 0, 800, 1000))
        #expect(env.rects[2] == Rect(800, 0, 800, 500))
        #expect(env.rects[3] == Rect(800, 500, 800, 500))
    }

    @Test func gapsAreApplied() {
        env.gapOuter = 10
        tiler.forest.gapInner = 10
        env.open(tiler, 1)
        env.open(tiler, 2)
        #expect(env.rects[1] == Rect(10, 10, 785, 980))
        #expect(env.rects[2] == Rect(805, 10, 785, 980))
    }

    @Test func smartGapsHideOuterGapForSingleWindow() {
        env.gapOuter = 10
        env.smartGaps = true
        env.open(tiler, 1)
        #expect(env.rects[1] == Rect(0, 0, 1600, 1000))
        env.open(tiler, 2)
        #expect(env.rects[1]?.x == 10)
        tiler.detachWindow(2)
        #expect(env.rects[1] == Rect(0, 0, 1600, 1000))
    }

    @Test func detachRestoresSiblingToFullArea() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        env.open(tiler, 3)
        tiler.detachWindow(3)
        #expect(env.rects[2] == Rect(800, 0, 800, 1000))
        tiler.detachWindow(1)
        #expect(env.rects[2] == Rect(0, 0, 1600, 1000))
        tiler.detachWindow(2)
        #expect(tiler.forest.toplevels.isEmpty)
        #expect(tiler.attached.isEmpty)
    }

    @Test func closingAWindowKeepsTheParentOrientation() {
        // 1 and 3 side by side above 2.
        env.open(tiler, 1)
        env.open(tiler, 2)
        tiler.toggleOrientation(2)
        env.focusHistory.append(1)
        env.open(tiler, 3)
        #expect(env.rects[1] == Rect(0, 0, 800, 500))
        #expect(env.rects[3] == Rect(800, 0, 800, 500))
        tiler.detachWindow(3)
        #expect(env.rects[1] == Rect(0, 0, 1600, 500))
        #expect(env.rects[2] == Rect(0, 500, 1600, 500))
    }

    @Test func closingAWindowKeepsTheSiblingForkOrientation() {
        // 1 above 3, beside 2.
        env.open(tiler, 1)
        env.open(tiler, 2)
        env.focusHistory.append(1)
        env.open(tiler, 3)
        #expect(env.rects[1] == Rect(0, 0, 800, 500))
        #expect(env.rects[3] == Rect(0, 500, 800, 500))
        tiler.detachWindow(2)
        #expect(env.rects[1] == Rect(0, 0, 1600, 500))
        #expect(env.rects[3] == Rect(0, 500, 1600, 500))
    }

    @Test func batchMovesEachWindowOnce() {
        func tileFour(_ env: FakeEnv, _ tiler: AutoTiler, batched: Bool) {
            for id: WindowID in 1 ... 4 {
                env.rects[id] = Rect(100, 100, 400, 300)
                env.keys[id] = env.key
            }
            let tileAll = {
                for id: WindowID in 1 ... 4 {
                    tiler.autoTile(id, ignoreFocus: true)
                }
            }
            batched ? tiler.batch(tileAll) : tileAll()
        }
        let oneByOne = FakeEnv()
        let oneByOneTiler = AutoTiler(env: oneByOne, gapInner: 0)
        tileFour(oneByOne, oneByOneTiler, batched: false)
        tileFour(env, tiler, batched: true)

        #expect(env.moved.sorted() == [1, 2, 3, 4])
        #expect(oneByOne.moved.count > 4)
        // The same layout as tiling the windows one by one.
        #expect(env.rects == oneByOne.rects)
    }

    @Test func toggleOrientationSplitsVertically() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        tiler.toggleOrientation(2)
        #expect(env.rects[1] == Rect(0, 0, 1600, 500))
        #expect(env.rects[2] == Rect(0, 500, 1600, 500))
        // The second toggle also swaps the branches.
        tiler.toggleOrientation(2)
        #expect(env.rects[2] == Rect(0, 0, 800, 1000))
    }

    @Test func swapExchangesPositions() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        env.open(tiler, 3)
        let r1 = env.rects[1], r3 = env.rects[3]
        tiler.attachSwap(1, 3)
        #expect(env.rects[1] == r3)
        #expect(env.rects[3] == r1)
    }

    @Test func moveOntoSiblingSwapsBranches() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        tiler.moveAuto(2, to: .window(1))
        #expect(env.rects[2] == Rect(0, 0, 800, 1000))
        #expect(env.rects[1] == Rect(800, 0, 800, 1000))
    }

    @Test func keyboardResizeGrowsWidth() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        tiler.resizeAuto(1, direction: .right)
        #expect(env.rects[1]!.width > 800)
        #expect(env.rects[2]!.x > 800)
    }

    @Test func mouseResizeMovesSplit() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        let original = env.rects[1]!
        tiler.resizeByMouse(1, from: original, to: Rect(0, 0, 1000, 1000))
        #expect(env.rects[1]!.width == 1000)
        #expect(env.rects[2]!.x == 1000)
    }

    @Test func smallMouseResizeIsKept() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        let original = env.rects[1]!
        tiler.resizeByMouse(1, from: original, to: Rect(0, 0, 810, 1000))
        #expect(env.rects[1]!.width == 810)
    }

    @Test func cornerResizeMovesTwoSplits() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        env.open(tiler, 3)
        // Window 3 is bottom right. Drag its top-left corner up and left.
        let original = env.rects[3]!
        #expect(original == Rect(800, 500, 800, 500))
        tiler.resizeByMouse(3, from: original, to: Rect(700, 400, 900, 600))
        #expect(env.rects[3] == Rect(700, 400, 900, 600))
        #expect(env.rects[1]!.width == 700)
        #expect(env.rects[2] == Rect(700, 0, 900, 400))
    }

    @Test func resizeAtScreenEdgeSnapsBack() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        let original = env.rects[1]!
        // The left edge of window 1 is the screen edge; it has no split.
        env.rects[1] = Rect(100, 0, 700, 1000)
        tiler.resizeByMouse(1, from: original, to: Rect(100, 0, 700, 1000))
        #expect(env.rects[1] == original)
    }

    @Test func keyboardResizeAtRightEdgeMovesLeftEdge() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        // Window 2 touches the right screen edge, so growing moves its left edge.
        tiler.resizeAuto(2, direction: .right)
        #expect(env.rects[2] == Rect(736, 0, 864, 1000))
        tiler.resizeAuto(2, direction: .left)
        #expect(env.rects[2] == Rect(800, 0, 800, 1000))
    }

    @Test func dropOnLeftEdgePlacesWindowLeft() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        env.open(tiler, 3)
        // Drag window 1 to the left edge of window 3. Window 2 stays above window 3.
        tiler.onDrop(1, cursor: Point(810, 750), key: env.key)
        #expect(env.rects[2] == Rect(0, 0, 1600, 500))
        #expect(env.rects[1] == Rect(0, 500, 800, 500))
        #expect(env.rects[3] == Rect(800, 500, 800, 500))
    }

    @Test func dropOnCenterSwaps() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        env.open(tiler, 3)
        let r1 = env.rects[1], r3 = env.rects[3]
        // Drag window 1 onto the middle of window 3.
        tiler.onDrop(1, cursor: r3!.center, key: env.key)
        #expect(env.rects[1] == r3)
        #expect(env.rects[3] == r1)
    }

    @Test func dropOnCenterWithStackStacks() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        env.open(tiler, 3)
        // Drag window 1 onto the middle of window 3, with the stack modifiers held.
        tiler.onDrop(1, cursor: env.rects[3]!.center, key: env.key, stack: true)
        #expect(env.stacks.map(\.entities) == [[3, 1]])
        #expect(env.stacks.first?.active == 1)
        #expect(env.rects[2] == Rect(0, 0, 1600, 500))
        #expect(env.rects[1] == Rect(0, 524, 1600, 476))
        #expect(env.rects[3] == env.rects[1])
    }

    @Test func dropPreviewShowsStackOrSwap() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        let center = env.rects[2]!.center
        #expect(tiler.dropPreview(1, cursor: center, key: env.key) == .init(area: Rect(800, 0, 800, 1000), action: .swap))
        #expect(tiler.dropPreview(1, cursor: center, key: env.key, stack: true)?.action == .stack)
        // A drop near an edge splits the tile, so it neither swaps nor stacks.
        #expect(tiler.dropPreview(1, cursor: Point(810, 500), key: env.key)?.action == .move)
    }

    @Test func stackingSharesOneTile() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        tiler.toggleStacking(2)
        #expect(env.stacks.count == 1)
        // A new window joins the stack of the focused window.
        env.open(tiler, 3)
        #expect(env.stacks.first?.entities == [2, 3])
        #expect(env.rects[3] == Rect(800, 24, 800, 976))
        #expect(env.rects[2] == env.rects[3])

        // Window 2 is alone then, so it leaves its stack too.
        tiler.moveFromStack(3, direction: .down)
        #expect(env.stacks.isEmpty)
        #expect(env.rects[2] == Rect(800, 0, 800, 500))
        #expect(env.rects[3] == Rect(800, 500, 800, 500))
    }

    @Test func moveWithinStackReordersTabs() {
        env.open(tiler, 1)
        tiler.toggleStacking(1)
        env.open(tiler, 2)
        env.open(tiler, 3)
        tiler.moveFromStack(3, direction: .left)
        #expect(env.stacks.first?.entities == [1, 3, 2])
        #expect(env.stacks.first?.active == 3)
    }

    @Test func moveInStackPlacesTabAtIndex() {
        env.open(tiler, 1)
        tiler.toggleStacking(1)
        env.open(tiler, 2)
        env.open(tiler, 3)
        tiler.moveInStack(1, to: 2)
        #expect(env.stacks.first?.entities == [2, 3, 1])
        #expect(env.stacks.first?.active == 1)
        // An index past either end puts the tab at that end.
        tiler.moveInStack(3, to: -1)
        #expect(env.stacks.first?.entities == [3, 2, 1])
        tiler.moveInStack(3, to: 9)
        #expect(env.stacks.first?.entities == [2, 1, 3])
    }

    @Test func toggleStackingSplitsStack() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        tiler.toggleStacking(2)
        env.open(tiler, 3)
        tiler.toggleStacking(3)
        #expect(env.stacks.isEmpty)
        #expect(env.rects[1] == Rect(0, 0, 800, 1000))
        #expect(env.rects[2] == Rect(800, 0, 800, 500))
        #expect(env.rects[3] == Rect(800, 500, 800, 500))
    }

    @Test func closingStackedWindowUnstacksTheLastOne() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        tiler.toggleStacking(2)
        env.open(tiler, 3)
        env.open(tiler, 4)
        tiler.detachWindow(4)
        #expect(env.stacks.first?.entities == [2, 3])
        tiler.detachWindow(3)
        #expect(env.stacks.isEmpty)
        #expect(env.rects[1] == Rect(0, 0, 800, 1000))
        #expect(env.rects[2] == Rect(800, 0, 800, 1000))
    }

    @Test func draggingOutOfStackOfTwoUnstacks() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        tiler.toggleStacking(2)
        env.open(tiler, 3)
        // Drop window 3 on the bottom edge of its own stack.
        tiler.onDrop(3, cursor: Point(1200, 990), key: env.key)
        #expect(env.stacks.isEmpty)
        #expect(env.rects[2] == Rect(800, 0, 800, 500))
        #expect(env.rects[3] == Rect(800, 500, 800, 500))
    }

    @Test func swapMovesWindowIntoStack() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        tiler.toggleStacking(2)
        env.open(tiler, 3)
        tiler.attachSwap(1, 3)
        #expect(env.stacks.first?.entities == [2, 1])
        #expect(env.rects[3] == Rect(0, 0, 800, 1000))
        #expect(env.rects[1] == Rect(800, 24, 800, 976))
    }

    @Test func minimizedWindowReturnsToStack() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        tiler.toggleStacking(2)
        env.open(tiler, 3)
        let attachment = tiler.attachment(of: 3)!
        tiler.detachWindow(3)
        #expect(tiler.restore(3, to: attachment))
        #expect(env.stacks.first?.entities == [2, 3])
    }

    @Test func restoreIntoReplacedStackFails() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        tiler.toggleStacking(2)
        env.open(tiler, 3)
        let attachment = tiler.attachment(of: 2)!
        tiler.detachWindow(2)
        // Window 3 joins a new stack: the old stack is gone.
        tiler.stack(1, onto: 3)
        #expect(!tiler.restore(2, to: attachment))
        #expect(!tiler.isAttached(2))
    }

    /// Window 1 on the left, window 2 top right, and a stack of 3 and 4 bottom right.
    private func openStackBottomRight() -> StackNode {
        env.open(tiler, 1)
        env.open(tiler, 2)
        env.open(tiler, 3)
        tiler.toggleStacking(3)
        env.open(tiler, 4)
        return tiler.findStack(4)!.stack
    }

    @Test func stackDropOnEdgeMovesWholeStack() {
        let stack = openStackBottomRight()
        // Drop the stack on the left edge of window 1.
        tiler.onDrop(stack, cursor: Point(10, 500), key: env.key, merge: false)
        #expect(env.stacks.map(\.entities) == [[3, 4]])
        #expect(env.stacks.first?.active == 4)
        #expect(env.rects[3] == Rect(0, 24, 400, 976))
        #expect(env.rects[4] == env.rects[3])
        #expect(env.rects[1] == Rect(400, 0, 400, 1000))
        #expect(env.rects[2] == Rect(800, 0, 800, 1000))
    }

    @Test func stackDropOnCenterSwapsWithWindow() {
        let stack = openStackBottomRight()
        tiler.onDrop(stack, cursor: Point(400, 500), key: env.key, merge: false)
        #expect(env.stacks.map(\.entities) == [[3, 4]])
        #expect(env.rects[4] == Rect(0, 24, 800, 976))
        #expect(env.rects[1] == Rect(800, 500, 800, 500))
    }

    @Test func stackDropOnCenterWithMergeJoinsStacks() {
        let stack = openStackBottomRight()
        tiler.onDrop(stack, cursor: Point(1200, 250), key: env.key, merge: true)
        #expect(env.stacks.map(\.entities) == [[2, 3, 4]])
        #expect(env.stacks.first?.active == 4)
        #expect(env.rects[2] == Rect(800, 24, 800, 976))
        #expect(env.rects[4] == env.rects[2])
    }

    @Test func stackDropPreviewStacksOnlyWhenMerging() {
        let stack = openStackBottomRight()
        #expect(tiler.dropPreview(of: stack, cursor: Point(10, 500), key: env.key) == .init(area: Rect(0, 0, 400, 1000)))
        #expect(tiler.dropPreview(of: stack, cursor: Point(400, 500), key: env.key, merge: true)?.action == .stack)
        #expect(tiler.dropPreview(of: stack, cursor: Point(400, 500), key: env.key, merge: false)?.action == .swap)
    }

    @Test func savedLayoutRebuildsTheSameTiles() throws {
        _ = openStackBottomRight()
        tiler.resizeTile(1, to: Rect(0, 0, 600, 1000))
        let before = env.rects
        let saved = tiler.forest.snapshot()
        // The layout survives a trip through its file format.
        let decoded = try JSONDecoder().decode(SavedLayout.self, from: JSONEncoder().encode(saved))
        #expect(decoded == saved)

        // A new tiler, as after a restart, rebuilds the same tiles.
        let restarted = AutoTiler(env: env, gapInner: 0)
        for (id, rect) in before { env.rects[id] = Rect(rect.x + 50, rect.y + 50, 300, 200) }
        #expect(restarted.restore(decoded.trees[0]) { _ in true })
        #expect(env.rects == before)
        #expect(env.stacks.map(\.entities) == [[3, 4]])
        #expect(env.stacks.first?.active == 4)
    }

    @Test func savedLayoutKeepsTabLabels() throws {
        let saved = SavedLayout(trees: [], tabs: [TabLabel(window: 3, name: "Docs", color: .green), TabLabel(window: 4, color: .red)])
        let decoded = try JSONDecoder().decode(SavedLayout.self, from: JSONEncoder().encode(saved))
        #expect(decoded == saved)

        // A layout from before tab labels has none.
        let old = try JSONDecoder().decode(SavedLayout.self, from: Data(#"{"trees":[]}"#.utf8))
        #expect(old.tabs == nil)

        // A color this version does not know drops out, and the name stays.
        let newer = try JSONDecoder().decode(SavedLayout.self, from: Data(#"{"trees":[],"tabs":[{"window":3,"name":"Docs","color":"magenta"}]}"#.utf8))
        #expect(newer.tabs == [TabLabel(window: 3, name: "Docs")])

        // A pastel color of an earlier version becomes the color that replaced it.
        let pastel = try JSONDecoder().decode(SavedLayout.self, from: Data(#"{"trees":[],"tabs":[{"window":3,"color":"lavender"}]}"#.utf8))
        #expect(pastel.tabs == [TabLabel(window: 3, color: .purple)])
    }

    @Test func savedLayoutKeepsMinimumSizes() throws {
        let saved = SavedLayout(trees: [], minimums: [SavedMinimum(window: 7, size: Size(width: 900, height: 0), app: "com.example.editor")])
        let decoded = try JSONDecoder().decode(SavedLayout.self, from: JSONEncoder().encode(saved))
        #expect(decoded == saved)

        // A layout from before minimum sizes were saved has none.
        let old = try JSONDecoder().decode(SavedLayout.self, from: Data(#"{"trees":[]}"#.utf8))
        #expect(old.minimums == nil)

        // A minimum without its app still loads, so the rest of the layout is not lost.
        let noApp = try JSONDecoder().decode(
            SavedLayout.self, from: Data(#"{"trees":[],"minimums":[{"window":7,"size":{"width":900,"height":0}}]}"#.utf8)
        )
        #expect(noApp.minimums == [SavedMinimum(window: 7, size: Size(width: 900, height: 0), app: nil)])
    }

    @Test func savedLayoutSkipsWindowsThatAreGone() {
        _ = openStackBottomRight()
        let saved = tiler.forest.snapshot()
        let restarted = AutoTiler(env: env, gapInner: 0)
        // Window 2 closed and window 4 is gone too: the stack becomes window 3 alone, below nothing.
        #expect(restarted.restore(saved.trees[0]) { $0 != 2 && $0 != 4 })
        #expect(env.stacks.isEmpty)
        #expect(env.rects[1] == Rect(0, 0, 800, 1000))
        #expect(env.rects[3] == Rect(800, 0, 800, 1000))
        #expect(!restarted.isAttached(2))
    }

    @Test func savedLayoutDoesNotReplaceATree() {
        env.open(tiler, 1)
        let saved = tiler.forest.snapshot()
        #expect(!tiler.restore(saved.trees[0]) { _ in true })
    }

    @Test func minimizeAndRestoreKeepsPlace() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        let attachment = tiler.attachment(of: 1)!
        tiler.detachWindow(1)
        #expect(tiler.restore(1, to: attachment))
        #expect(env.rects[1] == Rect(0, 0, 800, 1000))
    }

    @Test func untilableTreeIsNotReplaced() {
        env.open(tiler, 1)
        // Window 1 stops answering, so it has no frame.
        env.rects[1] = nil
        env.rects[2] = Rect(0, 0, 100, 100)
        env.keys[2] = env.key
        tiler.autoTile(2, ignoreFocus: true)
        #expect(tiler.forest.toplevels.count == 1)
        #expect(tiler.forest.toplevel(of: tiler.attached[1]!) === tiler.forest.toplevel(of: tiler.attached[2]!))
    }

    @Test func splitRespectsMinimumWidth() {
        env.minimums[1] = Size(width: 1000, height: 0)
        env.open(tiler, 1)
        env.open(tiler, 2)
        #expect(env.rects[1] == Rect(0, 0, 1000, 1000))
        #expect(env.rects[2] == Rect(1000, 0, 600, 1000))
    }

    @Test func minimumsAddUpAlongTheAxis() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        env.open(tiler, 3)
        // Windows 2 and 3 share the right column, one above the other.
        env.minimums[2] = Size(width: 900, height: 0)
        env.minimums[3] = Size(width: 0, height: 700)
        tiler.reflow(1)
        #expect(env.rects[1]!.width == 700)
        #expect(env.rects[2]!.width == 900)
        #expect(env.rects[3]!.height == 700)
        #expect(env.rects[2]!.height == 300)
    }

    @Test func impossibleMinimumsShareTheSpace() {
        env.minimums[1] = Size(width: 1200, height: 0)
        env.minimums[2] = Size(width: 1200, height: 0)
        env.open(tiler, 1)
        env.open(tiler, 2)
        #expect(env.rects[1]!.width == 800)
    }

    @Test func replaceKeepsTheTile() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        let tile = env.rects[2]
        env.rects[3] = Rect(0, 0, 10, 10)
        env.keys[3] = env.key
        #expect(tiler.replace(2, with: 3))
        #expect(env.rects[3] == tile)
        #expect(!tiler.isAttached(2))
        #expect(tiler.isAttached(3))
        #expect(!tiler.replace(2, with: 3))
    }

    @Test func moveToOtherMonitor() {
        env.screens[2] = Rect(1600, 0, 1000, 800)
        env.open(tiler, 1)
        env.open(tiler, 2)
        let other = WorkspaceKey(monitor: 2, space: 1)
        tiler.moveAuto(2, to: .workspace(other))
        env.keys[2] = other
        #expect(env.rects[2] == Rect(1600, 0, 1000, 800))
        #expect(env.rects[1] == Rect(0, 0, 1600, 1000))
    }

    /// Opens window 3 alone on a second display, narrower than its tile, like System Settings.
    private func openNarrowWindowOnSecondDisplay(workArea: Rect = Rect(1600, 0, 1000, 800)) -> WorkspaceKey {
        let other = WorkspaceKey(monitor: 2, space: 1)
        env.screens[2] = workArea
        env.rects[3] = Rect(1700, 100, 400, 300)
        env.keys[3] = other
        tiler.autoTile(3, ignoreFocus: true)
        #expect(env.rects[3] == workArea)
        env.rects[3] = Rect(workArea.x, workArea.y, 400, workArea.height)
        return other
    }

    @Test func dropBesideNarrowWindowOnOtherDisplayMovesThere() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        let other = openNarrowWindowOnSecondDisplay()
        // The cursor is in window 3's tile, right of the window.
        let cursor = Point(2500, 400)
        #expect(tiler.dropPreview(2, cursor: cursor, key: other) == .init(area: Rect(2100, 0, 500, 800)))
        tiler.onDrop(2, cursor: cursor, key: other)
        #expect(env.rects[1] == Rect(0, 0, 1600, 1000))
        #expect(env.rects[3] == Rect(1600, 0, 500, 800))
        #expect(env.rects[2] == Rect(2100, 0, 500, 800))
    }

    @Test func dropOutsideTilesOnOtherDisplayLandsOnNearestTile() {
        env.open(tiler, 1)
        // The work area of the second display starts below its menu bar.
        let other = openNarrowWindowOnSecondDisplay(workArea: Rect(1600, 24, 1000, 776))
        // Drop window 1, the only window of its display, on the menu bar above window 3.
        tiler.onDrop(1, cursor: Point(2300, 10), key: other)
        #expect(env.rects[1] == Rect(1600, 24, 1000, 388))
        #expect(env.rects[3] == Rect(1600, 412, 1000, 388))
    }

    @Test func dropBesideNarrowWindowOnSameDisplayLandsOnIt() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        env.open(tiler, 3)
        // Window 1 is narrower than its tile on the left half.
        env.rects[1] = Rect(0, 0, 400, 1000)
        // Drop window 3 near the top of window 1's tile, right of the window.
        tiler.onDrop(3, cursor: Point(700, 100), key: env.key)
        #expect(env.rects[3] == Rect(0, 0, 800, 500))
        #expect(env.rects[1] == Rect(0, 500, 800, 500))
        #expect(env.rects[2] == Rect(800, 0, 800, 1000))
    }

    @Test func dropOnTheTabBarOfAStackShowsAndSplitsTheWholeTile() {
        env.open(tiler, 1)
        let other = openNarrowWindowOnSecondDisplay()
        tiler.toggleStacking(3)
        #expect(env.rects[3] == Rect(1600, 24, 1000, 776))
        // Both cursors are on the tab bar. Measured without the bar, the first one is nearest to the top.
        #expect(tiler.dropPreview(1, cursor: Point(1620, 22), key: other) == .init(area: Rect(1600, 0, 500, 800)))
        let right = Point(2590, 12)
        #expect(tiler.dropPreview(1, cursor: right, key: other) == .init(area: Rect(2100, 0, 500, 800)))
        tiler.onDrop(1, cursor: right, key: other)
        #expect(env.rects[1] == Rect(2100, 0, 500, 800))
        // A stack of one window becomes a plain window.
        #expect(env.rects[3] == Rect(1600, 0, 500, 800))
    }

    @Test func stackDropBesideNarrowWindowOnOtherDisplayMovesThere() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        tiler.toggleStacking(2)
        env.open(tiler, 4)
        let stack = tiler.findStack(4)!.stack
        let other = openNarrowWindowOnSecondDisplay()
        tiler.onDrop(stack, cursor: Point(2500, 400), key: other, merge: false)
        #expect(env.stacks.map(\.entities) == [[2, 4]])
        #expect(env.rects[1] == Rect(0, 0, 1600, 1000))
        #expect(env.rects[3] == Rect(1600, 0, 500, 800))
        #expect(env.rects[4] == Rect(2100, 24, 500, 776))
    }
}

struct SplitPositionTests {
    let env = FakeEnv()
    let tiler: AutoTiler

    init() {
        tiler = AutoTiler(env: env, gapInner: 8)
    }

    @Test func theSecondWindowGetsAnEqualHalfWithSmartGaps() {
        env.gapOuter = 4
        env.smartGaps = true
        env.open(tiler, 1)
        #expect(env.rects[1] == Rect(0, 0, 1600, 1000))
        env.open(tiler, 2)
        // The outer gap appears with the second window. The split is in the middle of what is left.
        #expect(env.rects[1] == Rect(4, 4, 792, 992))
        #expect(env.rects[2] == Rect(804, 4, 792, 992))
    }

    @Test func aDisplayChangeKeepsTheTopSplit() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        env.open(tiler, 3)
        // Window 1 closes, and the split between 2 and 3 becomes the top split.
        tiler.resizeTile(3, to: Rect(804, 704, 796, 296))
        tiler.detachWindow(1)
        #expect(env.rects[2] == Rect(0, 0, 1600, 696))
        #expect(env.rects[3] == Rect(0, 704, 1600, 296))

        env.screens[1] = Rect(0, 0, 1600, 500)
        tiler.updateAllToplevels()
        #expect(env.rects[2] == Rect(0, 0, 1600, 346))
        #expect(env.rects[3] == Rect(0, 354, 1600, 146))
    }
}

/// Windows that left a tree together, as those of an app that was hidden, return to their places.
struct RebuildTests {
    let env = FakeEnv()
    let tiler: AutoTiler

    init() {
        tiler = AutoTiler(env: env, gapInner: 0)
    }

    private func tree() -> SavedTree {
        tiler.forest.snapshot().trees[0]
    }

    /// Detaches windows, and returns the tree from before with the tree from after.
    private func leave(_ windows: WindowID...) -> LeftTree {
        let before = tree()
        for window in windows { tiler.detachWindow(window) }
        return LeftTree(before: before, after: tiler.snapshot(of: env.key))
    }

    @Test func bothWindowsOfATreeReturnToTheirSides() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        // The last window to leave takes the tree with it, so neither has a place of its own left.
        let left = leave(1, 2)
        #expect(tiler.rebuild(left, returning: [1, 2]) { _ in true })
        #expect(env.rects[1] == Rect(0, 0, 800, 1000))
        #expect(env.rects[2] == Rect(800, 0, 800, 1000))
    }

    @Test func windowsOfANestedForkReturnBesideTheWindowThatStayed() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        env.open(tiler, 3)
        var attached: [WindowID] = []
        tiler.forest.onAttach = { attached.append($0) }
        let left = leave(2, 3)
        #expect(env.rects[1] == Rect(0, 0, 1600, 1000))
        #expect(tiler.rebuild(left, returning: [2, 3]) { _ in true })
        #expect(env.rects[1] == Rect(0, 0, 800, 1000))
        #expect(env.rects[2] == Rect(800, 0, 800, 500))
        #expect(env.rects[3] == Rect(800, 500, 800, 500))
        // The window that stayed never left the tree, as far as anyone is told.
        #expect(attached.sorted() == [2, 3])
    }

    @Test func aWindowThatDoesNotReturnLeavesItsPlaceToTheOthers() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        env.open(tiler, 3)
        let left = leave(2, 3)
        #expect(tiler.rebuild(left, returning: [2, 3]) { $0 != 2 })
        #expect(env.rects[1] == Rect(0, 0, 800, 1000))
        #expect(env.rects[3] == Rect(800, 0, 800, 1000))
        #expect(!tiler.isAttached(2))
    }

    @Test func aTreeThatGotAnotherWindowMeanwhileIsLeftAlone() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        let left = leave(2)
        env.open(tiler, 3)
        #expect(!tiler.rebuild(left, returning: [2]) { _ in true })
        #expect(env.rects[1] == Rect(0, 0, 800, 1000))
        #expect(env.rects[3] == Rect(800, 0, 800, 1000))
        #expect(!tiler.isAttached(2))
    }

    /// The user's changes to the windows that stayed are not undone.
    @Test func aTreeThatTheUserChangedMeanwhileIsLeftAlone() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        env.open(tiler, 3)
        let left = leave(3)
        let fork = tiler.forest.attached[1]!
        fork.swapBranches()
        tiler.retile(fork)
        #expect(env.rects[2] == Rect(0, 0, 800, 1000))
        #expect(!tiler.rebuild(left, returning: [3]) { _ in true })
        #expect(env.rects[2] == Rect(0, 0, 800, 1000))
        #expect(env.rects[1] == Rect(800, 0, 800, 1000))
    }

    @Test func aTreeWithAMovedSplitIsLeftAlone() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        env.open(tiler, 3)
        let left = leave(3)
        let fork = tiler.forest.attached[1]!
        _ = fork.setRatio(1000)
        tiler.retile(fork)
        #expect(!tiler.rebuild(left, returning: [3]) { _ in true })
        #expect(env.rects[1] == Rect(0, 0, 1000, 1000))
    }

    /// The tab bar follows the stack, so the stack must stay the same one, with its selected tab.
    @Test func aStackOfWindowsThatStayedStaysTheSameStack() {
        env.open(tiler, 1)
        env.open(tiler, 2)
        env.open(tiler, 3)
        tiler.forest.attached[1]!.left = .stack(tiler.forest.createStack(window: 1))
        tiler.retile(tiler.forest.attached[1]!)
        let stack = tiler.forest.attached[1]!.stack(holding: 1)!
        tiler.forest.attachStack(stack, fork: tiler.forest.attached[1]!, window: 4, atEnd: true)
        env.rects[4] = Rect(0, 0, 10, 10)
        env.keys[4] = env.key
        let left = leave(3)
        stack.active = 4
        #expect(tiler.rebuild(left, returning: [3]) { _ in true })
        #expect(tiler.forest.attached[1]!.stack(holding: 1) === stack)
        #expect(stack.entities == [1, 4])
        #expect(stack.active == 4)
        #expect(tiler.isAttached(3))
    }
}
