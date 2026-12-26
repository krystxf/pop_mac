import AppKit
@preconcurrency import ApplicationServices
import os
import PopCore

/// Moves windows to new frames in small steps, so that they glide instead of jump.
///
/// Accessibility calls wait for the window's app, so each app gets its own queue:
/// a slow app slows only its own windows, and never the main thread. Each step
/// takes its frame from the clock, so a late step skips ahead, and every
/// animation ends on time.
///
/// A move is cheap, but a resize makes the app lay out the window again, and some
/// apps take tens of milliseconds for it. The animator measures each app's resizes.
/// A window of a slow app keeps one size while it slides, and takes its final size
/// at the end, so its motion stays smooth.
final class WindowAnimator: @unchecked Sendable {
    private struct Animation {
        let serial: Int
        let element: AXUIElement
        let pid: pid_t
        let from: Rect
        let to: Rect
        let start: CFTimeInterval
        let duration: Double
        /// The frame of the last step.
        var current: Rect
        /// The size that the window keeps while it slides, once its app turned out to be slow to resize.
        var heldSize: Size?
        /// The width and the height that the window kept on the way, so they stay until the end.
        var keptWidth: Double?
        var keptHeight: Double?
        /// True once a resize step showed whether the window takes new widths, or new heights.
        var checkedWidth = false
        var checkedHeight = false
        let done: @MainActor () -> Void

        var keepsSize: Bool { keptWidth != nil || keptHeight != nil }

        /// The frame that the window lands on if it keeps the width or height it kept on the way.
        var landing: Rect {
            Rect(to.x, to.y, keptWidth ?? to.width, keptHeight ?? to.height)
        }
    }

    private struct State {
        var animations: [WindowID: Animation] = [:]
        /// Apps whose queue is stepping their windows.
        var running = Set<pid_t>()
        var serial = 0
        /// How long each app takes for a resize, in seconds, averaged over its recent resizes.
        var resizeTime: [pid_t: Double] = [:]
        /// Runs on the main thread when a gliding window turns out to keep its width or height.
        var sizeKept: (@MainActor (WindowID) -> Void)?
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    /// One serial queue per app. Only the main thread uses this dictionary.
    private var queues: [pid_t: DispatchQueue] = [:]
    /// The time between two steps: one frame of a 120 Hz display.
    private static let stepInterval = 1.0 / 120
    /// A resize that takes longer than this leaves too few steps for a smooth glide.
    private static let slowResize = 0.02

    /// Moves `window` from `from` to `to`.
    ///
    /// A window that is still moving starts from where it is now. `done` runs on the
    /// main thread when the window arrives, unless a newer animation replaced this one.
    /// A duration of zero moves the window at once, but still off the main thread.
    @MainActor
    func animate(
        _ window: ManagedWindow, from: Rect, to: Rect, duration: Double = Motion.duration,
        done: @escaping @MainActor () -> Void
    ) {
        let pid = window.pid
        let start = state.withLockUnchecked { state -> Bool in
            state.serial += 1
            let previous = state.animations[window.id]
            let from = previous?.current ?? from
            var animation = Animation(
                serial: state.serial, element: window.element, pid: pid, from: from, to: to,
                start: CACurrentMediaTime(), duration: duration, current: from, heldSize: nil, done: done
            )
            // What the window showed on the way to its last target holds on the way to this one.
            if let previous {
                animation.keptWidth = previous.keptWidth
                animation.keptHeight = previous.keptHeight
                animation.checkedWidth = previous.checkedWidth
                animation.checkedHeight = previous.checkedHeight
            }
            state.animations[window.id] = animation
            return state.running.insert(pid).inserted
        }
        guard start else { return }

        let queue = queues[pid] ?? DispatchQueue(label: "dev.krystof.popmac.animate.\(pid)", qos: .userInteractive)
        queues[pid] = queue
        let app = window.appElement
        queue.async { self.run(pid, app: app) }
    }

    /// Stops a window where it is. Its `done` does not run.
    @MainActor
    func cancel(_ id: WindowID) {
        state.withLockUnchecked { _ = $0.animations.removeValue(forKey: id) }
    }

