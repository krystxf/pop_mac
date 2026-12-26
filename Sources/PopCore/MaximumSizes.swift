import Foundation

/// Learns how wide or tall a window can get, from windows that leave part of their tile empty.
///
/// System Settings has a maximum width, for example. In a wider tile it stays as wide as it can get,
/// and the rest of the tile stays empty. Once Pop Mac knows that width, the layout gives the window
/// no more than that, and the other windows of its tree share the rest.
///
/// A window that fills its tile's height exactly and is narrower than the tile may keep an aspect
/// ratio, like the Android emulator: in a taller tile, it gets wider. So its maximum width counts only
/// for tiles of that height. A window that does not take its tile's height, because it is shorter or
/// taller, is as wide as it gets in a tile of any height, like the iOS Simulator, which keeps its size.
/// The same goes for heights.
public struct MaximumSizes {
    /// How far, in points, two lengths can be apart and still match.
    static let tolerance: Double = 2

    /// How far, in points, a window can stick out of its tile and still count as in it.
    /// System Settings is a few points taller than its tile, for example.
    static let slack: Double = 8

    /// How much of its tile a window must leave empty to count as smaller. A terminal that
    /// rounds its size to whole character cells leaves less than this, and keeps its tile.
    public static let minimumGap: Double = 32

    /// How many tile depths a window's maximum is kept for, along each axis.
    static let depthsKept = 4

    /// The maximum length of a window along one axis.
    struct Limit {
        /// The length in a tile of any depth.
        var any: Double?
        /// True if `any` is a length that the window chose itself. It keeps that length in any tile,
        /// even in a smaller one.
        var own = false
        /// The lengths in tiles of some depths, the latest last.
        var atDepth: [(depth: Double, length: Double)] = []

        func length(atDepth depth: Double) -> Double? {
            if own { return any }
            let here = atDepth.last { abs($0.depth - depth) <= MaximumSizes.tolerance }?.length
            guard let here, let any else { return here ?? any }
            return min(here, any)
        }

        /// Records a length, for tiles of `depth`, or of any depth. Returns true if it is new.
        mutating func record(_ length: Double, depth: Double?) -> Bool {
            let t = MaximumSizes.tolerance
            guard let depth else {
                if let any, abs(any - length) <= t { return false }
                any = length
                own = false
                return true
            }
            if let known = self.length(atDepth: depth), abs(known - length) <= t { return false }
            own = false
            atDepth.removeAll { abs($0.depth - depth) <= t }
            atDepth.append((depth, length))
            if atDepth.count > MaximumSizes.depthsKept { atDepth.removeFirst() }
            return true
        }

        /// Forgets the length for tiles of `depth` if `length` goes past it. Returns true if it did.
        mutating func forget(past length: Double, depth: Double) -> Bool {
            let t = MaximumSizes.tolerance
            let count = atDepth.count
            atDepth.removeAll { abs($0.depth - depth) <= t && length > $0.length + t }
            guard let any, length > any + t else { return atDepth.count < count }
            self.any = nil
            own = false
            return true
        }

        /// Takes the length that the mouse gave the window in a tile of `depth`.
        ///
        /// A length that the window `chose` itself becomes its own. A length for tiles of any depth
        /// becomes the new one: such a window keeps its own length. Other lengths that the window
        /// went past are forgotten.
        mutating func resize(to length: Double, depth: Double, chosen: Bool) {
            if chosen {
                any = length
                own = true
                atDepth.removeAll()
                return
            }
            guard any != nil else {
                _ = forget(past: length, depth: depth)
                return
            }
            any = length
            atDepth.removeAll { length > $0.length + MaximumSizes.tolerance }
        }

        var isEmpty: Bool { any == nil && atDepth.isEmpty }
    }

    private var widths: [WindowID: Limit] = [:]
    private var heights: [WindowID: Limit] = [:]

    public init() {}

