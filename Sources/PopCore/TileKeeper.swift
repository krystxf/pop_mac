import Foundation

/// Decides what to do with a tiled window that is not at its tile.
///
/// Pop Mac compares each tiled window with its tile: after it moved the window, after the
/// window changed its frame, and from time to time. A window that is elsewhere goes to its
/// tile again, because most misses pass: an app that is busy, that still animates, or that
/// restores an old frame a moment after it opened a window.
///
/// Some windows never take their tile:
/// - A window with a minimum size stays larger than a small tile.
/// - A window with a size of its own stays smaller. The Android emulator keeps the aspect
///   ratio of its device: it takes the tile, and shrinks half a second later. A terminal
///   keeps whole rows and columns.
///
/// Such a window answers each new try with the same frame. After enough equal answers, it
/// keeps that frame, and Pop Mac leaves it alone while its tile stays the same.
/// One answer is not enough: an app that restores a window's old frame right after it opened
/// the window looks the same as the emulator the first time, and takes its tile the second time.
public struct TileKeeper {
    /// How long after Pop Mac sized a window a change of the window counts as its answer.
    public static let answerTime: TimeInterval = 3

    /// How far, in points, a frame can be from another one and still match it.
    static let tolerance: Double = 2

    /// How often a window goes to the same tile again before Pop Mac gives up.
    public static let maxAttempts = 5

    /// After this long without a try, a window that left its tile again is a new case.
    static let attemptsLifetime: TimeInterval = 30

    private struct Entry {
        var tile: Rect
        /// True once the window was seen in the whole tile, so the tile is not too small for it.
        var reached = false
        /// The frame that the window had when it last went to the tile again.
        var answer: Rect?
        /// How many times in a row the window answered a try with `answer`.
        var repeats = 0
        var attempts = 0
        var lastAttempt: TimeInterval = -.infinity
        /// The frame that the window keeps in this tile.
        var kept: Rect?
        /// True if `kept` is a size of the window's own inside the tile.
        var keepsOwnSize = false
    }

    private var entries: [WindowID: Entry] = [:]
    /// Windows that kept a size of their own before. Their first answer to a new tile counts.
    private var ownSizers = Set<WindowID>()

    public init() {}

    public enum Verdict: Equatable {
        /// The window is in its tile, or at the frame that it keeps there.
        case inPlace
        /// The window goes to its tile again.
        case place
        /// The window now keeps a smaller frame of its own inside the tile.
        case keepsOwnSize
        /// The window answers every try with the same frame outside the tile.
        /// A side that is longer than the tile's is the window's minimum.
        case refuses
        /// The window left the tile too often. It stays where it is until its tile changes.
        case givesUp
    }

