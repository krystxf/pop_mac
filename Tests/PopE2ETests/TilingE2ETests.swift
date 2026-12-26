import Foundation
import PopCore
import Testing

/// Runs the real PopMac binary against the windows of PopTestApp.
///
/// Run with `make e2e`. See `E2E` for what the tests need.
/// A test that hangs fails after a minute, instead of blocking the whole run.
@Suite(.serialized, .timeLimit(.minutes(1)), .enabled(if: E2E.enabled, "Set POP_MAC_E2E=1 to run the end-to-end tests"))
struct TilingE2ETests {
    @Test func newWindowsSplitTheFocusedWindow() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        try session.startPopMac()

        let a = try session.app.open("A")
        try await session.expectFrames([a: area])

        let b = try session.app.open("B")
        try await session.expectFrames([a: area.half(.left), b: area.half(.right)])

        // B is taller than wide, so C splits it into a top and a bottom half.
        let c = try session.app.open("C")
        let right = area.half(.right)
        try await session.expectFrames([a: area.half(.left), b: right.half(.up), c: right.half(.down)])
    }

    @Test func windowsOpenBeforeTheStartGetTiled() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        let a = try session.app.open("A")
        let b = try session.app.open("B")

        try session.startPopMac()
        try await session.expectFrames([a: area.half(.left), b: area.half(.right)])
    }

    @Test func closingAWindowGivesItsTileBack() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        try session.startPopMac()
        let a = try session.app.open("A")
        let b = try session.app.open("B")
        try await session.expectFrames([a: area.half(.left), b: area.half(.right)])

        try session.app.close(b)
        try await session.expectFrames([a: area])
    }

    @Test func superArrowsMoveTheFocus() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        try session.startPopMac()
        let a = try session.app.open("A")
        let b = try session.app.open("B")
        try await session.expectFrames([a: area.half(.left), b: area.half(.right)])
        try await session.expectKeyWindow(b, bringForward: true)

        Keys.superPress(Keys.left)
        try await session.expectKeyWindow(a)
        Keys.superPress(Keys.right)
        try await session.expectKeyWindow(b)
    }

    /// A sheet, such as a save dialog, has the focus instead of its window. The keys act on the window.
    @Test func superArrowsMoveTheFocusFromAWindowWithASheet() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        try session.startPopMac()
        let a = try session.app.open("A")
        let b = try session.app.open("B")
        try await session.expectFrames([a: area.half(.left), b: area.half(.right)])
        try await session.expectKeyWindow(a, bringForward: true)

        try session.app.openSheet(on: b)
        #expect(try await waitUntil(timeout: .seconds(5)) { try session.app.keyWindow() == "Sheet" })
        // The focus moves by events, which take a moment to reach Pop Mac.
        try await Task.sleep(for: .seconds(1))
        Keys.superPress(Keys.left)
        try await session.expectKeyWindow(a)
    }

    @Test func toggleFloatingReturnsTheTile() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        let a = try session.app.open("A")
        let b = try session.app.open("B")
        // A window grows while it opens, and the window server reports each step. Wait for the final frame.
        let originalFrame = try #require(await session.expectSteadyFrame(of: b, for: .milliseconds(500)))
        try session.startPopMac()
        try await session.expectFrames([a: area.half(.left), b: area.half(.right)])
        try await session.expectKeyWindow(b, bringForward: true)

        // B floats at its size from before tiling, and A takes the whole area.
        Keys.superPress(Keys.g)
        try await session.expectFrames([a: area])
        // Compare with the actual frame before tiling. Frame checks allow one point
        // of rounding, as they do for tiled windows on different display scales.
        try await session.expectFrames([b: originalFrame])

        try await session.expectKeyWindow(b, bringForward: true)
        Keys.superPress(Keys.g)
        try await session.expectFrames([a: area.half(.left), b: area.half(.right)])
    }

    @Test func toggleOrientationStacksTheWindows() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        try session.startPopMac()
        let a = try session.app.open("A")
        let b = try session.app.open("B")
        try await session.expectFrames([a: area.half(.left), b: area.half(.right)])
        try await session.expectKeyWindow(b, bringForward: true)

        Keys.superPress(Keys.o)
        try await session.expectFrames([a: area.half(.up), b: area.half(.down)])
    }

    /// A window that does not resize in time looks like one with a minimum size. Pop Mac asks again later.
    @Test func aWindowOfABusyAppGetsItsTileLater() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        try session.startPopMac()
        let a = try session.app.open("A")
        let b = try session.app.open("B")
        try await session.expectFrames([a: area.half(.left), b: area.half(.right)])
        try await session.expectKeyWindow(b, bringForward: true)

        try session.app.keepBusy(a, for: 2.5)
        Keys.superPress(Keys.o)
        try await session.expectFrames([a: area.half(.up), b: area.half(.down)], timeout: .seconds(12))
    }

    /// A window that cannot be as narrow as its tile gets the width it needs, and its neighbor the rest.
    @Test func aWindowWithAMinimumSizeGetsATileThatFits() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        try session.startPopMac()
        let a = try session.app.open("A")
        try await session.expectFrames([a: area])
        let width = (area.width * 0.625).rounded()
        try session.app.setMinimumSize(of: a, width: width, height: 300)
        let b = try session.app.open("B")
        try await session.expectFrames([
            a: Rect(area.x, area.y, width, area.height),
            b: Rect(area.x + width, area.y, area.width - width, area.height),
        ], timeout: .seconds(8))
    }

    /// A minimum size is learned once, and is known at once after a restart of Pop Mac.
    @Test func aMinimumSizeIsKeptOverARestart() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        try session.startPopMac()
        let a = try session.app.open("A")
        try await session.expectFrames([a: area])
        let width = (area.width * 0.625).rounded()
        try session.app.setMinimumSize(of: a, width: width, height: 300)
        let b = try session.app.open("B")
        let frames = [
            a: Rect(area.x, area.y, width, area.height),
            b: Rect(area.x + width, area.y, area.width - width, area.height),
        ]
        try await session.expectFrames(frames, timeout: .seconds(8))

        // The minimum is saved when the window kept it on a second question, some seconds later.
        let saved = try await waitUntil(timeout: .seconds(12)) {
            SavedLayout.load(from: session.layoutURL)?.minimums?.contains { $0.window == a.id && $0.size.width == width } == true
        }
        try #require(saved, "Pop Mac did not save the minimum size\n\(session.logTail())")

        session.stopPopMac()
        try session.startPopMac()
        // The windows are at their frames already, so wait for Pop Mac itself. Each start has a new log.
        func newLog() -> String {
            (try? String(contentsOf: session.logURL, encoding: .utf8)) ?? ""
        }
        let started = try await waitUntil(timeout: .seconds(10)) { newLog().contains("started with") }
        try #require(started, "Pop Mac did not start again\n\(session.logTail())")
        try await Task.sleep(for: .seconds(1.5))
        try await session.expectFrames(frames)
        #expect(!newLog().contains("needs at least"), "Pop Mac learned the minimum size again\n\(session.logTail())")
    }

    @Test func aMinimizedWindowGetsItsTileBack() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        try session.startPopMac()
        let a = try session.app.open("A")
        let b = try session.app.open("B")
        try await session.expectFrames([a: area.half(.left), b: area.half(.right)])

        try session.app.minimize(a)
        try await session.expectFrames([b: area])
        try session.app.restore(a)
        try await session.expectFrames([a: area.half(.left), b: area.half(.right)])
    }

    /// The fork of B and C goes when B leaves it. B still returns above C.
    @Test func aMinimizedWindowOfThreeGetsItsTileBack() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        try session.startPopMac()
        let a = try session.app.open("A")
        let b = try session.app.open("B")
        try await session.expectFrames([a: area.half(.left), b: area.half(.right)])
        // C splits the tile of the focused window, which is B only if the test app is in front.
        try await session.expectKeyWindow(b, bringForward: true)
        let c = try session.app.open("C")
        let right = area.half(.right)
        try await session.expectFrames([a: area.half(.left), b: right.half(.up), c: right.half(.down)])

        try session.app.minimize(b)
        try await session.expectFrames([a: area.half(.left), c: right])
        try session.app.restore(b)
        try await session.expectFrames([a: area.half(.left), b: right.half(.up), c: right.half(.down)])
    }

    @Test func aHiddenAppGetsItsTilesBack() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        try session.startPopMac()
        let a = try session.app.open("A")
        let b = try session.app.open("B")
        try await session.expectFrames([a: area.half(.left), b: area.half(.right)])

        try session.app.hide()
        try await Task.sleep(for: .seconds(2))
        try session.app.unhide()
        try await session.expectFrames([a: area.half(.left), b: area.half(.right)])
    }

    @Test func closingTheMiddleWindowOfThreeLeavesNoHole() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        try session.startPopMac()
        let a = try session.app.open("A")
        let b = try session.app.open("B")
        try await session.expectFrames([a: area.half(.left), b: area.half(.right)])
        // C splits the tile of the focused window, which is B only if the test app is in front.
        try await session.expectKeyWindow(b, bringForward: true)
        let c = try session.app.open("C")
        let right = area.half(.right)
        try await session.expectFrames([a: area.half(.left), b: right.half(.up), c: right.half(.down)])

        try session.app.close(b)
        try await session.expectFrames([a: area.half(.left), c: right])
    }

    /// Windows that open and close faster than they glide still end up covering the work area.
    @Test func windowsThatOpenAndCloseInARushCoverTheWorkArea() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        try session.startPopMac()
        var windows = try ["A", "B", "C", "D", "E"].map { try session.app.open($0) }
        try await session.expectCover(of: windows, in: area)

        try session.app.close(windows.remove(at: 1))
        try session.app.close(windows.remove(at: 2))
        let f = try session.app.open("F")
        windows.append(f)
        try await session.expectCover(of: windows, in: area)

        try session.app.minimize(windows[0])
        try session.app.close(windows[2])
        windows.remove(at: 2)
        try session.app.restore(windows[0])
        try await session.expectCover(of: windows, in: area)

        try session.app.hide()
        try await Task.sleep(for: .milliseconds(600))
        try session.app.unhide()
        try await session.expectCover(of: windows, in: area)
    }

    @Test func maximizeFillsTheWorkAreaAndGoesBack() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        try session.startPopMac()
        let a = try session.app.open("A")
        let b = try session.app.open("B")
        try await session.expectFrames([a: area.half(.left), b: area.half(.right)])
        try await session.expectKeyWindow(b, bringForward: true)

        Keys.superPress(Keys.m)
        try await session.expectFrames([a: area.half(.left), b: area])
        try await session.expectKeyWindow(b, bringForward: true)
        Keys.superPress(Keys.m)
        try await session.expectFrames([a: area.half(.left), b: area.half(.right)])
    }

    @Test func superShiftArrowMovesTheWindowAcross() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        try session.startPopMac()
        let a = try session.app.open("A")
        let b = try session.app.open("B")
        try await session.expectFrames([a: area.half(.left), b: area.half(.right)])
        // C splits the tile of the focused window, which is B only if the test app is in front.
        try await session.expectKeyWindow(b, bringForward: true)
        let c = try session.app.open("C")
        let right = area.half(.right)
        try await session.expectFrames([a: area.half(.left), b: right.half(.up), c: right.half(.down)])
        try await session.expectKeyWindow(c, bringForward: true)

        Keys.superPress(Keys.left, shift: true)
        try await session.expectCover(of: [a, b, c], in: area)
        // C is on the left side now, and B has the right side to itself.
        try await session.expectFrames([b: right])
        Keys.superPress(Keys.right, shift: true)
        try await session.expectCover(of: [a, b, c], in: area)
        try await session.expectFrames([a: area.half(.left)])
    }

    @Test func aWindowAboveTheOthersFloats() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        try session.startPopMac()
        let a = try session.app.open("A")
        try await session.expectFrames([a: area])

        // Like the picture-in-picture window of a video call: a standard window that can
        // resize, but that its app keeps above the others.
        let pip = try session.app.open("PiP", floating: true)
        let frame = try #require(await session.expectSteadyFrame(of: pip, for: .seconds(1)))
        #expect(frame.width < area.width / 2, "The floating window was tiled: \(frame)")
        try await session.expectFrames([a: area])
    }

    @Test func aWindowThatLeavesItsTileGoesBack() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        try session.startPopMac()
        let a = try session.app.open("A")
        let b = try session.app.open("B")
        let right = area.half(.right)
        try await session.expectFrames([a: area.half(.left), b: right])

        // Many apps restore a window's old frame a moment after they opened the window.
        // Pop Mac used to take such a change for an echo of its own move, and left the window there.
        try session.app.move(b, to: Rect(right.x + 40, right.y + 40, 300, 200))
        try await session.expectFrames([a: area.half(.left), b: right])

        // Later, and partly outside the tile.
        try await Task.sleep(for: .seconds(1))
        try session.app.move(b, to: Rect(area.x + 50, area.y + 50, 400, 300))
        try await session.expectFrames([a: area.half(.left), b: right])
    }

    @Test func aWindowWithAFixedAspectRatioKeepsItsSizeInItsTile() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        try session.startPopMac()
        let a = try session.app.open("A")
        let phone = try session.app.open("Phone")
        // Like the Android emulator, the window shrinks to a 9:20 frame a moment after each resize.
        try session.app.keepRatio(phone, width: 9, height: 20)
        try await session.expectFrames([a: area.half(.left)])
        try await session.expectKeyWindow(phone, bringForward: true)

        // Pop Mac used to snap the window back to its whole tile, and the two never stopped.
        let right = area.half(.right)
        let inRight = try #require(await session.expectSteadyFrame(of: phone))
        #expect(right.inset(by: -1).contains(inRight) && inRight.width < right.width - 2, "\(inRight) is not a smaller frame in \(right)")

        // A new tile gets a new answer, which the window keeps too.
        try await session.expectKeyWindow(phone, bringForward: true)
        Keys.superPress(Keys.o)
        try await session.expectFrames([a: area.half(.up)])
        let down = area.half(.down)
        let inDown = try #require(await session.expectSteadyFrame(of: phone))
        #expect(down.inset(by: -1).contains(inDown) && inDown.width < down.width - 2, "\(inDown) is not a smaller frame in \(down)")
    }

    @Test func aWindowThatKeepsItsSizeIsAskedForItsTileOnlyWhileLearningIt() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        let a = try session.app.open("A")
        let sim = try session.app.open("Sim")
        // Like the iOS Simulator, the window takes no other size, and centers itself in a frame it is asked for.
        try session.app.keepSize(sim, width: 300, height: 500)
        var frame: Rect?
        let keeps = try await waitUntil(timeout: .seconds(5)) {
            frame = E2E.frame(of: sim)
            return frame.map { abs($0.width - 300) <= 1 } ?? false
        }
        try #require(keeps, "Window Sim did not take its size")
        let size = try #require(frame)
        try session.startPopMac()

        // Once Pop Mac learned the size, the window gets no more of its tile, and A takes the rest.
        try await session.expectFrames([
            a: Rect(area.x, area.y, area.width - size.width, area.height),
            sim: Rect(area.maxX - size.width, area.y, size.width, size.height),
        ])
        // Pop Mac tries a tile three times before it believes a window. It asks at the first steps of each
        // glide, until the window showed that it keeps its size. It used to ask at every step, and the
        // window jumped at each one.
        let asks = try session.app.asks(of: sim)
        #expect(asks <= 6, "Sim was asked for another size \(asks) times\n\(session.logTail())")

        // Alone, it goes to the top-left corner at its own size, and is asked for no other.
        try session.app.close(a)
        try await session.expectFrames([sim: Rect(area.x, area.y, size.width, size.height)])
        #expect(try session.app.asks(of: sim) == asks)
    }

    @Test func aWindowZoomedByADoubleClickGoesBackToItsTileEachTime() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        let a = try session.app.open("A")
        try session.startPopMac()
        try await session.expectFrames([a: area])

        // A double-click on the title bar of a window that fills the screen gives it its earlier, smaller frame.
        // Pop Mac took a zoom soon after it had moved the window for the window's answer to its tile,
        // and left the window small from then on.
        for zoom in 1 ... 2 {
            // Pop Mac takes changes during its own glide for the glide's.
            _ = try await session.expectSteadyFrame(of: a, for: .milliseconds(500))
            Mouse.doubleClick(at: Point(area.x + area.width / 2, area.y + 10))
            let zoomed = try await waitUntil(timeout: .seconds(2)) {
                E2E.frame(of: a).map { !$0.approximatelyEquals(area, tolerance: 1) } ?? false
            }
            try #require(zoomed, "Zoom \(zoom) left A at \(String(describing: E2E.frame(of: a)))")
            try await session.expectFrames([a: area])
        }
    }

    @Test func restartKeepsTheLayout() async throws {
        let session = try Session()
        defer { session.close() }
        let area = try session.app.workArea()
        try session.startPopMac()
        let a = try session.app.open("A")
        let b = try session.app.open("B")
        try await session.expectFrames([a: area.half(.left), b: area.half(.right)])
        try await session.expectKeyWindow(b, bringForward: true)

        // A fresh start splits a wide display left and right. Top and bottom must come from the saved layout.
        Keys.superPress(Keys.o)
        try await session.expectFrames([a: area.half(.up), b: area.half(.down)])
        let saved = try await waitUntil(timeout: .seconds(5)) {
            guard let layout = SavedLayout.load(from: session.layoutURL), let tree = layout.trees.first else { return false }
            return tree.root.orientation == .vertical && tree.root.windows == [a.id, b.id]
        }
        try #require(saved, "Pop Mac did not save the layout\n\(session.logTail())")

        session.stopPopMac()
        try session.app.move(a, to: Rect(area.x + 50, area.y + 50, 400, 300))
        try session.app.move(b, to: Rect(area.x + 100, area.y + 100, 400, 300))

        try session.startPopMac()
        try await session.expectFrames([a: area.half(.up), b: area.half(.down)])
    }
}

extension SavedFork {
    /// Every window in the fork, from left to right.
    var windows: [WindowID] {
        [left, right].compactMap(\.self).flatMap { node -> [WindowID] in
            switch node {
            case let .window(id): [id]
            case let .stack(windows, _): windows
            case let .fork(fork): fork.windows
            }
        }
    }
}