    /// Learns from a window that kept a smaller frame than its tile. Returns true if a maximum is new.
    ///
    /// A window that is narrower than its tile, and lies in the tile across its width, cannot get wider
    /// in a tile of this height, or of any height if it does not take the tile's height.
    /// The same goes for the height. A window whose center is off its tile is ignored:
    /// its app has not moved it yet.
    public mutating func learn(_ id: WindowID, frame: Rect, tile: Rect) -> Bool {
        guard tile.inset(by: -Self.slack).contains(frame.center) else { return false }
        var learned = false
        if frame.width <= tile.width - Self.minimumGap, Self.within(frame.x, frame.maxX, tile.x, tile.maxX) {
            let fillsHeight = abs(frame.height - tile.height) <= Self.tolerance
            learned = widths[id, default: Limit()].record(frame.width, depth: fillsHeight ? tile.height : nil) || learned
        }
        if frame.height <= tile.height - Self.minimumGap, Self.within(frame.y, frame.maxY, tile.y, tile.maxY) {
            let fillsWidth = abs(frame.width - tile.width) <= Self.tolerance
            learned = heights[id, default: Limit()].record(frame.height, depth: fillsWidth ? tile.width : nil) || learned
        }
        return learned
    }

    /// The largest length that the window takes along an axis, if it is known for a tile of `depth` across the axis.
    ///
    /// - Parameter horizontal: True for the width in a tile of the height `depth`, false for the height in a tile of the width `depth`.
    public func maximumLength(_ id: WindowID, horizontal: Bool, depth: Double) -> Double? {
        (horizontal ? widths : heights)[id]?.length(atDepth: depth)
    }

    /// The frame to ask of a window in `tile`: the tile, no wider or taller than the window gets,
    /// at the tile's top-left corner. A length that the window chose itself stays, even if the tile
    /// is smaller.
    ///
    /// A window asked for a size that it does not take fights the layout. The iOS Simulator goes back
    /// to its own frame a moment after each such size, so it jumped around while it glided to its tile.
    public func fit(_ id: WindowID, in tile: Rect) -> Rect {
        var frame = tile
        if let width = maximumLength(id, horizontal: true, depth: tile.height), width < frame.width || widths[id]?.own == true {
            frame.width = width
        }
        if let height = maximumLength(id, horizontal: false, depth: tile.width), height < frame.height || heights[id]?.own == true {
            frame.height = height
        }
        return frame
    }

    /// Forgets a maximum that the window went past, as when its app was slow to grow it,
    /// or the mouse made it larger. Returns true if there was one.
    @discardableResult
    public mutating func observe(_ id: WindowID, frame: Rect, tile: Rect) -> Bool {
        var forgot = false
        if var limit = widths[id] {
            forgot = limit.forget(past: frame.width, depth: tile.height)
            widths[id] = limit.isEmpty ? nil : limit
        }
        if var limit = heights[id] {
            forgot = limit.forget(past: frame.height, depth: tile.width) || forgot
            heights[id] = limit.isEmpty ? nil : limit
        }
        return forgot
    }

    /// Takes the frame that the mouse gave a window, in place of the tile `tile`.
    ///
    /// The width or height that the window `chose` itself, as `Geom.sidesChosenByTheWindow` finds,
    /// becomes its own. A window that keeps its own width or height in a tile of any depth keeps the
    /// new one. The mouse is how the iOS Simulator changes its size: when Pop Mac did not know the new
    /// size, it asked the Simulator for its whole tile, and the Simulator jumped back to where it had
    /// been. Other maximums are forgotten if the window went past them, as in `observe`.
    public mutating func resized(_ id: WindowID, frame: Rect, tile: Rect, chosen: (width: Bool, height: Bool) = (false, false)) {
        var width = widths[id] ?? Limit()
        width.resize(to: frame.width, depth: tile.height, chosen: chosen.width)
        widths[id] = width.isEmpty ? nil : width
        var height = heights[id] ?? Limit()
        height.resize(to: frame.height, depth: tile.width, chosen: chosen.height)
        heights[id] = height.isEmpty ? nil : height
    }

    /// Forgets the window, which closed.
    public mutating func forget(_ id: WindowID) {
        widths.removeValue(forKey: id)
        heights.removeValue(forKey: id)
    }

    /// True if the first range lies in the second one, give or take the slack.
    private static func within(_ a: Double, _ aEnd: Double, _ b: Double, _ bEnd: Double) -> Bool {
        a >= b - slack && aEnd <= bEnd + slack
    }
}