    /// Decides about a tiled window with `frame`, whose tile is `tile`.
    ///
    /// - Parameters:
    ///   - sinceSet: The time from Pop Mac's last move of the window to the window's change.
    ///   - now: A monotonic time in seconds.
    public mutating func check(_ id: WindowID, frame: Rect, tile: Rect, sinceSet: TimeInterval, now: TimeInterval) -> Verdict {
        var entry = entries[id].flatMap { $0.tile == tile ? $0 : nil } ?? Entry(tile: tile)
        defer { entries[id] = entry }

        if frame.approximatelyEquals(tile, tolerance: Self.tolerance) {
            entry.reached = true
            entry.kept = nil
            entry.keepsOwnSize = false
            return .inPlace
        }
        let fits = Self.fits(frame, in: tile)
        // Near the kept frame is not enough for a size of its own: a window that crossed the tile's edge goes back.
        if let kept = entry.kept, frame.approximatelyEquals(kept, tolerance: Self.tolerance), fits || !entry.keepsOwnSize {
            return .inPlace
        }

        let answered = sinceSet <= Self.answerTime
        func keep() -> Verdict {
            entry.kept = frame
            entry.keepsOwnSize = true
            return .keepsOwnSize
        }
        // A window may change the size that it already keeps, as when the emulator's device turns.
        // A window that is known for a size of its own answers a new tile by taking it and then shrinking.
        if fits, entry.keepsOwnSize || (answered && entry.reached && ownSizers.contains(id)) { return keep() }

        let repeats = answered && entry.answer.map { frame.approximatelyEquals($0, tolerance: Self.tolerance) } == true
            ? entry.repeats + 1 : 0
        // A window that took the tile and shrank by itself twice has a size of its own.
        // A window that never took the tile may only be slow, so it needs one more equal answer.
        if fits, repeats >= (entry.reached ? 1 : 2) {
            if entry.reached { ownSizers.insert(id) }
            return keep()
        }
        // A window that took the tile before needs one more: its minimum grew, as when a sidebar opens.
        if !fits, repeats >= (entry.reached ? 2 : 1) {
            entry.kept = frame
            entry.keepsOwnSize = false
            return .refuses
        }

        if now - entry.lastAttempt > Self.attemptsLifetime { entry.attempts = 0 }
        entry.kept = nil
        entry.keepsOwnSize = false
        guard entry.attempts < Self.maxAttempts else {
            entry.kept = frame
            return .givesUp
        }
        entry.attempts += 1
        entry.lastAttempt = now
        entry.answer = frame
        entry.repeats = repeats
        return .place
    }

    /// True if the window is at the frame that it keeps in `tile`, so the layout does not move it.
    public func isInPlace(_ id: WindowID, frame: Rect, tile: Rect) -> Bool {
        guard let entry = entries[id], entry.tile == tile, let kept = entry.kept else { return false }
        return frame.approximatelyEquals(kept, tolerance: Self.tolerance) && (Self.fits(frame, in: tile) || !entry.keepsOwnSize)
    }

    /// True if `frame` is the size of its own that the window keeps in `tile`, and not a frame that
    /// it kept because it refused the tile.
    public func keepsOwnSize(_ id: WindowID, frame: Rect, tile: Rect) -> Bool {
        guard let entry = entries[id], entry.tile == tile, entry.keepsOwnSize, let kept = entry.kept else { return false }
        return frame.approximatelyEquals(kept, tolerance: Self.tolerance)
    }

    /// True if the window keeps a size of its own in `tile` and never took the tile.
    ///
    /// Its app may only have been too busy to resize it, so it is worth one more try later.
    public func neverTookTile(_ id: WindowID, tile: Rect) -> Bool {
        guard let entry = entries[id], entry.tile == tile else { return false }
        return entry.keepsOwnSize && !entry.reached
    }

    /// How long to wait after a move of the window to `tile` before its frame says something.
    ///
    /// Each try waits longer, so a slow app gets time before its answer counts as a refusal.
    public func settleTime(_ id: WindowID, tile: Rect) -> TimeInterval {
        let attempts = entries[id].flatMap { $0.tile == tile ? $0.attempts : nil } ?? 0
        let times: [TimeInterval] = [0.15, 0.4, 0.6, 1]
        return times[min(attempts, times.count - 1)]
    }

    private static func fits(_ frame: Rect, in tile: Rect) -> Bool {
        tile.inset(by: -tolerance).contains(frame)
    }

    /// Forgets what the window did in an earlier tile, now that its tile is `tile`.
    ///
    /// A window can get an earlier tile back later. What it did there the last time says nothing by then.
    public mutating func assigned(_ id: WindowID, tile: Rect) {
        if let entry = entries[id], entry.tile != tile { entries.removeValue(forKey: id) }
    }

    /// Forgets what the window did in its tile, after it left the tree.
    public mutating func leftTile(_ id: WindowID) {
        entries.removeValue(forKey: id)
    }

    /// Forgets the window, which closed.
    public mutating func forget(_ id: WindowID) {
        entries.removeValue(forKey: id)
        ownSizers.remove(id)
    }
}
