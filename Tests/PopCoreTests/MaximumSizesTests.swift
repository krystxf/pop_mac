@testable import PopCore
import Testing

struct MaximumSizesTests {
    var sizes = MaximumSizes()
    let tile = Rect(0, 0, 1000, 800)

    /// Learns from a frame. The result goes through a function, which `#expect` can call.
    private mutating func learn(_ id: WindowID, frame: Rect, tile: Rect) -> Bool {
        sizes.learn(id, frame: frame, tile: tile)
    }

    @Test mutating func learnsTheWidthOfAWindowThatFillsItsTileHeight() {
        #expect(learn(1, frame: Rect(0, 0, 600, 800), tile: tile))
        #expect(sizes.maximumLength(1, horizontal: true, depth: 800) == 600)
        #expect(sizes.maximumLength(1, horizontal: false, depth: 1000) == nil)
        // The same answer again is nothing new.
        #expect(!learn(1, frame: Rect(0, 0, 601, 800), tile: tile))
    }

    @Test mutating func aWindowThatFillsItsTileHeightKeepsItsWidthForThatHeight() {
        // A window that keeps an aspect ratio gets wider in a taller tile.
        #expect(learn(1, frame: Rect(0, 0, 600, 800), tile: tile))
        #expect(sizes.maximumLength(1, horizontal: true, depth: 801) == 600)
        #expect(sizes.maximumLength(1, horizontal: true, depth: 500) == nil)
    }

    @Test mutating func aWindowAFewPointsTallerThanItsTileKeepsItsWidthInAnyTile() {
        // System Settings is a few points taller than its tile. It does not take the tile's height.
        #expect(learn(1, frame: Rect(0, 0, 736, 808), tile: tile))
        #expect(sizes.maximumLength(1, horizontal: true, depth: 800) == 736)
        #expect(sizes.maximumLength(1, horizontal: true, depth: 500) == 736)
    }

    @Test mutating func aWindowSmallerAlongBothSidesKeepsItsSizeInAnyTile() {
        // The iOS Simulator keeps its size, whatever the size of its tile.
        #expect(learn(1, frame: Rect(0, 0, 448, 600), tile: tile))
        #expect(sizes.maximumLength(1, horizontal: true, depth: 1400) == 448)
        #expect(sizes.maximumLength(1, horizontal: false, depth: 2500) == 600)
        #expect(!learn(1, frame: Rect(0, 0, 448, 600), tile: Rect(0, 0, 2500, 1400)))
    }

    @Test mutating func aWindowThatSticksOutOfItsTileKeepsItsWidthInAnyTile() {
        #expect(learn(1, frame: Rect(0, 0, 736, 900), tile: tile))
        #expect(sizes.maximumLength(1, horizontal: true, depth: 500) == 736)
    }

    @Test mutating func keepsAWidthForSeveralHeights() {
        #expect(learn(1, frame: Rect(0, 0, 600, 800), tile: tile))
        #expect(learn(1, frame: Rect(0, 0, 450, 600), tile: Rect(0, 0, 1000, 600)))
        #expect(sizes.maximumLength(1, horizontal: true, depth: 800) == 600)
        #expect(sizes.maximumLength(1, horizontal: true, depth: 600) == 450)
    }

    @Test mutating func learnsTheHeightOfAWindowThatFillsItsTileWidth() {
        #expect(learn(1, frame: Rect(0, 0, 1000, 500), tile: tile))
        #expect(sizes.maximumLength(1, horizontal: false, depth: 1000) == 500)
        #expect(sizes.maximumLength(1, horizontal: true, depth: 800) == nil)
    }

    @Test mutating func ignoresASmallGap() {
        // A terminal rounds its width to whole character cells.
        #expect(!learn(1, frame: Rect(0, 0, 990, 800), tile: tile))
    }

    @Test mutating func ignoresAWindowOffItsTile() {
        // Its app has not moved it to the tile yet.
        #expect(!learn(1, frame: Rect(600, 0, 600, 800), tile: tile))
        #expect(!learn(1, frame: Rect(2000, 0, 600, 800), tile: tile))
    }

