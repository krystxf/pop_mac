@testable import PopCore
import Testing

struct OwnSizesTests {
    /// The tile and the frame of an Android emulator with a Pixel 7 device.
    let tile = Rect(1126, 50, 475, 1274)
    let fitted = Rect(1126, 50, 474, 1082)

    // `#expect` cannot call a mutating method, so the answers are kept in constants first.

    @Test func aWindowThatAnswersItsTileWithASmallerFrameKeepsIt() {
        var sizes = OwnSizes()
        // The emulator shrinks about half a second after Pop Mac sized it.
        let kept = sizes.keeps(7, frame: fitted, tile: tile, sinceSet: 0.8)
        #expect(kept)
        #expect(sizes.isInPlace(7, frame: fitted, tile: tile))
        // Rounding moves the frame by a point.
        #expect(sizes.isInPlace(7, frame: Rect(1126, 50, 475, 1083), tile: tile))
        // Other windows are not affected.
        #expect(!sizes.isInPlace(8, frame: fitted, tile: tile))
    }

    @Test func aWindowInItsWholeTileKeepsNothing() {
        var sizes = OwnSizes()
        _ = sizes.keeps(7, frame: fitted, tile: tile, sinceSet: 0.8)
        let kept = sizes.keeps(7, frame: tile, tile: tile, sinceSet: 0.8)
        #expect(!kept)
        #expect(!sizes.isInPlace(7, frame: fitted, tile: tile))
    }

    @Test func aWindowThatLeavesItsTileSnapsBack() {
        var sizes = OwnSizes()
        let taller = sizes.keeps(7, frame: Rect(1126, 50, 475, 1400), tile: tile, sinceSet: 0.8)
        #expect(!taller)
        let partlyOutside = Rect(1000, 50, 474, 1082)
        let outside = sizes.keeps(7, frame: partlyOutside, tile: tile, sinceSet: 0.8)
        #expect(!outside)
        #expect(!sizes.isInPlace(7, frame: partlyOutside, tile: tile))
    }

    @Test func aKeptWindowThatCrossesTheEdgeOfItsTileSnapsBack() {
        var sizes = OwnSizes()
        // Two points left of the tile still counts as inside it.
        let atEdge = Rect(1124, 50, 474, 1082)
        let kept = sizes.keeps(7, frame: atEdge, tile: tile, sinceSet: 0.8)
        #expect(kept)
        // Two more points are near the kept frame, but outside the tile.
        let outside = Rect(1122, 50, 474, 1082)
        let keptOutside = sizes.keeps(7, frame: outside, tile: tile, sinceSet: 0.8)
        #expect(!keptOutside)
        #expect(!sizes.isInPlace(7, frame: outside, tile: tile))
        #expect(sizes.isInPlace(7, frame: atEdge, tile: tile))
    }

    @Test func aWindowThatShrinksLongAfterPopMacSizedItSnapsBack() {
        var sizes = OwnSizes()
        let kept = sizes.keeps(7, frame: fitted, tile: tile, sinceSet: OwnSizes.answerTime + 1)
        #expect(!kept)
    }

    @Test func aWindowThatKeepsItsOwnSizeMayChangeItInTheSameTile() {
        var sizes = OwnSizes()
        _ = sizes.keeps(7, frame: fitted, tile: tile, sinceSet: 0.8)
        // The device turns to landscape, long after Pop Mac sized the window.
        let landscape = Rect(1126, 50, 475, 240)
        let kept = sizes.keeps(7, frame: landscape, tile: tile, sinceSet: 60)
        #expect(kept)
        #expect(sizes.isInPlace(7, frame: landscape, tile: tile))
        #expect(!sizes.isInPlace(7, frame: fitted, tile: tile))
    }

    @Test func aNewTileNeedsANewAnswer() {
        var sizes = OwnSizes()
        _ = sizes.keeps(7, frame: fitted, tile: tile, sinceSet: 0.8)
        let wider = Rect(6, 50, 1595, 1274)
        // The window is still at its old frame, which the new tile does not keep.
        #expect(!sizes.isInPlace(7, frame: fitted, tile: wider))

        let fittedInWider = Rect(6, 50, 560, 1274)
        let late = sizes.keeps(7, frame: fittedInWider, tile: wider, sinceSet: 60)
        #expect(!late)
        let answer = sizes.keeps(7, frame: fittedInWider, tile: wider, sinceSet: 0.8)
        #expect(answer)
        #expect(sizes.isInPlace(7, frame: fittedInWider, tile: wider))
    }

    @Test func forgettingAWindowDropsItsFrame() {
        var sizes = OwnSizes()
        _ = sizes.keeps(7, frame: fitted, tile: tile, sinceSet: 0.8)
        sizes.forget(7)
        #expect(!sizes.isInPlace(7, frame: fitted, tile: tile))
    }
}
