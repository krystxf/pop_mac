import AppKit
import ApplicationServices
import Foundation
import PopCore
import Testing

/// Support for the end-to-end tests, which run the real PopMac binary.
///
/// The tests open windows on the main display and send real key presses.
/// They run only with `POP_MAC_E2E=1`, and only while no other Pop Mac runs.
/// The terminal that runs them needs Accessibility access.
enum E2E {
    static let enabled = ProcessInfo.processInfo.environment["POP_MAC_E2E"] != nil

    /// The folder with the built products. The test bundle is built into it too.
    static let binDir = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent()

    private final class Marker {}

    /// A window's frame as the window server sees it.
    static func frame(of window: TestWindow) -> Rect? {
        guard let entry = (CGWindowListCopyWindowInfo([.optionIncludingWindow], window.id) as? [[String: Any]])?.first,
              let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds)
        else { return nil }
        return Rect(rect.minX, rect.minY, rect.width, rect.height)
    }

    /// Settings that make the frames easy to predict, and leave the cursor alone.
    static var settings: Settings {
        var settings = Settings()
        settings.gapInner = 0
        settings.gapOuter = 0
        settings.activeHint = false
        settings.mouseCursorFollowsActiveWindow = false
        return settings
    }
}

struct TestWindow: Hashable, CustomStringConvertible {
    let id: CGWindowID
    let title: String

    var description: String { title }
}

/// Key presses, sent as if from the keyboard.
enum Keys {
    static let left: CGKeyCode = 123
    static let right: CGKeyCode = 124
    static let g: CGKeyCode = 5
    static let o: CGKeyCode = 31
    static let m: CGKeyCode = 46

    /// Presses a key with Super, which is ⌃⌥ by default.
    static func superPress(_ code: CGKeyCode, shift: Bool = false) {
        let flags: CGEventFlags = shift ? [.maskControl, .maskAlternate, .maskShift] : [.maskControl, .maskAlternate]
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }
}

/// Mouse clicks, sent as if from the mouse.
enum Mouse {
    /// Double-clicks at a point of the screen.
    static func doubleClick(at point: Point) {
        let location = CGPoint(x: point.x, y: point.y)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: location, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(50000)
        for click in 1 ... 2 {
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: location, mouseButton: .left)
                event?.setIntegerValueField(.mouseEventClickState, value: Int64(click))
                event?.post(tap: .cghidEventTap)
                usleep(30000)
            }
        }
    }
}

/// The app that owns the test windows. See Tests/PopTestApp.
final class TestApp {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()

    var pid: pid_t { process.processIdentifier }

    init() throws {
        process.executableURL = E2E.binDir.appendingPathComponent("PopTestApp")
        process.standardInput = input
        process.standardOutput = output
        try process.run()
    }

