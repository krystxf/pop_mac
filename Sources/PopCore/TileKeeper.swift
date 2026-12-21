import Foundation

/// Tracks windows that keep a size of their own inside their tile.
///
/// The Android emulator keeps the aspect ratio of its device, for example.
/// It answers a new size with a smaller one that fits the tile, about half a second later.
/// Pop Mac snapped such a window back to the whole tile, the window shrank again,
/// and the two did not stop.
///
/// A window that answers its tile with a smaller frame inside the tile keeps that frame.
/// The layout leaves the window alone while its tile and its frame stay the same.
public struct OwnSizes {
    /// How long after Pop Mac sized a window a change of the window counts as its answer.
    public static let answerTime: TimeInterval = 3

    /// How far, in points, a frame can be from another one and still match it.
    static let tolerance: Double = 2

    private var kept: [WindowID: (tile: Rect, frame: Rect)] = [:]

    public init() {}

    /// Decides about a tiled window that changed its own frame.
    ///
    /// `sinceSet` is the time since Pop Mac last sized the window.
    /// Returns true if the window keeps `frame` in `tile`, so it does not snap back.
    public mutating func keeps(_ id: WindowID, frame: Rect, tile: Rect, sinceSet: TimeInterval) -> Bool {
        if frame.approximatelyEquals(tile, tolerance: Self.tolerance) {
            kept.removeValue(forKey: id)
            return false
        }
        guard Self.fits(frame, in: tile) else { return false }
        // A window answers Pop Mac's size, or it already keeps its own size in this tile.
        guard sinceSet <= Self.answerTime || kept[id]?.tile == tile else { return false }
        kept[id] = (tile, frame)
        return true
    }

    /// True if the window is at the frame that it keeps in `tile`, so the layout does not move it.
    public func isInPlace(_ id: WindowID, frame: Rect, tile: Rect) -> Bool {
        guard let entry = kept[id], entry.tile == tile else { return false }
        // Near the kept frame is not enough: a window that crossed the tile's edge goes back.
        return frame.approximatelyEquals(entry.frame, tolerance: Self.tolerance) && Self.fits(frame, in: tile)
    }

    private static func fits(_ frame: Rect, in tile: Rect) -> Bool {
        tile.inset(by: -tolerance).contains(frame)
    }

    /// Forgets the window, which took its whole tile or closed.
    public mutating func forget(_ id: WindowID) {
        kept.removeValue(forKey: id)
    }
}
