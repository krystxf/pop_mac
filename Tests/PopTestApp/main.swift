import AppKit

// A plain app with windows for the end-to-end tests to tile.
//
// It reads one command per line on stdin and answers with one line on stdout:
//
//     open <title> [floating]  opens a window and answers its window number. A floating window
//                              stays above the other windows, like a picture-in-picture window
//     close <title>            closes a window
//     focus <title>            makes the app active and the window key
//     sheet <title>            shows a sheet with the title "Sheet" on a window, and gives it the focus
//     key                      answers the title of the key window, or "-"
//     active                   answers "yes" if the app is the active app, or "no"
//     move <title> x y w h     sets a frame, in top-left-origin coordinates
//     size <title>             answers the size of the window's content: w h
//     ratio <title> w h        makes the window keep the aspect ratio w:h of its content,
//                              as the Android emulator does: a moment after each resize,
//                              it shrinks to the largest such frame, and keeps its top-left corner
//     min <title> w h          gives the window a minimum size
//     minimize <title>         minimizes the window
//     restore <title>          brings a minimized window back
//     hide                     hides the app
//     unhide                   shows the app again
//     busy <title> <seconds>   makes the window ignore every new frame for that long, like a window
//                              of an app that is too busy to resize it
//     keep <title> w h         makes the window keep a content size of w h, as the iOS Simulator
//                              does: it takes no other size, and centers itself vertically in a
//                              frame that it is asked for
//     asks <title>             answers how many other sizes a window that keeps its size was asked for
//     area                     answers the work area of the main display: x y w h,
//                              in top-left-origin coordinates
//
// The app quits when stdin closes, so it never outlives the test.

/// A window that can ignore new frames for a while.
final class BusyWindow: NSWindow {
    var busyUntil = Date.distantPast

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        if Date() < busyUntil { return }
        super.setFrame(frameRect, display: flag)
    }

    override func setFrameOrigin(_ point: NSPoint) {
        if Date() < busyUntil { return }
        super.setFrameOrigin(point)
    }

    override func setFrameTopLeftPoint(_ point: NSPoint) {
        if Date() < busyUntil { return }
        super.setFrameTopLeftPoint(point)
    }
}

@MainActor
final class TestApp {
    private var windows: [String: NSWindow] = [:]
    /// The aspect ratios that windows keep, by title.
    private var ratios: [String: NSSize] = [:]
    private var refits: [String: Timer] = [:]
    /// The frame sizes that windows keep, by title, and how many other sizes they were asked for.
    private var kept: [String: NSSize] = [:]
    private var asks: [String: Int] = [:]

    private var screen: NSScreen { NSScreen.screens[0] }