    /// The frame that a moving window goes to, or nil if it is not moving.
    @MainActor
    func target(of id: WindowID) -> Rect? {
        state.withLockUnchecked { $0.animations[id]?.to }
    }

    /// The frame that a moving window lands on: its target, but with the width or height that
    /// the window kept on the way. Nil if it is not moving.
    @MainActor
    func landing(of id: WindowID) -> Rect? {
        state.withLockUnchecked { $0.animations[id]?.landing }
    }

    /// Sets what runs on the main thread when a gliding window turns out to keep its width or height.
    @MainActor
    func onSizeKept(_ handler: @escaping @MainActor (WindowID) -> Void) {
        state.withLockUnchecked { $0.sizeKept = handler }
    }

    /// Steps every animation of one app until none is left.
    private func run(_ pid: pid_t, app: AXUIElement) {
        // While this is on, some apps animate each frame change themselves and fall behind.
        let enhanced: Bool = AX.get(app, "AXEnhancedUserInterface") ?? false
        if enhanced { AX.set(app, "AXEnhancedUserInterface", kCFBooleanFalse) }
        defer { if enhanced { AX.set(app, "AXEnhancedUserInterface", kCFBooleanTrue) } }

        while true {
            let now = CACurrentMediaTime()
            let batch = state.withLockUnchecked { state -> [(WindowID, Animation)] in
                let batch = state.animations.filter { $0.value.pid == pid }
                if batch.isEmpty { state.running.remove(pid) }
                return Array(batch)
            }
            guard !batch.isEmpty else { return }

            let slowApp = state.withLockUnchecked { ($0.resizeTime[pid] ?? 0) > Self.slowResize }
            var finished: [@MainActor () -> Void] = []
            for (id, var animation) in batch {
                // Skip a window that was stopped or got a new target meanwhile.
                guard state.withLockUnchecked({ $0.animations[id]?.serial == animation.serial }) else { continue }
                let progress = animation.duration > 0 ? min(1, (now - animation.start) / animation.duration) : 1
                var rect = progress >= 1 ? animation.to : mix(animation.from, animation.to, Motion.ease(progress))
                var keptSize = false
                if progress >= 1 {
                    // A window that kept its size lands with it. Asked for the target's size, the iOS Simulator
                    // refuses it, and centres itself in it a moment later, after its position was set.
                    let landsWithItsSize = animation.keepsSize && stillKeepsSize(animation)
                    AX.setFrame(animation.element, landsWithItsSize ? animation.landing : rect)
                } else {
                    if slowApp, animation.heldSize == nil, rect.size != animation.from.size {
                        animation.heldSize = heldSize(animation)
                    }
                    if let size = animation.heldSize {
                        rect.width = size.width
                        rect.height = size.height
                    }
                    if let width = animation.keptWidth { rect.width = width }
                    if let height = animation.keptHeight { rect.height = height }
                    if let time = step(animation.element, from: animation.current, to: rect) {
                        learn(time, of: pid)
                        keptSize = checkSize(&animation, step: &rect)
                    } else if animation.keepsSize, rect.x == animation.current.x, rect.y == animation.current.y {
                        // Puts back a window that centred itself in a size it refused, a moment after it was sent.
                        AX.setPosition(animation.element, CGPoint(x: rect.x, y: rect.y))
                    }
                }

                let done = state.withLockUnchecked { state -> (@MainActor () -> Void)? in
                    guard state.animations[id]?.serial == animation.serial else { return nil }
                    if progress >= 1 { return state.animations.removeValue(forKey: id)?.done }
                    state.animations[id]?.current = rect
                    state.animations[id]?.heldSize = animation.heldSize
                    state.animations[id]?.keptWidth = animation.keptWidth
                    state.animations[id]?.keptHeight = animation.keptHeight
                    state.animations[id]?.checkedWidth = animation.checkedWidth
                    state.animations[id]?.checkedHeight = animation.checkedHeight
                    guard keptSize, let handler = state.sizeKept else { return nil }
                    return { handler(id) }
                }
                if let done { finished.append(done) }
            }

            if !finished.isEmpty {
                DispatchQueue.main.async { MainActor.assumeIsolated { finished.forEach { $0() } } }
            }
            let wait = Self.stepInterval - (CACurrentMediaTime() - now)
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        }
    }

