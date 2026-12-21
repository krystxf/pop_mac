@testable import PopCore
import Testing

struct TileKeeperTests {
    /// The tile and the frame of an Android emulator with a Pixel 7 device.
    let tile = Rect(1126, 50, 475, 1274)
    let fitted = Rect(1126, 50, 474, 1082)
    /// The frame of a window from before it got its tile, which lies in the tile.
    let old = Rect(1200, 100, 300, 400)
    /// A window that is wider than its tile.
    let wide = Rect(1126, 50, 700, 1274)

    /// A keeper, with a clock that runs a second between two checks.
    final class Checks {
        var keeper = TileKeeper()
        var now = 100.0

        func check(_ frame: Rect, tile: Rect, sinceSet: Double = 0.2, id: WindowID = 7) -> TileKeeper.Verdict {
            now += 1
            return keeper.check(id, frame: frame, tile: tile, sinceSet: sinceSet, now: now)
        }
    }

    @Test func aWindowInItsTileIsInPlace() {
        let checks = Checks()
        #expect(checks.check(tile, tile: tile) == .inPlace)
        // Rounding moves the frame by a point.
        #expect(checks.check(Rect(1127, 50, 474, 1273), tile: tile) == .inPlace)
    }

    @Test func aWindowThatMissedItsTileGoesThereAgain() {
        let checks = Checks()
        #expect(checks.check(old, tile: tile) == .place)
        #expect(checks.check(tile, tile: tile) == .inPlace)
    }

    @Test func aSlowWindowIsNotTakenForAWindowWithItsOwnSize() {
        let checks = Checks()
        // The app is busy, and the window is still at its old frame after two tries.
        #expect(checks.check(old, tile: tile) == .place)
        #expect(checks.check(old, tile: tile) == .place)
        #expect(!checks.keeper.isInPlace(7, frame: old, tile: tile))
        #expect(checks.check(tile, tile: tile) == .inPlace)
    }

    @Test func onlyAWindowThatNeverTookItsTileMayHaveBeenSlow() {
        let checks = Checks()
        _ = checks.check(old, tile: tile)
        _ = checks.check(old, tile: tile)
        #expect(checks.check(old, tile: tile) == .keepsOwnSize)
        #expect(checks.keeper.neverTookTile(7, tile: tile))
        // The emulator took its tile before it shrank, so its size is its own.
        #expect(!emulatorChecks().keeper.neverTookTile(7, tile: tile))
    }

    /// A keeper that saw the emulator take `tile` and shrink to `fitted` twice.
    func emulatorChecks() -> Checks {
        let checks = Checks()
        _ = checks.check(tile, tile: tile)
        _ = checks.check(fitted, tile: tile, sinceSet: 0.8)
        _ = checks.check(tile, tile: tile)
        _ = checks.check(fitted, tile: tile, sinceSet: 0.8)
        return checks
    }

    @Test func aWindowThatTakesItsTileAndShrinksTwiceKeepsItsSize() {
        let checks = Checks()
        #expect(checks.check(tile, tile: tile) == .inPlace)
        // The emulator shrinks about half a second after Pop Mac sized it.
        // So does a window whose app restores its old frame, but that one takes its tile the second time.
        #expect(checks.check(fitted, tile: tile, sinceSet: 0.8) == .place)
        #expect(checks.check(tile, tile: tile) == .inPlace)
        #expect(checks.check(fitted, tile: tile, sinceSet: 0.8) == .keepsOwnSize)
        #expect(checks.check(fitted, tile: tile, sinceSet: 0.8) == .inPlace)
        #expect(checks.keeper.isInPlace(7, frame: fitted, tile: tile))
        #expect(checks.keeper.isInPlace(7, frame: Rect(1126, 50, 475, 1083), tile: tile))
        // Other windows are not affected.
        #expect(!checks.keeper.isInPlace(8, frame: fitted, tile: tile))
    }

    @Test func aWindowThatNeverTakesItsWholeTileKeepsItsSizeAfterThreeEqualAnswers() {
        let checks = Checks()
        // A terminal keeps whole rows and columns.
        #expect(checks.check(fitted, tile: tile) == .place)
        #expect(checks.check(fitted, tile: tile) == .place)
        #expect(checks.check(fitted, tile: tile) == .keepsOwnSize)
        #expect(checks.keeper.isInPlace(7, frame: fitted, tile: tile))
    }

    @Test func aWindowBackInItsWholeTileKeepsNothing() {
        let checks = emulatorChecks()
        #expect(checks.check(tile, tile: tile) == .inPlace)
        #expect(!checks.keeper.isInPlace(7, frame: fitted, tile: tile))
    }

    @Test func aWindowThatShrinksLongAfterPopMacSizedItGoesBackOnce() {
        let checks = emulatorChecks()
        _ = checks.check(tile, tile: tile)
        #expect(checks.check(fitted, tile: tile, sinceSet: 60) == .place)
        // It shrinks again right away, so it means it.
        #expect(checks.check(fitted, tile: tile, sinceSet: 0.8) == .keepsOwnSize)
    }