    @Test mutating func forgetsAMaximumThatTheWindowWentPast() {
        #expect(learn(1, frame: Rect(0, 0, 600, 800), tile: tile))
        let inPlace = sizes.observe(1, frame: Rect(0, 0, 600, 800), tile: Rect(0, 0, 600, 800))
        #expect(!inPlace)
        let wentPast = sizes.observe(1, frame: Rect(0, 0, 900, 800), tile: Rect(0, 0, 600, 800))
        #expect(wentPast)
        #expect(sizes.maximumLength(1, horizontal: true, depth: 800) == nil)
    }

    @Test mutating func forgetsTheSizeOfAWindowThatTheMouseMadeLarger() {
        #expect(learn(1, frame: Rect(0, 0, 448, 600), tile: tile))
        sizes.observe(1, frame: Rect(0, 0, 674, 790), tile: Rect(0, 0, 448, 800))
        #expect(sizes.maximumLength(1, horizontal: true, depth: 800) == nil)
        #expect(sizes.maximumLength(1, horizontal: false, depth: 448) == nil)
    }

    @Test mutating func aWindowThatKeepsItsSizeKeepsTheSizeThatTheMouseGaveIt() {
        // The iOS Simulator, made larger and then smaller with the mouse, in a tile as tall as the display.
        let display = Rect(4, 48, 2040, 1278)
        #expect(learn(1, frame: Rect(4, 48, 518, 1100), tile: display))
        sizes.resized(1, frame: Rect(4, 48, 588, 1241), tile: Rect(4, 48, 518, 1278))
        #expect(sizes.fit(1, in: Rect(4, 48, 588, 1278)) == Rect(4, 48, 588, 1241))
        sizes.resized(1, frame: Rect(4, 48, 468, 1001), tile: Rect(4, 48, 588, 1278))
        #expect(sizes.fit(1, in: Rect(4, 48, 468, 1278)) == Rect(4, 48, 468, 1001))
        #expect(sizes.fit(1, in: display) == Rect(4, 48, 468, 1001))
    }

    @Test mutating func aMouseResizeForgetsAMaximumForOneDepthThatTheWindowWentPast() {
        #expect(learn(1, frame: Rect(0, 0, 600, 800), tile: tile))
        sizes.resized(1, frame: Rect(0, 0, 700, 800), tile: Rect(0, 0, 600, 800))
        #expect(sizes.maximumLength(1, horizontal: true, depth: 800) == nil)
    }

    @Test mutating func aMouseResizeDropsSmallerMaximumsOfAWindowThatKeepsItsSize() {
        #expect(learn(1, frame: Rect(0, 0, 600, 800), tile: tile))
        #expect(learn(1, frame: Rect(0, 0, 500, 700), tile: tile))
        sizes.resized(1, frame: Rect(0, 0, 650, 700), tile: Rect(0, 0, 500, 800))
        #expect(sizes.maximumLength(1, horizontal: true, depth: 800) == 650)
        #expect(sizes.maximumLength(1, horizontal: true, depth: 500) == 650)
    }

    @Test mutating func aMouseResizeLearnsNothingNew() {
        sizes.resized(1, frame: Rect(0, 0, 600, 700), tile: tile)
        #expect(sizes.fit(1, in: tile) == tile)
    }

    @Test mutating func aHeightThatTheWindowChoseStaysInATallerTile() {
        // The iOS Simulator, made smaller by its right edge: it chose its height, and gets only that.
        sizes.resized(1, frame: Rect(4, 199, 455, 975), tile: Rect(4, 48, 611, 1278), chosen: (false, true))
        #expect(sizes.fit(1, in: Rect(4, 48, 455, 1278)) == Rect(4, 48, 455, 975))
        #expect(sizes.maximumLength(1, horizontal: false, depth: 2040) == 975)
        #expect(sizes.maximumLength(1, horizontal: true, depth: 1278) == nil)
    }