    /// Sets only what changed since the last step. Returns how long the resize took, if there was one.
    ///
    /// A window that moves down takes its size first. Moved first, its bottom edge would be
    /// below the screen for a moment, and macOS does not shrink a window all the way there.
    private func step(_ element: AXUIElement, from: Rect, to: Rect) -> Double? {
        let moves = to.x != from.x || to.y != from.y
        let sizeFirst = to.y > from.y
        if moves, !sizeFirst {
            AX.setPosition(element, CGPoint(x: to.x, y: to.y))
        }
        var time: Double?
        if to.size != from.size {
            let start = CACurrentMediaTime()
            AX.setSize(element, CGSize(width: to.width, height: to.height))
            time = CACurrentMediaTime() - start
        }
        if moves, sizeFirst {
            AX.setPosition(element, CGPoint(x: to.x, y: to.y))
        }
        return time
    }

    /// Checks a resize step of a glide. Returns true if the window turned out to keep its width or height.
    ///
    /// A side is checked at the first step that asks for a length `MaximumSizes.minimumGap` or more
    /// away from where the glide started: a terminal rounds a smaller change to whole character cells,
    /// and would look as if it kept its size. A window that kept a side keeps it until the end of the
    /// glide, and is not asked for another length on that side again. The iOS Simulator keeps its own
    /// size, and centres itself in each size that it is sent, so it jumped at every step.
    private func checkSize(_ animation: inout Animation, step rect: inout Rect) -> Bool {
        let from = animation.from
        let checksWidth = !animation.checkedWidth && abs(rect.width - from.width) >= MaximumSizes.minimumGap
        let checksHeight = !animation.checkedHeight && abs(rect.height - from.height) >= MaximumSizes.minimumGap
        guard checksWidth || checksHeight, let size = AX.size(animation.element) else { return false }
        var kept = false
        if checksWidth {
            animation.checkedWidth = true
            if abs(size.width - from.width) <= 1 {
                animation.keptWidth = from.width
                rect.width = from.width
                kept = true
            }
        }
        if checksHeight {
            animation.checkedHeight = true
            if abs(size.height - from.height) <= 1 {
                animation.keptHeight = from.height
                rect.height = from.height
                kept = true
            }
        }
        if kept { AX.setPosition(animation.element, CGPoint(x: rect.x, y: rect.y)) }
        return kept
    }

    /// True if a window that kept its size on the way still has it. An app that takes sizes a moment
    /// after they are sent has taken one since, and gets the whole target.
    private func stillKeepsSize(_ animation: Animation) -> Bool {
        guard let size = AX.size(animation.element) else { return true }
        return (animation.keptWidth.map { abs(size.width - $0) <= 1 } ?? true)
            && (animation.keptHeight.map { abs(size.height - $0) <= 1 } ?? true)
    }

    /// The size that a window of a slow app keeps while it slides.
    ///
    /// At the start, it is the smaller of the two sizes on each side, so the window
    /// never covers more than at either end. Later, it is the size the window has now.
    private func heldSize(_ animation: Animation) -> Size {
        guard animation.current == animation.from else { return animation.current.size }
        return Size(width: min(animation.from.width, animation.to.width), height: min(animation.from.height, animation.to.height))
    }

    /// Updates an app's average resize time.
    private func learn(_ time: Double, of pid: pid_t) {
        state.withLockUnchecked { state in
            let average = state.resizeTime[pid] ?? time
            state.resizeTime[pid] = average * 0.7 + time * 0.3
        }
    }

    /// The frame `progress` of the way from `a` to `b`, on whole points.
    private func mix(_ a: Rect, _ b: Rect, _ progress: Double) -> Rect {
        func value(_ a: Double, _ b: Double) -> Double { a + (b - a) * progress }
        return Rect(value(a.x, b.x), value(a.y, b.y), value(a.width, b.width), value(a.height, b.height)).rounded()
    }
}

private extension Rect {
    var size: Size { Size(width: width, height: height) }
}