    @Test func aWindowThatKeepsItsOwnSizeMayChangeItInTheSameTile() {
        let checks = emulatorChecks()
        // The device turns to landscape, long after Pop Mac sized the window.
        let landscape = Rect(1126, 50, 475, 240)
        #expect(checks.check(landscape, tile: tile, sinceSet: 60) == .keepsOwnSize)
        #expect(checks.keeper.isInPlace(7, frame: landscape, tile: tile))
        #expect(!checks.keeper.isInPlace(7, frame: fitted, tile: tile))
    }

    @Test func aKeptWindowThatCrossesTheEdgeOfItsTileGoesBack() {
        let checks = emulatorChecks()
        // Two points left of the tile still counts as inside it.
        let atEdge = Rect(1124, 50, 474, 1082)
        #expect(checks.check(atEdge, tile: tile) == .inPlace)
        // Two more points are outside the tile.
        let outside = Rect(1122, 50, 474, 1082)
        #expect(!checks.keeper.isInPlace(7, frame: outside, tile: tile))
        #expect(checks.check(outside, tile: tile, sinceSet: 60) == .place)
    }

    @Test func aKnownWindowAnswersANewTileOnce() {
        let checks = emulatorChecks()
        let wider = Rect(6, 50, 1595, 1274)
        // The window is still at its old frame, which the new tile does not keep.
        #expect(!checks.keeper.isInPlace(7, frame: fitted, tile: wider))
        #expect(checks.check(wider, tile: wider) == .inPlace)
        let fittedInWider = Rect(6, 50, 560, 1274)
        #expect(checks.check(fittedInWider, tile: wider, sinceSet: 0.8) == .keepsOwnSize)
        #expect(checks.keeper.isInPlace(7, frame: fittedInWider, tile: wider))
    }

    @Test func aWindowThatStaysLargerThanItsTileRefusesIt() {
        let checks = Checks()
        #expect(checks.check(wide, tile: tile) == .place)
        #expect(checks.check(wide, tile: tile) == .refuses)
        // It stays there while its tile stays the same.
        #expect(checks.keeper.isInPlace(7, frame: wide, tile: tile))
        #expect(checks.check(wide, tile: tile) == .inPlace)
    }

    @Test func aWindowThatTookItsTileBeforeNeedsOneMoreAnswerToRefuseIt() {
        let checks = Checks()
        _ = checks.check(tile, tile: tile)
        // A sidebar opens, and the window's minimum grows.
        #expect(checks.check(wide, tile: tile, sinceSet: 60) == .place)
        #expect(checks.check(wide, tile: tile) == .place)
        #expect(checks.check(wide, tile: tile) == .refuses)
    }

    @Test func aWindowThatGetsAnEarlierTileBackStartsOver() {
        let checks = Checks()
        _ = checks.check(wide, tile: tile)
        _ = checks.check(wide, tile: tile)
        #expect(checks.keeper.isInPlace(7, frame: wide, tile: tile))
        // The window fills another tile for a while, so no check runs there.
        checks.keeper.assigned(7, tile: Rect(0, 0, 800, 600))
        checks.keeper.assigned(7, tile: tile)
        #expect(!checks.keeper.isInPlace(7, frame: wide, tile: tile))
    }

    @Test func aWindowThatLeftTheTreeStartsOverInTheSameTile() {
        let checks = Checks()
        _ = checks.check(wide, tile: tile)
        _ = checks.check(wide, tile: tile)
        #expect(checks.keeper.isInPlace(7, frame: wide, tile: tile))
        checks.keeper.leftTile(7)
        #expect(!checks.keeper.isInPlace(7, frame: wide, tile: tile))
        #expect(checks.check(wide, tile: tile) == .place)
    }

    @Test func aWindowThatLeavesItsTileAgainAndAgainStaysWhereItIs() {
        let checks = Checks()
        _ = checks.check(tile, tile: tile)
        for step in 0 ..< TileKeeper.maxAttempts {
            // A new frame every time, so no answer repeats.
            #expect(checks.check(Rect(900 - Double(step) * 10, 50, 475, 1274), tile: tile) == .place)
        }
        let last = Rect(800, 50, 475, 1274)
        #expect(checks.check(last, tile: tile) == .givesUp)
        #expect(checks.keeper.isInPlace(7, frame: last, tile: tile))
    }

    @Test func triesFromLongAgoDoNotCount() {
        let checks = Checks()
        _ = checks.check(tile, tile: tile)
        for step in 0 ..< TileKeeper.maxAttempts {
            #expect(checks.check(Rect(900 - Double(step) * 10, 50, 475, 1274), tile: tile, sinceSet: 60) == .place)
        }
        checks.now += 60
        #expect(checks.check(Rect(800, 50, 475, 1274), tile: tile, sinceSet: 60) == .place)
    }

    @Test func eachTryWaitsLongerForTheWindow() {
        let checks = Checks()
        let first = checks.keeper.settleTime(7, tile: tile)
        _ = checks.check(old, tile: tile)
        let second = checks.keeper.settleTime(7, tile: tile)
        #expect(second > first)
        // A new tile starts over.
        #expect(checks.keeper.settleTime(7, tile: Rect(0, 0, 100, 100)) == first)
    }

    @Test func forgettingAWindowDropsItsFrame() {
        let checks = emulatorChecks()
        checks.keeper.forget(7)
        #expect(!checks.keeper.isInPlace(7, frame: fitted, tile: tile))
    }
}