    @Test mutating func aHeightThatTheWindowChoseStaysInAShorterTile() {
        // The iOS Simulator as large as it gets is taller than the display's work area. Asked for less,
        // it went back to its own frame, and Pop Mac asked again.
        sizes.resized(1, frame: Rect(4, 45, 611, 1285), tile: Rect(4, 48, 455, 1278), chosen: (false, true))
        #expect(sizes.fit(1, in: Rect(4, 48, 611, 1278)) == Rect(4, 48, 611, 1285))
    }

    @Test mutating func aWindowThatGoesPastTheHeightItChoseGetsItsTileAgain() {
        sizes.resized(1, frame: Rect(4, 199, 455, 975), tile: Rect(4, 48, 611, 1278), chosen: (false, true))
        sizes.observe(1, frame: Rect(4, 48, 455, 1100), tile: Rect(4, 48, 455, 1278))
        #expect(sizes.fit(1, in: Rect(4, 48, 455, 1278)) == Rect(4, 48, 455, 1278))
    }

    @Test mutating func aWindowThatAnswersWithAnotherHeightNoLongerKeepsTheOneItChose() {
        sizes.resized(1, frame: Rect(4, 45, 611, 1285), tile: Rect(4, 48, 455, 1278), chosen: (false, true))
        #expect(learn(1, frame: Rect(4, 48, 300, 600), tile: Rect(4, 48, 1000, 1278)))
        #expect(sizes.fit(1, in: Rect(4, 48, 1000, 500)) == Rect(4, 48, 300, 500))
    }

    @Test mutating func keepsAMaximumWhenTheWindowIsWiderInATallerTile() {
        #expect(learn(1, frame: Rect(0, 0, 600, 800), tile: tile))
        sizes.observe(1, frame: Rect(0, 0, 750, 1000), tile: Rect(0, 0, 1000, 1000))
        #expect(sizes.maximumLength(1, horizontal: true, depth: 800) == 600)
    }

    @Test mutating func forgettingAWindowDropsItsMaximums() {
        #expect(learn(1, frame: Rect(0, 0, 600, 700), tile: tile))
        sizes.forget(1)
        #expect(sizes.maximumLength(1, horizontal: true, depth: 800) == nil)
        #expect(sizes.maximumLength(1, horizontal: false, depth: 1000) == nil)
    }

    @Test func aWindowWithoutAMaximumGetsItsWholeTile() {
        #expect(sizes.fit(1, in: tile) == tile)
    }

    @Test mutating func aWindowThatKeepsItsSizeGetsThatSizeAtTheTopLeftOfAnyTile() {
        // The iOS Simulator, alone on a display: it is asked for its own size, not for the display.
        #expect(learn(1, frame: Rect(30, 60, 612, 1287), tile: Rect(0, 0, 2560, 1410)))
        #expect(sizes.fit(1, in: Rect(-259, -1410, 2560, 1410)) == Rect(-259, -1410, 612, 1287))
        #expect(sizes.fit(1, in: Rect(100, 50, 1000, 1400)) == Rect(100, 50, 612, 1287))
    }

    @Test mutating func aMaximumWidthForOneHeightFitsOnlyTilesOfThatHeight() {
        #expect(learn(1, frame: Rect(0, 0, 600, 800), tile: tile))
        #expect(sizes.fit(1, in: Rect(10, 20, 1200, 800)) == Rect(10, 20, 600, 800))
        #expect(sizes.fit(1, in: Rect(10, 20, 1200, 1000)) == Rect(10, 20, 1200, 1000))
    }

    @Test mutating func aTileSmallerThanTheWindowsMaximumStaysWhole() {
        #expect(learn(1, frame: Rect(0, 0, 612, 700), tile: tile))
        #expect(sizes.fit(1, in: Rect(0, 0, 500, 600)) == Rect(0, 0, 500, 600))
    }
}