    /// Opens a window. A floating window stays above the other windows, like a picture-in-picture window.
    func open(_ title: String, floating: Bool = false) throws -> TestWindow {
        let answer = try send("open \(title)" + (floating ? " floating" : ""))
        return try TestWindow(id: #require(CGWindowID(answer)), title: title)
    }

    func close(_ window: TestWindow) throws { try send("close \(window.title)") }
    func focus(_ window: TestWindow) throws { try send("focus \(window.title)") }
    func move(_ window: TestWindow, to r: Rect) throws { try send("move \(window.title) \(r.x) \(r.y) \(r.width) \(r.height)") }

    /// Makes a window keep the aspect ratio `width:height` of its content, as the Android emulator does.
    func keepRatio(_ window: TestWindow, width: Double, height: Double) throws { try send("ratio \(window.title) \(width) \(height)") }

    func setMinimumSize(of window: TestWindow, width: Double, height: Double) throws { try send("min \(window.title) \(width) \(height)") }
    func minimize(_ window: TestWindow) throws { try send("minimize \(window.title)") }
    func restore(_ window: TestWindow) throws { try send("restore \(window.title)") }
    func hide() throws { try send("hide") }
    func unhide() throws { try send("unhide") }

    /// Makes a window ignore every new frame for `seconds`, like a window of a busy app.
    func keepBusy(_ window: TestWindow, for seconds: Double) throws { try send("busy \(window.title) \(seconds)") }

    /// Shows a sheet on a window, as a save dialog is, and gives it the focus. Its title is "Sheet".
    func openSheet(on window: TestWindow) throws { try send("sheet \(window.title)") }

    /// Makes a window keep a content size of `width` by `height`, as the iOS Simulator does.
    func keepSize(_ window: TestWindow, width: Double, height: Double) throws { try send("keep \(window.title) \(width) \(height)") }

    /// How many other sizes a window that keeps its size was asked for.
    func asks(of window: TestWindow) throws -> Int { try #require(Int(send("asks \(window.title)"))) }

    /// The title of the key window, or "-".
    func keyWindow() throws -> String { try send("key") }

    /// True if the app is the active app, so that Pop Mac's key bindings act on its windows.
    func isActive() throws -> Bool { try send("active") == "yes" }

    /// Makes the app the active app.
    ///
    /// macOS can refuse an app that activates itself, as when another app took the focus meanwhile.
    /// A request through Accessibility is not refused.
    func activate() {
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    /// The size of a window's content, without its title bar.
    func contentSize(of window: TestWindow) throws -> Size {
        let numbers = try send("size \(window.title)").split(separator: " ").compactMap { Double($0) }
        return try Size(width: #require(numbers.first), height: #require(numbers.last))
    }

    /// The work area of the main display, in top-left-origin coordinates, as Pop Mac sees it.
    ///
    /// The test app answers, because it runs an event loop and sees changes, such as the
    /// Dock settling. The test process has no event loop, so its screens go stale.
    func workArea() throws -> Rect {
        let numbers = try send("area").split(separator: " ").compactMap { Double($0) }
        try #require(numbers.count == 4, "The test app did not answer with a work area")
        return Rect(numbers[0], numbers[1], numbers[2], numbers[3])
    }

    @discardableResult
    private func send(_ command: String) throws -> String {
        print("Test app \(pid): \(command)")
        input.fileHandleForWriting.write(Data((command + "\n").utf8))
        let answer = try readLine()
        if answer.hasPrefix("error") {
            throw TestAppError(message: "\(command): \(answer)")
        }
        return answer
    }

    private func readLine() throws -> String {
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while true {
            if let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                let line = String(decoding: buffer[..<newline], as: UTF8.self)
                buffer.removeSubrange(...newline)
                return line
            }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else {
                captureSample(process, reason: "command timeout")
                throw TestAppError(message: "No answer from test app within 10 seconds")
            }
            var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, Int32(remaining * 1000))
            if ready < 0, errno == EINTR { continue }
            guard ready >= 0 else { throw TestAppError(message: "Cannot poll test app output: errno \(errno)") }
            if ready == 0 { continue }
            let data = output.fileHandleForReading.availableData
            if data.isEmpty { return "error: the test app quit" }
            buffer.append(data)
        }
    }

    /// Closes stdin, which makes the app quit.
    func quit() {
        try? input.fileHandleForWriting.close()
        finish(process)
    }
}

/// Keep a stuck child from preventing the test timeout and cleanup from completing.
private func finish(_ process: Process) {
    let deadline = ProcessInfo.processInfo.systemUptime + 3
    while process.isRunning, ProcessInfo.processInfo.systemUptime < deadline {
        Thread.sleep(forTimeInterval: 0.02)
    }
    if process.isRunning {
        captureSample(process, reason: "shutdown timeout")
        Issue.record("Child process \(process.processIdentifier) did not exit within 3 seconds")
        kill(process.processIdentifier, SIGKILL)
    }
}

private func captureSample(_ process: Process, reason: String) {
    guard process.isRunning else { return }
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("pop-mac-e2e-sample-\(process.processIdentifier).txt").path
    let sample = Process()
    sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
    sample.arguments = [String(process.processIdentifier), "1", "-file", path]
    try? sample.run()
    let deadline = ProcessInfo.processInfo.systemUptime + 3
    while sample.isRunning, ProcessInfo.processInfo.systemUptime < deadline {
        Thread.sleep(forTimeInterval: 0.02)
    }
    if sample.isRunning { sample.terminate() }
    print("\(reason): sampled pid \(process.processIdentifier) to \(path)")
    if let text = try? String(contentsOfFile: path, encoding: .utf8) { print(text) }
}

struct TestAppError: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

/// A test app, and a Pop Mac that manages only its windows, with its own config folder.
///
/// Call `close()` at the end, so that both processes quit.
final class Session {
    let app: TestApp
    let configDir: URL
    private var popMac: Process?

    var logURL: URL { configDir.appendingPathComponent("popmac.log") }
    var layoutURL: URL { configDir.appendingPathComponent("layout.json") }

    init(settings: Settings = E2E.settings) throws {
        try #require(AXIsProcessTrusted(), "Give the terminal Accessibility access, so that it can run Pop Mac and press keys.")
        let others = ["dev.krystof.popmac", "dev.krystof.popmac.prod"].flatMap(NSRunningApplication.runningApplications(withBundleIdentifier:))
        try #require(others.isEmpty, "Quit Pop Mac first. It would tile the test windows too.")

        configDir = FileManager.default.temporaryDirectory.appendingPathComponent("pop-mac-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        try settings.save(to: configDir.appendingPathComponent("config.json"))
        app = try TestApp()
    }

    func startPopMac() throws {
        let process = Process()
        process.executableURL = E2E.binDir.appendingPathComponent("PopMac")
        var environment = ProcessInfo.processInfo.environment
        environment["POP_MAC_CONFIG_DIR"] = configDir.path
        environment["POP_MAC_ONLY_PID"] = String(app.pid)
        environment["POP_MAC_DEBUG"] = "1"
        process.environment = environment
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let log = try FileHandle(forWritingTo: logURL)
        log.seekToEndOfFile()
        process.standardOutput = log
        process.standardError = log
        try process.run()
        popMac = process
    }

    func stopPopMac() {
        guard let popMac else { return }
        popMac.terminate()
        finish(popMac)
        self.popMac = nil
    }

    func close() {
        stopPopMac()
        app.quit()
        // CI uploads these logs even when a test fails.
        print(logTail())
    }

    /// Waits until every window has its expected frame, give or take a point.
    func expectFrames(
        _ expected: [TestWindow: Rect],
        timeout: Duration = .seconds(5),
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        func matches() -> Bool {
            expected.allSatisfy { window, rect in
                guard let frame = E2E.frame(of: window) else { return false }
                return abs(frame.x - rect.x) <= 1 && abs(frame.y - rect.y) <= 1
                    && abs(frame.width - rect.width) <= 1 && abs(frame.height - rect.height) <= 1
            }
        }
        if try await waitUntil(timeout: timeout, matches) { return }

        let report = expected.keys.sorted { $0.title < $1.title }.map { window in
            "\(window): expected \(expected[window]!), got \(E2E.frame(of: window).map { "\($0)" } ?? "nothing")"
        }
        Issue.record("Frames did not settle:\n\(report.joined(separator: "\n"))\n\(logTail())", sourceLocation: sourceLocation)
    }

    /// Waits until the windows cover `area` exactly: each inside it, none over another, and no hole.
    func expectCover(
        of windows: [TestWindow],
        in area: Rect,
        timeout: Duration = .seconds(8),
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        func covers() -> Bool {
            let frames = windows.compactMap { E2E.frame(of: $0) }
            guard frames.count == windows.count, frames.allSatisfy({ area.inset(by: -1).contains($0) }) else { return false }
            for (index, a) in frames.enumerated() {
                for b in frames[(index + 1)...] {
                    let width = min(a.maxX, b.maxX) - max(a.x, b.x)
                    let height = min(a.maxY, b.maxY) - max(a.y, b.y)
                    if width > 1, height > 1 { return false }
                }
            }
            let covered = frames.reduce(0) { $0 + $1.width * $1.height }
            return abs(covered - area.width * area.height) <= 4 * (area.width + area.height)
        }
        if try await waitUntil(timeout: timeout, covers) { return }

        let report = windows.map { "\($0): \(E2E.frame(of: $0).map { "\($0)" } ?? "nothing")" }
        Issue.record("Windows do not cover \(area):\n\(report.joined(separator: "\n"))\n\(logTail())", sourceLocation: sourceLocation)
    }

    /// Waits until the window's frame stays the same for `period`, and returns that frame.
    func expectSteadyFrame(
        of window: TestWindow,
        for period: Duration = .milliseconds(2500),
        timeout: Duration = .seconds(10),
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> Rect? {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        var frames: [Rect] = []
        var since = clock.now
        while clock.now < deadline {
            let frame = E2E.frame(of: window)
            if let frame, frame == frames.last {
                if clock.now - since >= period { return frame }
            } else {
                if let frame { frames.append(frame) }
                since = clock.now
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let seen = frames.suffix(10).map { "\($0)" }.joined(separator: "\n")
        Issue.record("The frame of \(window) did not stay the same for \(period). Last frames:\n\(seen)\n\(logTail())", sourceLocation: sourceLocation)
        return nil
    }

    /// Waits until the window is the key window of the test app, and the test app is the active app.
    ///
    /// Pop Mac's key bindings act on the focused window of the active app. The test app is made
    /// active if it is not: its own activation at `open` can be refused.
    ///
    /// - Parameter bringForward: True to also make the window the key window, before a test
    ///   presses keys. False to check that Pop Mac moved the focus to the window.
    func expectKeyWindow(_ window: TestWindow, bringForward: Bool = false, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let focused = try await waitUntil(timeout: .seconds(5)) {
            let isKey = try app.keyWindow() == window.title
            let isActive = try app.isActive()
            if isKey, isActive { return true }
            if bringForward { try app.focus(window) }
            if !isActive { app.activate() }
            return false
        }
        if focused { return }
        let actual = try app.keyWindow()
        let active = try app.isActive()
        Issue.record(
            "Expected \(window) to be the key window of the active app, got \(actual), active: \(active)\n\(logTail())",
            sourceLocation: sourceLocation
        )
    }

    /// The end of Pop Mac's log, to explain a failure.
    func logTail(lines: Int = 30) -> String {
        let text = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        return "Pop Mac log:\n" + text.split(separator: "\n").suffix(lines).joined(separator: "\n")
    }
}

/// Checks a condition every 50 ms. Returns false if it is still false after the timeout.
func waitUntil(timeout: Duration, _ condition: () throws -> Bool) async throws -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if try condition() { return true }
        try await Task.sleep(for: .milliseconds(50))
    }
    return try condition()
}

extension Rect {
    /// The left or right half, for a horizontal split.
    func half(_ side: Direction) -> Rect {
        switch side {
        case .left: Rect(x, y, (width / 2).rounded(), height)
        case .right: Rect(x + (width / 2).rounded(), y, width - (width / 2).rounded(), height)
        case .up: Rect(x, y, width, (height / 2).rounded())
        case .down: Rect(x, y + (height / 2).rounded(), width, height - (height / 2).rounded())
        }
    }
}