    func handle(_ line: String) -> String {
        let words = line.split(separator: " ").map(String.init)
        guard let command = words.first else { return "error: empty command" }
        let title = words.count > 1 ? words[1] : ""

        switch command {
        case "open":
            let area = screen.visibleFrame
            let window = BusyWindow(
                contentRect: NSRect(x: area.midX - 200, y: area.midY - 150, width: 400, height: 300),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.title = title
            if words.count > 2, words[2] == "floating" { window.level = .floating }
            windows[title] = window
            NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRefit(title) }
            }
            // Without a queue, the size goes back before the resize returns, as with the iOS Simulator.
            NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.keepSize(title) }
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return String(window.windowNumber)
        case "close":
            guard let window = windows.removeValue(forKey: title) else { return "error: no window \(title)" }
            window.close()
            return "ok"
        case "focus":
            guard let window = windows[title] else { return "error: no window \(title)" }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return "ok"
        case "sheet":
            guard let window = windows[title] else { return "error: no window \(title)" }
            let sheet = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false
            )
            sheet.title = "Sheet"
            window.beginSheet(sheet)
            window.makeKeyAndOrderFront(nil)
            return "ok"
        case "key":
            return NSApp.keyWindow?.title ?? "-"
        case "active":
            return NSApp.isActive ? "yes" : "no"
        case "size":
            guard let window = windows[title] else { return "error: no window \(title)" }
            let content = window.contentRect(forFrameRect: window.frame)
            return "\(content.width) \(content.height)"
        case "ratio":
            guard windows[title] != nil else { return "error: no window \(title)" }
            let numbers = words.dropFirst(2).compactMap(Double.init)
            guard numbers.count == 2, numbers.allSatisfy({ $0 > 0 }) else { return "error: ratio needs w h" }
            ratios[title] = NSSize(width: numbers[0], height: numbers[1])
            scheduleRefit(title)
            return "ok"
        case "min":
            guard let window = windows[title] else { return "error: no window \(title)" }
            let numbers = words.dropFirst(2).compactMap(Double.init)
            guard numbers.count == 2 else { return "error: min needs w h" }
            window.minSize = NSSize(width: numbers[0], height: numbers[1])
            return "ok"
        case "minimize":
            guard let window = windows[title] else { return "error: no window \(title)" }
            window.miniaturize(nil)
            return "ok"
        case "restore":
            guard let window = windows[title] else { return "error: no window \(title)" }
            window.deminiaturize(nil)
            return "ok"
        case "hide":
            NSApp.hide(nil)
            return "ok"
        case "unhide":
            NSApp.unhide(nil)
            NSApp.activate(ignoringOtherApps: true)
            return "ok"
        case "busy":
            guard let window = windows[title] as? BusyWindow else { return "error: no window \(title)" }
            guard words.count > 2, let seconds = Double(words[2]) else { return "error: busy needs seconds" }
            window.busyUntil = Date().addingTimeInterval(seconds)
            return "ok"
        case "keep":
            guard let window = windows[title] else { return "error: no window \(title)" }
            let numbers = words.dropFirst(2).compactMap(Double.init)
            guard numbers.count == 2, numbers.allSatisfy({ $0 > 0 }) else { return "error: keep needs w h" }
            kept[title] = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: numbers[0], height: numbers[1])).size
            keepSize(title)
            // Taking the size now is no ask.
            asks[title] = 0
            return "ok"
        case "asks":
            guard let count = asks[title] else { return "error: \(title) keeps no size" }
            return String(count)
        case "area":
            // This app runs an event loop, so its screens are current, unlike the test process's.
            let area = screen.visibleFrame
            return "\(area.minX) \(screen.frame.height - area.maxY) \(area.width) \(area.height)"
        case "move":
            guard let window = windows[title] else { return "error: no window \(title)" }
            let numbers = words.dropFirst(2).compactMap(Double.init)
            guard numbers.count == 4 else { return "error: move needs x y w h" }
            let primaryHeight = screen.frame.height
            let frame = NSRect(x: numbers[0], y: primaryHeight - numbers[1] - numbers[3], width: numbers[2], height: numbers[3])
            window.setFrame(frame, display: true)
            return "ok"
        default:
            return "error: unknown command \(command)"
        }
    }

    /// Puts a window that keeps its size back to that size, centered vertically in the frame that it got.
    private func keepSize(_ title: String) {
        guard let window = windows[title], let size = kept[title], window.frame.size != size else { return }
        asks[title, default: 0] += 1
        let frame = window.frame
        window.setFrame(NSRect(x: frame.minX, y: frame.midY - size.height / 2, width: size.width, height: size.height), display: true)
    }

    /// Fits a window to its aspect ratio a moment after its last resize.
    ///
    /// The moment is longer than the half second in which Pop Mac takes a window's
    /// events for echoes of its own move, so Pop Mac sees the window shrink by itself.
    private func scheduleRefit(_ title: String) {
        guard ratios[title] != nil else { return }
        refits[title]?.invalidate()
        refits[title] = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refit(title) }
        }
    }

    private func refit(_ title: String) {
        guard let window = windows[title], let ratio = ratios[title] else { return }
        let frame = window.frame
        let content = window.contentRect(forFrameRect: frame)
        // The side that limits the fit stays, and only the other side is rounded,
        // so a frame that has the ratio already stays, and refits cannot shrink it step by step.
        var width = content.width, height = content.height
        if content.width * ratio.height <= content.height * ratio.width {
            height = (width * ratio.height / ratio.width).rounded()
        } else {
            width = (height * ratio.width / ratio.height).rounded()
        }
        guard abs(width - content.width) > 1 || abs(height - content.height) > 1 else { return }
        let titleBar = frame.height - content.height
        window.setFrame(NSRect(x: frame.minX, y: frame.maxY - height - titleBar, width: width, height: height + titleBar), display: true)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let testApp = MainActor.assumeIsolated { TestApp() }

Thread.detachNewThread {
    while let line = readLine() {
        DispatchQueue.main.async {
            let answer = MainActor.assumeIsolated { testApp.handle(line) }
            print(answer)
            fflush(stdout)
        }
    }
    DispatchQueue.main.async { exit(0) }
}

app.run()
