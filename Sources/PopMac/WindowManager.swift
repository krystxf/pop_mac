import AppKit
import PopCore

/// Tracks every window, reacts to system events, and drives the auto-tiler.
///
/// This is the macOS counterpart of Pop Shell's `Ext` class.
@MainActor
final class WindowManager {
    private(set) var settings: Settings
    /// Called when a setting or the tiling state changes, so the menu can refresh.
    var onStateChange: (() -> Void)?

    private var observers: [pid_t: AppObserver] = [:]
    private(set) var windows: [WindowID: ManagedWindow] = [:]
    private(set) var autoTiler: AutoTiler?

    /// Windows that the user made float with toggle-floating.
    var floating = Set<WindowID>()
    /// Windows that match a float rule, but that the user made tile with toggle-floating.
    var forceTile = Set<WindowID>()
    /// Maximized windows, with their frame before maximizing.
    var maximized: [WindowID: Rect] = [:]
    /// The two most recently focused windows: [older, newer].
    private var prevFocused: [WindowID?] = [nil, nil]
    /// Each tiled window's frame from before it was tiled.
    private(set) var prevRect: [WindowID: Rect] = [:]
    private var pendingRestore: [WindowID: Rect] = [:]
    private var restoreScheduled = false
    private var minimizedAttachments: [WindowID: AutoTiler.Attachment] = [:]
    private(set) var displays: [Display] = Displays.all()

    let overlay = OverlayWindow()
    let hint = Outlines()
    /// The dark layers over the wallpaper, by display.
    private var wallpaperDims: [MonitorID: WallpaperDimWindow] = [:]
    let animator = WindowAnimator()
    private var hintScheduled = false
    /// When the outline started to wait for its window's real frame.
    private var hintWaitStart: Date?
    private let tabs = StackTabsController()
    private var stacksScheduled = false
    /// When the drop preview of a dragged stack was last updated.
    private var stackPreviewTime = Date.distantPast
    /// The stack that the mouse drags by its tab bar, and where its selected window is.
    private var stackDrag: (stack: StackNode, session: StackDragSession)?
    /// Checks for a stack drag whose mouse-up never came, as when its bar closed under the mouse.
    private var stackDragWatch: Timer?
    /// The names and colors that the user gave to stack tabs, by window.
    private var tabLabels: [WindowID: TabLabel] = [:]
    /// Saved trees from before Pop Mac started, waiting for their Space to be visible.
    private var savedTrees: [SavedTree] = []
    private var layoutSaveScheduled = false
    let hotkeys = HotkeyManager()
    private var mouse: MouseMonitor?
    private var signalSource: DispatchSourceSignal?
    var tileMode: TileMode?
    /// Tiled windows to compare with their tiles: when each one's change was noticed, and when to look.
    private var pendingChecks: [WindowID: (noticed: Date, due: Date)] = [:]
    /// When the next look at `pendingChecks` runs.
    private var checkWake: Date?
    /// When the checks last had to wait, for example for the mouse button. In seconds since the system started.
    private var lastHeld = -TimeInterval.infinity
    /// The smallest size each window accepted, learned when it refused a smaller tile.
    private var minimumSizes: [WindowID: Size] = [:]
    /// Knows the windows that do not take their tile: they keep a size of their own, such as
    /// the Android emulator, or they are larger than the tile.
    private var keeper = TileKeeper()
    /// How wide or tall windows can get, like System Settings, which has a maximum width.
    private var maximumSizes = MaximumSizes()
    /// When Pop Mac last moved each window, so the window's own move events can be ignored.
    private var lastSet: [WindowID: Date] = [:]
    /// When the mouse last went down on each window.
    private var lastClicked: [WindowID: Date] = [:]
    /// The tile that each window last received.
    private var lastApplied: [WindowID: Rect] = [:]
    /// The windows behind a gliding stack's selected tab, with their tiles. They arrive when the selected window does.
    private var stackFollowers: [WindowID: [(id: WindowID, target: Rect)]] = [:]
    /// Tiled windows that were just closed. A native tab of the same app may take their tile.
    private var closingTabs: [WindowID: (pid: pid_t, frame: Rect)] = [:]
    /// Apps that use native tabs, by bundle identifier. Only their closed windows keep their
    /// tile for a moment, for the next tab. Other apps' neighbors fill the tile at once.
    /// An app that is not listed is added when one of its tabs is seen to replace another.
    private var tabbedApps: Set<String> = [
        "com.apple.finder", "com.apple.Terminal", "com.apple.dt.Xcode", "com.apple.TextEdit",
        "com.apple.Preview", "com.mitchellh.ghostty",
    ]
    /// Tiled windows that closed a moment ago, of apps not known for tabs, with their places in the tree.
    private var closedTiles: [WindowID: (pid: pid_t, bundleID: String, frame: Rect, place: AutoTiler.Attachment)] = [:]
    /// Window-server frames can be translated across displays during a Space animation.
    private(set) var spaceSwitches = SpaceSwitchClock()
    private var spaceScan: DispatchWorkItem?
    var isSwitchingSpaces: Bool { spaceSwitches.isSwitching(at: ProcessInfo.processInfo.systemUptime) }
    /// True while the left mouse button is down.
    private var isMouseDown: Bool { NSEvent.pressedMouseButtons & 1 != 0 }
    /// The tree that each window left without closing, as it was then: a window that was
    /// minimized, hidden, made full screen, or moved to another Space.
    private var leftTrees: [WindowID: LeftTree] = [:]
    /// The trees that each hidden app's windows left when it was hidden, and those windows.
    private var hiddenTrees: [pid_t: (trees: [LeftTree], windows: Set<WindowID>)] = [:]
    /// What a second look at a window checks.
    private enum SecondLook {
        /// The window kept a frame of its own instead of this tile, and may never have taken the tile.
        case ownSize(tile: Rect)
        /// The window stayed larger than this size, which is now its learned minimum.
        case minimum(refused: Size)
    }

    /// Windows that get a second look, and the uptime from which it is due.
    ///
    /// A busy app does not resize its window in time. The window then looks like one with a size
    /// of its own, or with a minimum size, and would keep the wrong size for good. A few seconds
    /// later the app is asked once more.
    private var secondLooks: [WindowID: (due: TimeInterval, look: SecondLook)] = [:]
    /// The tile that each window had second looks for, and how many. A tile gets two, the first
    /// after two seconds and the last after eight more. A minimum gets one.
    private var lookedAgain: [WindowID: (tile: Rect, count: Int)] = [:]
    private var probedMinimums: [WindowID: Size] = [:]
    /// The minimums that held when the window was asked for a smaller size again.
    private var confirmedMinimums: [WindowID: Size] = [:]
    /// The minimums from before a restart, of windows that are not tracked yet.
    private var savedMinimums: [WindowID: SavedMinimum] = [:]
    /// Windows whose apps are being asked for their frames off the main thread.
    private var askedForFrame: Set<WindowID> = []
    /// The frame that each window had when it got its current tile.
    /// `kept` is true if that frame was one of its own, which it kept in its tile before.
    private var beforeTile: [WindowID: (tile: Rect, frame: Rect, kept: Bool)] = [:]
    /// Whether each window is on the level of normal windows, and when the window server said so.
    private var levels: [WindowID: (normal: Bool, time: TimeInterval)] = [:]
    private var departureTimer: Timer?
    /// Counts the runs of `departureTimer`.
    private var departureTurn = 0
    /// How many checks in a row found each tiled window off screen.
    private var offscreenStrikes: [WindowID: Int] = [:]
    /// How many checks in a row found each tilable window on screen but untiled.
    private var untiledStrikes: [WindowID: Int] = [:]
    /// Counts the title changes of each window.
    private var titleGenerations: [WindowID: Int] = [:]
    /// Asks apps for changed titles, one at a time, so that the titles arrive in order.
    private let titleQueue = DispatchQueue(label: "pop-mac.titles", qos: .utility)

    /// An Accessibility element as a dictionary key. Two elements for the same window are equal.
    private struct ElementKey: Hashable {
        let element: AXUIElement

        static func == (a: ElementKey, b: ElementKey) -> Bool { CFEqual(a.element, b.element) }
        func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
    }

    /// The window numbers of elements that an app was asked about, with the app's process.
    private var windowNumbers: [ElementKey: (pid: pid_t, id: WindowID)] = [:]
    /// Elements that had no window number, and when they were asked.
    private var numberless: [ElementKey: TimeInterval] = [:]
    /// The Spaces whose windows were all asked for once.
    private var scannedSpaces: Set<WorkspaceKey> = []
    /// Windows that were turned down because they are no standard windows, and until when that holds.
    private var notStandard: [WindowID: TimeInterval] = [:]
    /// Windows on screen that their apps do not list as windows. They are no windows to the user.
    private var unlisted: Set<WindowID> = []
    /// Windows whose check came due while their app was being asked for their frame.
    private var checkAfterAnswer: Set<WindowID> = []
    /// For the end-to-end tests: the only app whose windows Pop Mac manages.
    private let onlyPID = ProcessInfo.processInfo.environment["POP_MAC_ONLY_PID"].flatMap { pid_t($0) }

    init(settings: Settings) {
        self.settings = settings
    }

    // MARK: - Startup

    func start() {
        AX.setDefaultTimeout()
        AX.onRecovery = { [weak self] pid in self?.appRecovered(pid) }
        // The outline of a gliding window that keeps its size shrinks to the window.
        animator.onSizeKept { [weak self] _ in self?.scheduleHint() }
        applyStyles()
        // An app raises its window when the user clicks it. The outline and the tab bar follow,
        // the tab bar last, so the outline's glass never covers it.
        WindowReorders.observe { [weak self] window in
            self?.hint.reorder(after: window)
            self?.tabs.reorder(above: window)
        }
        registerHotkeys()
        observeWorkspace()

        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            addApp(app)
        }

        if settings.tileByDefault {
            autoTileOn()
        }

        if let focused = focusedWindow() {
            onFocused(focused)
        }

        // `kill -USR1 <pid>` writes the tiling tree to the log.
        signal(SIGUSR1, SIG_IGN)
        let dump = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        dump.setEventHandler { [weak self] in
            MainActor.assumeIsolated { if let self { Log.info(self.dumpTree()) } }
        }
        dump.resume()
        signalSource = dump

        let mouse = MouseMonitor(manager: self)
        mouse.start()
        self.mouse = mouse

        // The window server lists the windows on screen in under a millisecond, so this runs often.
        // The parts that can ask apps run on every third turn.
        departureTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.departureTurn += 1
                let slowTurn = self.departureTurn % 3 == 0
                self.checkDepartedWindows(slowTurn: slowTurn)
                // Some changes have no event, such as a window that another app moved to a display.
                if slowTurn { self.updateWallpaperDims() }
            }
        }
        Log.info("started with \(windows.count) windows")
    }

    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter

        center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated { self?.addApp(app, attempt: 0) }
        }
        center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated {
                if let pid = Processes.pid(of: app) { self?.removeApp(pid) }
            }
        }
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let self else { return }
                // An app is not watched yet if it became a regular app after its launch,
                // or if it did not answer at its launch.
                if let app { self.addApp(app, attempt: Self.launchAttempts - 1) }
                if let focused = self.focusedWindow() { self.onFocused(focused) }
                self.scheduleFocusCheck()
            }
        }
        center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onSpaceChanged() }
        }
        // The accent color can change in System Settings.
        NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.applyStyles()
                self?.scheduleStacksRefresh()
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onDisplaysChanged() }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.Carbon.TISNotifySelectedKeyboardInputSourceChanged"),
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                KeyCodes.reloadLayout()
                self?.registerHotkeys()
            }
        }
    }

    // MARK: - Settings

    func update(_ change: (inout Settings) -> Void) {
        let old = settings
        change(&settings)
        guard settings != old else { return }
        save()
        settingsChanged(from: old)
    }

    /// Replaces all settings, for example after the config file was edited.
    func reload(_ new: Settings) {
        let old = settings
        settings = new
        settingsChanged(from: old)
    }

    private func settingsChanged(from old: Settings) {
        applyStyles()
        scheduleStacksRefresh()
        if settings.superModifiers != old.superModifiers || settings.primaryModifiers != old.primaryModifiers
            || settings.keybindings != old.keybindings
        {
            registerHotkeys()
        }
        if settings.tileByDefault != old.tileByDefault {
            settings.tileByDefault ? autoTileOn() : autoTileOff()
        }
        if let autoTiler, settings.gapInner != old.gapInner || settings.gapOuter != old.gapOuter
            || settings.smartGaps != old.smartGaps || settings.maxWindowWidth != old.maxWindowWidth
        {
            autoTiler.forest.gapInner = settings.gapInner
            retileAll()
        }
        if settings.floatRules != old.floatRules, let autoTiler {
            // Windows that now match a rule float, back at their frame from before tiling.
            for id in Array(autoTiler.attached.keys) where !forceTile.contains(id) {
                if let window = windows[id], matchesFloatRule(window) {
                    autoTiler.detachWindow(id)
                }
            }
            // Windows that no longer match get tiled.
            scanVisibleWindows()
        }
        scheduleHint()
        onStateChange?()
    }

    func save() {
        do {
            try settings.save()
        } catch {
            Log.warn("could not save settings: \(error)")
        }
    }

    /// The system accent color, for the outline and the drop preview.
    private var accentColor: NSColor {
        NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .controlAccentColor
    }

    private func applyStyles() {
        Motion.enabled = settings.animations
        overlay.style(color: accentColor, radius: settings.overlayBorderRadius)
        hint.style(color: accentColor, width: settings.activeHintWidth, radius: settings.overlayBorderRadius)
    }

    // MARK: - Applications

    /// How many more times an app that cannot be watched yet is tried, half a second apart.
    private static let launchAttempts = 5

    private func addApp(_ app: NSRunningApplication, attempt: Int = 0) {
        guard let pid = Processes.pid(of: app), observers[pid] == nil, pid != ProcessInfo.processInfo.processIdentifier,
              app.activationPolicy == .regular, !app.isTerminated, onlyPID == nil || pid == onlyPID
        else { return }

        guard let observer = AppObserver(app: app, pid: pid, handler: { [weak self] observer, event in
            MainActor.assumeIsolated { self?.handle(observer, event) }
        }) else {
            // A launching app may not answer Accessibility requests yet.
            if attempt < Self.launchAttempts {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    MainActor.assumeIsolated { self?.addApp(app, attempt: attempt + 1) }
                }
            }
            return
        }

        observers[pid] = observer
        for element in observer.windows() {
            if let window = register(element, observer) {
                autoTileIfNeeded(window.id)
            }
        }
    }

    /// Moves the windows of an app into their tiles, after the app did not answer for a while.
    ///
    /// The moves that Pop Mac made meanwhile were skipped. Windows that are in place do not move.
    private func appRecovered(_ pid: pid_t) {
        guard let autoTiler else { return }
        var tiled = Set<ObjectIdentifier>()
        for (id, fork) in autoTiler.attached where windows[id]?.pid == pid {
            let top = autoTiler.forest.toplevel(of: fork)
            if tiled.insert(ObjectIdentifier(top)).inserted { autoTiler.tile(top, area: top.area) }
        }
        scheduleStacksRefresh()
    }

    private func removeApp(_ pid: pid_t) {
        for window in windows.values where window.pid == pid {
            onDestroy(window.id)
        }
        observers.removeValue(forKey: pid)
        hiddenTrees.removeValue(forKey: pid)
        windowNumbers = windowNumbers.filter { $0.value.pid != pid }
    }

    // MARK: - Windows

    /// Starts tracking a window, if it is a standard window.
    @discardableResult
    private func register(_ element: AXUIElement, _ observer: AppObserver) -> ManagedWindow? {
        // A window that is tracked already is found without a call to its app. Safari takes
        // up to half a second to say the number of one window.
        if let known = windows.values.first(where: { $0.pid == observer.pid && CFEqual($0.element, element) }) { return known }
        guard let id = windowNumber(of: element, pid: observer.pid) else { return nil }
        if let existing = windows[id] { return existing }

        let window = ManagedWindow(id: id, element: element, app: observer.app, pid: observer.pid, appElement: observer.element)
        // Minimized windows report the dialog subrole until they are restored.
        guard window.isStandard || (window.role == kAXWindowRole && window.isMinimized) else {
            // An app that did not answer said nothing about the window.
            if window.role != nil, window.subrole != nil {
                notStandard[id] = ProcessInfo.processInfo.systemUptime + 30
            }
            return nil
        }
        notStandard.removeValue(forKey: id)
        unlisted.remove(id)
        restoreMinimum(of: window)

        windows[id] = window
        AXUIElementSetMessagingTimeout(element, 1.0)
        observer.watch(element)
        Log.debug("registered \(window.appName) (\(id)):", private: window.title)
        return window
    }

    /// Starts tracking every window that the apps list now: their windows on the Spaces in view.
    ///
    /// With `onlyUnknown`, only those apps are asked that show a window on screen which is not
    /// tracked, and was not turned down in the last half minute. The window server knows that
    /// without a call to any app, and most of the time there is no such app.
    private func registerAllWindows(onlyUnknown: Bool = false) {
        guard onlyUnknown else {
            for observer in observers.values {
                for element in observer.windows() {
                    register(element, observer)
                }
            }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        notStandard = notStandard.filter { $0.value > now }
        let onScreen = Displays.onScreenWindows()
        func isUnknown(_ window: Displays.OnScreenWindow) -> Bool {
            windows[window.id] == nil && notStandard[window.id] == nil && !unlisted.contains(window.id)
        }
        let asked = Set(onScreen.filter { isUnknown($0) && observers[$0.pid] != nil }.map(\.pid))
        guard !asked.isEmpty else { return }
        // A window keeps its number for as long as it exists, on screen or not.
        if let all = Displays.allWindowIDs() { unlisted.formIntersection(all) }
        for pid in asked {
            // An app that does not answer is asked again on a later turn.
            guard let observer = observers[pid], let listed = observer.listedWindows() else { continue }
            for element in listed {
                register(element, observer)
            }
            // Many apps keep windows on screen that they do not list, as Safari's status bar over
            // a page. The app is not asked about them again.
            for window in onScreen where window.pid == pid && isUnknown(window) {
                unlisted.insert(window.id)
            }
        }
    }

    /// Finds the tracked window for an element, even after it was destroyed.
    ///
    /// Comparing elements needs no call to the app, which may be busy, so it comes first.
    /// It matters during animations, which send many move events.
    private func lookup(_ element: AXUIElement, pid: pid_t) -> WindowID? {
        if let window = windows.values.first(where: { $0.pid == pid && CFEqual($0.element, element) }) { return window.id }
        if let id = windowNumber(of: element, pid: pid), windows[id] != nil { return id }
        return nil
    }

    /// The window number of an element. The app is asked once for each element, and the answer is kept.
    ///
    /// An app sends events about windows that are not tracked too, as popovers. Each event is
    /// looked up more than once, and Safari takes up to half a second for one answer.
    private func windowNumber(of element: AXUIElement, pid: pid_t) -> WindowID? {
        let key = ElementKey(element: element)
        if let known = windowNumbers[key] { return known.id }
        let now = ProcessInfo.processInfo.systemUptime
        // An element that its app gave no number for is no window, as a popover. It is not asked
        // about again for a while. A silent app said nothing: its window is asked about again.
        if let failed = numberless[key], now - failed < 5 { return nil }
        let id: WindowID
        switch AX.askWindowID(element) {
        case let .value(number): id = number
        case .silent: return nil
        case .none:
            if numberless.count >= 512 { numberless.removeAll() }
            numberless[key] = now
            return nil
        }
        numberless.removeValue(forKey: key)
        // An app makes new elements all the time, so the oldest answers go.
        if windowNumbers.count >= 512 { windowNumbers.removeAll() }
        windowNumbers[key] = (pid, id)
        return id
    }

    /// The focused window of the app in front.
    ///
    /// Every keyboard action starts here, so it should not wait for a busy app. The window that
    /// took focus last is still the focused one if it belongs to the app in front and the window
    /// server shows it in front of that app's other windows. Only otherwise is the app asked.
    func focusedWindow() -> ManagedWindow? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let pid = Processes.pid(of: app),
              let observer = observers[pid]
        else { return nil }
        if let last = prevFocused[1], let window = windows[last], window.pid == pid,
           Displays.frontWindow(of: pid, skipping: unlisted) == last
        {
            return window
        }
        guard let element = observer.focusedWindow() else { return nil }
        if let id = lookup(element, pid: pid) { return windows[id] }
        if let window = register(element, observer) { return window }
        // A sheet, such as a save dialog, has the focus instead of the window that it is attached to.
        return AX.element(element, kAXWindowAttribute).flatMap { lookup($0, pid: pid) }.flatMap { windows[$0] }
    }

    private func handle(_ observer: AppObserver, _ event: AXEvent) {
        let pid = observer.pid
        // The tracked window that the event is about. A window that was just created is not tracked yet.
        var known: WindowID?
        switch event {
        case .windowCreated: break
        case let .windowDestroyed(element), let .titleChanged(element):
            // An element that is gone has no number to ask for, and a title matters for tracked
            // windows only. Most of these events are about popovers and the like.
            known = windows.values.first { $0.pid == pid && CFEqual($0.element, element) }?.id
        default:
            if let element = event.window { known = lookup(element, pid: pid) }
        }
        // The window's kept answers are stale after any event but a move or a change of focus, which
        // change none of them. A dragged window sends moves all the time, and its app is slow to
        // answer then. So is an app that just came to the front.
        switch event {
        case .windowMoved, .focusedWindowChanged: break
        case .titleChanged: break
        default: if let known { windows[known]?.expireAnswers() }
        }

        switch event {
        case let .windowCreated(element):
            // Most windows can tile at once. Some are not ready yet: their app has not said what
            // kind of window they are, or the window server does not know them. They get two more looks.
            // A window that got its tile too early, as a dialog that looked like a normal window
            // at first, leaves it on a later look.
            onWindowCreated(element, observer, first: true)
            for delay in [0.1, 0.4] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    MainActor.assumeIsolated { self?.onWindowCreated(element, observer, first: false) }
                }
            }

        case .windowDestroyed:
            if let known { onDestroy(known) }

        case let .focusedWindowChanged(element):
            var id = known
            if id == nil, let window = register(element, observer) {
                // A window that was not standard when it was created.
                id = window.id
                autoTileIfNeeded(window.id)
            }
            if let id, let window = windows[id], NSWorkspace.shared.frontmostApplication.flatMap(Processes.pid(of:)) == pid {
                onFocused(window)
            } else {
                scheduleFocusCheck()
            }

        case .windowMinimized:
            if let known {
                windows[known]?.noteMinimized(true)
                onMinimize(known, minimized: true)
            }

        case .windowDeminimized:
            if let known {
                windows[known]?.noteMinimized(false)
                onMinimize(known, minimized: false)
            }

        case .windowMoved, .windowResized:
            // Pop Mac's own animation moves the window. The outline glides along by itself.
            if let known, animator.target(of: known) != nil { break }
            if known != nil, known == prevFocused[1] {
                // The outline would trail a window that the mouse moves. It returns at mouse-up.
                if isMouseDown { hint.hide() } else { scheduleHint() }
            }
            // Mouse drags are handled at mouse-up. Any other change is compared with the tile.
            // Most events are echoes of Pop Mac's own move, and find the window in place.
            if isMouseDown {
                lastHeld = ProcessInfo.processInfo.systemUptime
            } else if let known, autoTiler?.isAttached(known) == true {
                scheduleCheck(known, after: 0.3)
            }

        case .titleChanged:
            // Only tab bars show titles. Most title changes are of other windows, which are asked
            // for their titles when one is needed.
            guard let known, let window = windows[known] else { break }
            // An answer about an older title is not used.
            let generation = (titleGenerations[known] ?? 0) + 1
            titleGenerations[known] = generation
            guard autoTiler?.findStack(known) != nil else {
                window.expireTitle()
                break
            }
            // A browser changes its title while it loads a page, when it is slow to answer. The
            // tab bar shows the old title until the app said the new one, off the main thread.
            nonisolated(unsafe) let element = window.element
            titleQueue.async { [weak self] in
                let answer: AX.Answer<String> = AX.ask(element, kAXTitleAttribute)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, let window = self.windows[known] else { return }
                        // Without an answer, the title is asked for again when it is next shown.
                        guard case let .value(title) = answer, self.titleGenerations[known] == generation else {
                            return window.expireTitle()
                        }
                        window.noteTitle(title)
                        if self.autoTiler?.findStack(known) != nil { self.scheduleStacksRefresh() }
                    }
                }
            }

        case .appHidden:
            // The trees are saved whole. Each window alone loses its place when the forks around it empty.
            let leaving = Set(windows.values.filter { $0.pid == pid && autoTiler?.isAttached($0.id) == true }.map(\.id))
            let before = autoTiler?.forest.snapshot().trees.filter { !leaving.isDisjoint(with: $0.windows) } ?? []
            for window in windows.values where window.pid == pid {
                window.expireAnswers()
                onMinimize(window.id, minimized: true)
            }
            if let autoTiler, !before.isEmpty {
                hiddenTrees[pid] = (before.map { LeftTree(before: $0, after: autoTiler.snapshot(of: $0.key)) }, leaving)
            }

        case .appShown:
            // The windows return to their tiles at once. An app that still counts as hidden
            // gets a second look.
            for (delay, last) in [(0.0, false), (0.1, true)] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    MainActor.assumeIsolated { self?.onAppShown(pid, last: last) }
                }
            }
        }
    }

    /// Returns the windows of an app that is shown again to their tiles. `last` is false for the first look.
    private func onAppShown(_ pid: pid_t, last: Bool) {
        for window in windows.values where window.pid == pid {
            window.expireAnswers()
        }
        if let autoTiler, let hidden = hiddenTrees[pid] {
            let back = hidden.windows.filter { windows[$0] != nil && minimizedAttachments[$0] != nil }
            func returns(_ id: WindowID) -> Bool {
                back.contains(id) && !floating.contains(id) && isTilable(id)
            }
            // On the first look some windows may still count as hidden. The trees wait for all of them.
            guard last || back.allSatisfy(returns) else { return }
            hiddenTrees.removeValue(forKey: pid)
            for left in hidden.trees {
                let key = left.before.key
                let returning = hidden.windows.intersection(left.before.windows)
                guard autoTiler.rebuild(left, returning: returning, keep: { returns($0) && self.actualKey(of: $0) == key })
                else { continue }
                Log.debug("put the tree of \(key) back as it was before app \(pid) was hidden")
                for id in returning where autoTiler.isAttached(id) {
                    minimizedAttachments.removeValue(forKey: id)
                    leftTrees.removeValue(forKey: id)
                }
            }
        }
        // A window whose tree changed meanwhile returns by itself.
        for window in windows.values where window.pid == pid {
            onMinimize(window.id, minimized: false)
        }
    }

    /// Looks at a window that its app just made. `first` is false for the looks a moment later.
    private func onWindowCreated(_ element: AXUIElement, _ observer: AppObserver, first: Bool) {
        guard let window = register(element, observer) else { return }
        // A new tab takes the tile of the tab before it, once that tab is off screen. That takes a moment.
        if first, tabbedApps.contains(window.bundleID) { return }
        // Some apps make a window before they show it. A tile for it would be an empty place
        // until then. The window is tiled when it shows up on screen.
        guard Displays.onScreenFrame(of: window.id) != nil else { return }
        // A window that just opened can still change what it says about itself.
        window.expireAnswers()
        levels.removeValue(forKey: window.id)
        if !first, autoTiler?.isAttached(window.id) == true, !isTilable(window.id) {
            // It goes back to its frame from before it got the tile.
            Log.debug("window \(window.id) cannot tile after all; untiling it")
            autoTiler?.detachWindow(window.id)
            return
        }
        autoTileIfNeeded(window.id)
    }

    /// Tiles a window that is not in the tree yet.
    ///
    /// A native tab takes the tile of the tab it replaced on screen.
    private func autoTileIfNeeded(_ id: WindowID) {
        guard let autoTiler, !autoTiler.isAttached(id), isTilable(id), minimizedAttachments[id] == nil else { return }
        // A saved tree of this Space takes the window back to its old place.
        restoreSavedTrees()
        guard !autoTiler.isAttached(id) else { return }
        if let sibling = tabSibling(of: id) {
            Log.debug("window \(id) replaces tab \(sibling)")
            closingTabs.removeValue(forKey: sibling)
            autoTiler.replace(sibling, with: id)
            return
        }
        if let closed = closedTab(replacedBy: id) {
            // The app uses native tabs after all. Its next closed window keeps its tile for the next tab.
            Log.debug("window \(id) is a tab that replaces the closed window \(closed.id); \(closed.bundleID) uses tabs")
            closedTiles.removeValue(forKey: closed.id)
            if !closed.bundleID.isEmpty {
                tabbedApps.insert(closed.bundleID)
                scheduleLayoutSave()
            }
            if autoTiler.workspace(of: closed.place) == actualKey(of: id), autoTiler.restore(id, to: closed.place) { return }
        }
        if returnsToItsTree(id) { return }
        autoTiler.autoTile(id, ignoreFocus: false)
    }

    /// Finds the tiled tab that a window replaced.
    ///
    /// macOS shows only the selected tab of a tab group, at the group's frame.
    /// The replaced tab is either hidden now, or was just closed.
    private func tabSibling(of id: WindowID) -> WindowID? {
        guard let autoTiler, let window = windows[id], let frame = currentFrame(of: id),
              let key = actualKey(of: id, frame: frame)
        else { return nil }

        for (other, closing) in closingTabs
            where closing.pid == window.pid && autoTiler.isAttached(other) && closing.frame.approximatelyEquals(frame, tolerance: 4)
        {
            return other
        }

        let visible = Set(Displays.onScreenWindowIDs())
        guard visible.contains(id) else { return nil }
        for other in windows.values where other.id != id && other.pid == window.pid && !visible.contains(other.id) {
            guard autoTiler.isAttached(other.id), !other.isMinimized, workspaceKey(of: other.id) == key,
                  let otherFrame = other.frame, otherFrame.approximatelyEquals(frame, tolerance: 4)
            else { continue }
            return other.id
        }
        return nil
    }

    /// Finds the window that closed a moment ago at the frame where a new window of the same app shows now.
    private func closedTab(replacedBy id: WindowID) -> (id: WindowID, bundleID: String, place: AutoTiler.Attachment)? {
        guard !closedTiles.isEmpty, let window = windows[id], let frame = currentFrame(of: id) else { return nil }
        for (other, closed) in closedTiles where closed.pid == window.pid && closed.frame.approximatelyEquals(frame, tolerance: 4) {
            return (other, closed.bundleID, closed.place)
        }
        return nil
    }

    /// Compares a tiled window with its tile after `delay`.
    ///
    /// The first notice counts, so a later change cannot push the look back.
    private func scheduleCheck(_ id: WindowID, after delay: TimeInterval) {
        guard pendingChecks[id] == nil else { return }
        let now = Date()
        pendingChecks[id] = (now, now.addingTimeInterval(delay))
        wakeChecks(at: now.addingTimeInterval(delay))
    }

    /// Runs the checks at `date`, unless an earlier run is set already. That run sets the next one.
    private func wakeChecks(at date: Date) {
        if let checkWake, checkWake <= date { return }
        checkWake = date
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, date.timeIntervalSinceNow) + 0.01) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.checkWake == date { self.checkWake = nil }
                self.runChecks()
            }
        }
    }

    /// Moves the tiled windows that are due and not at their tiles there.
    ///
    /// This is what keeps every window in its tile. A window can miss its tile for many reasons:
    /// its app was busy, it still animated, or it restored an old frame after it opened. The
    /// window goes to its tile again, a few times, until it is there or `keeper` lets it be.
    private func runChecks() {
        guard !pendingChecks.isEmpty else { return }
        guard let autoTiler else {
            pendingChecks.removeAll()
            return
        }
        let now = Date()
        // The frames are wrong while a Space switch settles, and a window that the mouse holds
        // is not in its tile on purpose. The checks wait, and nothing is lost.
        let uptime = ProcessInfo.processInfo.systemUptime
        let wait = spaceSwitches.remaining(at: uptime)
        var held = isMouseDown || stackDrag != nil || SpaceMover.isMoving
            || mouse?.isBusy(generation: spaceSwitches.generation) == true
        // Right after the button went up, the drop of a dragged window may not be known yet.
        if held { lastHeld = uptime } else { held = uptime - lastHeld < 0.3 }
        if wait > 0 || held {
            let later = now.addingTimeInterval(wait > 0 ? wait + 0.05 : 0.2)
            for (id, entry) in pendingChecks where entry.due < later {
                pendingChecks[id]?.due = later
            }
            wakeChecks(at: later)
            return
        }

        let followers = Set(stackFollowers.values.joined().map(\.id))
        var retile = Set<WindowID>()
        for (id, entry) in pendingChecks where entry.due <= now {
            // A window that glides, or waits for its stack's selected tab, is checked when it arrives.
            guard let window = windows[id], autoTiler.isAttached(id), let tile = lastApplied[id], maximized[id] == nil,
                  animator.target(of: id) == nil, !followers.contains(id)
            else {
                pendingChecks.removeValue(forKey: id)
                continue
            }
            // An app needs a moment to apply a frame, and more after each try.
            let ready = (lastSet[id] ?? .distantPast).addingTimeInterval(keeper.settleTime(id, tile: tile))
            if now < ready {
                pendingChecks[id]?.due = ready
                continue
            }
            pendingChecks.removeValue(forKey: id)
            if Displays.isNormalLevel(id) == false {
                // The window went above the others after it got its tile, or its level was not
                // known yet then. It floats, back at its frame from before.
                Log.debug("window \(id) stays above the other windows; floating it")
                levels[id] = (false, ProcessInfo.processInfo.systemUptime)
                autoTiler.detachWindow(id)
                continue
            }
            // The window server knows a window in its tile without a call to the app.
            if let server = Displays.onScreenFrame(of: id), server.approximatelyEquals(tile, tolerance: 1) {
                if judge(window, frame: server, tile: tile, noticed: entry.noticed) { retile.insert(id) }
                continue
            }
            // For any other frame the app answers: the window server reports thumbnails in Mission
            // Control. A busy app takes its time for that, so it is asked off the main thread.
            askForFrame(window, tile: tile, noticed: entry.noticed)
        }

        scheduleHint()
        for id in retile {
            autoTiler.reflow(id)
        }
        if let next = pendingChecks.values.map(\.due).min() { wakeChecks(at: next) }
    }

    /// Asks a window's app for its frame off the main thread, and judges the window by the answer.
    private func askForFrame(_ window: ManagedWindow, tile: Rect, noticed: Date) {
        let id = window.id
        guard askedForFrame.insert(id).inserted else {
            // The answer on its way is about the window as it was. It is checked again after it.
            checkAfterAnswer.insert(id)
            return
        }
        let asked = Date()
        // Accessibility elements may be used from any thread.
        nonisolated(unsafe) let element = window.element
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let fullscreen: Bool = AX.get(element, "AXFullScreen") ?? false
            let frame = fullscreen ? nil : AX.frame(element)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.frameAnswered(id, tile: tile, noticed: noticed, asked: asked, fullscreen: fullscreen, frame: frame)
                }
            }
        }
    }

    private func frameAnswered(_ id: WindowID, tile: Rect, noticed: Date, asked: Date, fullscreen: Bool, frame: Rect?) {
        askedForFrame.remove(id)
        let again = checkAfterAnswer.remove(id) != nil
        guard let autoTiler, let window = windows[id], autoTiler.isAttached(id) else { return }
        defer { if again, autoTiler.isAttached(id) { scheduleCheck(id, after: 0) } }
        if fullscreen {
            // Native full screen moves the window to its own Space.
            detachQuietly(id)
            return
        }
        // A silent app is tiled again when it answers.
        guard let frame else { return }
        // The answer is about the window as it was when the app was asked. If Pop Mac moved the
        // window since, or the mouse took it, a later check judges it.
        let moved = lastApplied[id] != tile || animator.target(of: id) != nil || (lastSet[id] ?? .distantPast) > asked
        let uptime = ProcessInfo.processInfo.systemUptime
        var held = isMouseDown || stackDrag != nil || SpaceMover.isMoving || isSwitchingSpaces
            || mouse?.isBusy(generation: spaceSwitches.generation) == true
        // Right after the button went up, the drop of a dragged window may not be known yet.
        if held { lastHeld = uptime } else { held = uptime - lastHeld < 0.3 }
        guard !moved, !held, maximized[id] == nil else {
            if !moved { scheduleCheck(id, after: 0.2) }
            return
        }
        if judge(window, frame: frame, tile: tile, noticed: noticed) { autoTiler.reflow(id) }
        scheduleHint()
    }

    /// Decides about a tiled window at `frame`, and acts on it. Returns true if its tree needs a new layout.
    private func judge(_ window: ManagedWindow, frame: Rect, tile: Rect, noticed: Date) -> Bool {
        let id = window.id
        // After a click, the change may be the user's, as the zoom of a double-click on the title bar. It is no answer.
        let sinceSet = wasClickedSinceSet(id) ? .infinity : max(0, noticed.timeIntervalSince(lastSet[id] ?? .distantPast))
        switch keeper.check(id, frame: frame, tile: tile, sinceSet: sinceSet, now: ProcessInfo.processInfo.systemUptime) {
        case .inPlace:
            if frame.approximatelyEquals(tile, tolerance: 2) {
                forgetMinimum(id, accepted: frame)
                maximumSizes.observe(id, frame: frame, tile: tile)
            }
        case .place:
            // A slow app can grow its window after Pop Mac took it for one that cannot grow.
            if maximumSizes.observe(id, frame: frame, tile: tile) { return true }
            Log.debug("window \(id) is at \(frame), not in its tile \(tile); moving it there")
            place(window, in: tile)
        case .keepsOwnSize:
            Log.debug("window \(id) keeps its own frame \(frame) in its tile \(tile)")
            // The window of a busy app looks the same. Its size counts as a maximum when no second look is left.
            if keeper.neverTookTile(id, tile: tile), scheduleSecondLook(id, tile: tile) { return false }
            return learnMaximum(id, tile: tile, frame: frame)
        case .refuses:
            // A window that is larger than its tile gets a tile that fits, and its neighbors the rest.
            if learnMinimum(id, target: tile, frame: frame) {
                if probedMinimums[id] != minimumSizes[id] {
                    let refused = Size(width: tile.width, height: tile.height)
                    secondLooks[id] = (ProcessInfo.processInfo.systemUptime + 4, .minimum(refused: refused))
                }
                return true
            }
            Log.debug("window \(id) stays at \(frame), not in its tile \(tile)")
            // A window at its known minimum is as small as it gets: its tile has no room for it,
            // as when two windows side by side both need more than their half. It is left alone.
            // The window must be at its tile's corner, every side that is off the tile at its
            // minimum, and one side larger than the tile.
            let atMinimum = minimumSizes[id].map { minimum in
                let width = abs(frame.width - tile.width) <= 2 || (minimum.width > 0 && abs(minimum.width - frame.width) <= 2)
                let height = abs(frame.height - tile.height) <= 2 || (minimum.height > 0 && abs(minimum.height - frame.height) <= 2)
                let atOrigin = abs(frame.x - tile.x) <= 2 && abs(frame.y - tile.y) <= 2
                return atOrigin && width && height && (frame.width > tile.width + 2 || frame.height > tile.height + 2)
            } ?? false
            if !atMinimum, scheduleSecondLook(id, tile: tile) { return false }
            // System Settings is a few points taller than its tile, and has a maximum width.
            return learnMaximum(id, tile: tile, frame: frame)
        case .givesUp:
            Log.info("window \(id) keeps leaving its tile; it stays at \(frame)")
        }
        return false
    }

    /// Moves a window to its tile, and checks its frame when it arrives.
    /// Plans one more try to put a window in `tile`, which it did not take. Returns false if it needs none.
    private func scheduleSecondLook(_ id: WindowID, tile: Rect) -> Bool {
        // A window that moved since it got the tile was not too busy: its app answered with this
        // frame, as a terminal does, whose size is a whole number of characters.
        // Neither was a window that kept this frame in its tile before: that size is its own.
        if let before = beforeTile[id], before.tile == tile, let now = Displays.onScreenFrame(of: id),
           before.kept || !now.approximatelyEquals(before.frame, tolerance: 2) { return false }
        let count = lookedAgain[id].flatMap { $0.tile == tile ? $0.count : nil } ?? 0
        guard count < 2 else { return false }
        secondLooks[id] = (ProcessInfo.processInfo.systemUptime + (count == 0 ? 2 : 8), .ownSize(tile: tile))
        return true
    }

    /// Asks the apps of windows that kept a wrong size once more, now that they had time.
    private func runSecondLooks() {
        let now = ProcessInfo.processInfo.systemUptime
        // A window that the mouse holds or just dropped is not in its tile on purpose. The looks wait.
        guard stackDrag == nil, mouse?.isBusy(generation: spaceSwitches.generation) != true, now - lastHeld >= 0.3 else { return }
        for (id, entry) in secondLooks where entry.due <= now {
            // A window that still moves or waits for a check gets its look on a later turn.
            guard animator.target(of: id) == nil, pendingChecks[id] == nil else { continue }
            secondLooks.removeValue(forKey: id)
            guard let window = windows[id], autoTiler?.isAttached(id) == true, maximized[id] == nil,
                  Displays.onScreenFrame(of: id) != nil, !window.isFullscreen
            else { continue }
            switch entry.look {
            case let .ownSize(tile):
                guard lastApplied[id] == tile else { continue }
                Log.debug("window \(id) is not in its tile \(tile); trying once more")
                lookedAgain[id] = (tile, (lookedAgain[id].flatMap { $0.tile == tile ? $0.count : nil } ?? 0) + 1)
                keeper.leftTile(id)
                place(window, in: tile)
            case let .minimum(refused):
                // Only a window whose tile is as small as its minimum is asked. In a larger tile
                // it would shrink to its real minimum, and no longer fill the tile.
                guard let minimum = minimumSizes[id], let tile = lastApplied[id],
                      minimum.width == 0 || tile.width <= minimum.width + 2,
                      minimum.height == 0 || tile.height <= minimum.height + 2
                else { continue }
                probedMinimums[id] = minimum
                probeMinimum(window, minimum: minimum, refused: refused)
            }
        }
    }

    /// Asks a window for the size that it refused, to see whether its learned minimum is real.
    ///
    /// A window with a real minimum does not change. A window that was only slow shrinks, loses
    /// the minimum, and gets the tile that the layout meant for it. The app is asked off the main thread.
    private func probeMinimum(_ window: ManagedWindow, minimum: Size, refused: Size) {
        let id = window.id
        // Accessibility elements may be used from any thread.
        nonisolated(unsafe) let element = window.element
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let before = AX.size(element) else { return }
            // The answer may have taken a while. A window that left its tile meanwhile, as one
            // that the user floated, is not resized.
            let wanted = DispatchQueue.main.sync {
                MainActor.assumeIsolated { self?.wantsProbe(id, minimum: minimum) ?? false }
            }
            guard wanted else { return }
            // Only the sides with a learned minimum are asked for.
            let width = minimum.width > 0 ? refused.width : Double(before.width)
            let height = minimum.height > 0 ? refused.height : Double(before.height)
            AX.setSize(element, CGSize(width: width, height: height))
            guard let after = AX.size(element) else { return }
            let taken = Size(width: Double(after.width), height: Double(after.height))
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.minimumProbed(id, minimum: minimum, refused: refused, taken: taken) }
            }
        }
    }

    /// True if the window is still in the tile that its learned minimum is for, and at rest there.
    private func wantsProbe(_ id: WindowID, minimum: Size) -> Bool {
        autoTiler?.isAttached(id) == true && minimumSizes[id] == minimum && animator.target(of: id) == nil
            && !isMouseDown && maximized[id] == nil
    }

    private func minimumProbed(_ id: WindowID, minimum: Size, refused: Size, taken: Size) {
        guard autoTiler?.isAttached(id) == true, var size = minimumSizes[id], size == minimum else { return }
        // A side that got shorter than the minimum is not a minimum. What the window took instead is,
        // unless that is the size it was asked for.
        if size.width > 0, taken.width < size.width - 2 { size.width = taken.width > refused.width + 2 ? taken.width : 0 }
        if size.height > 0, taken.height < size.height - 2 { size.height = taken.height > refused.height + 2 ? taken.height : 0 }
        guard size != minimum else {
            // The minimum held, so it is saved. The window may have changed size for the
            // question. It goes back to its tile.
            confirmedMinimums[id] = minimum
            scheduleLayoutSave()
            scheduleCheck(id, after: 0)
            return
        }
        Log.debug("window \(id) takes \(taken.width) x \(taken.height) after all; its app was only slow")
        minimumSizes[id] = size.width > 0 || size.height > 0 ? size : nil
        // What the window took when it was asked for less is its minimum, seen at first hand.
        // It needs no further question, and is saved.
        probedMinimums[id] = minimumSizes[id]
        confirmedMinimums[id] = minimumSizes[id]
        scheduleLayoutSave()
        keeper.leftTile(id)
        autoTiler?.reflow(id)
    }

    private func place(_ window: ManagedWindow, in tile: Rect) {
        let id = window.id
        lastSet[id] = Date()
        move(window, to: tile) { [weak self] in
            guard let self else { return }
            arrived(id, at: tile)
            placeFollowers(of: id)
        }
    }

    private func onDestroy(_ id: WindowID) {
        if tileMode?.window == id { exitTileMode() }
        defer { scheduleHint() }
        // Closing the focused tab of a stack focuses the tab that takes its place.
        let closedStack = prevFocused[1] == id ? autoTiler?.findStack(id)?.stack : nil
        let detach = { [weak self] in
            guard let self else { return }
            autoTiler?.detachWindow(id)
            if let closedStack, closedStack.active != id, autoTiler?.isAttached(closedStack.active) == true {
                activate(closedStack.active, moveCursor: false)
            }
        }

        if prevFocused[0] == id {
            prevFocused[0] = nil
        } else if prevFocused[1] == id {
            prevFocused[1] = prevFocused[0]
            prevFocused[0] = nil
        }

        let closed = windows.removeValue(forKey: id)
        stopAnimation(id)
        if let autoTiler, autoTiler.isAttached(id), let closed, let frame = lastApplied[id] {
            if tabbedApps.contains(closed.bundleID) {
                // Wait briefly: if this was a native tab, the next tab takes its tile.
                closingTabs[id] = (closed.pid, frame)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.closingTabs.removeValue(forKey: id) != nil else { return }
                        detach()
                    }
                }
            } else {
                // The neighbors fill the tile at once. If a tab of the app shows up there after all,
                // it gets the place back, and the app is known for tabs from then on.
                if let place = autoTiler.attachment(of: id) {
                    closedTiles[id] = (closed.pid, closed.bundleID, frame, place)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                        MainActor.assumeIsolated { _ = self?.closedTiles.removeValue(forKey: id) }
                    }
                }
                detach()
            }
        } else {
            detach()
        }
        lastSet.removeValue(forKey: id)
        lastClicked.removeValue(forKey: id)
        lastApplied.removeValue(forKey: id)
        minimumSizes.removeValue(forKey: id)
        keeper.forget(id)
        maximumSizes.forget(id)
        secondLooks.removeValue(forKey: id)
        lookedAgain.removeValue(forKey: id)
        probedMinimums.removeValue(forKey: id)
        confirmedMinimums.removeValue(forKey: id)
        beforeTile.removeValue(forKey: id)
        titleGenerations.removeValue(forKey: id)
        askedForFrame.remove(id)
        checkAfterAnswer.remove(id)
        levels.removeValue(forKey: id)
        pendingChecks.removeValue(forKey: id)
        floating.remove(id)
        forceTile.remove(id)
        maximized.removeValue(forKey: id)
        prevRect.removeValue(forKey: id)
        minimizedAttachments.removeValue(forKey: id)
        leftTrees.removeValue(forKey: id)
    }

    func onFocused(_ window: ManagedWindow) {
        hintWaitStart = nil
        if prevFocused[1] != window.id {
            prevFocused[0] = prevFocused[1]
            prevFocused[1] = window.id
        }

        if let stack = autoTiler?.findStack(window.id)?.stack, stack.active != window.id {
            stack.active = window.id
            scheduleStacksRefresh()
        }

        // Every window that can tile is tiled, for example after leaving full screen.
        autoTileIfNeeded(window.id)
        scheduleHint()

        if settings.logOnFocus {
            var message = window.describe()
            if let fork = autoTiler?.attached[window.id] {
                message += "\n  fork: \(fork.id), workspace: \(fork.workspace)"
            }
            Log.info(message, private: "title: \"\(window.title)\"")
        }
    }

    /// Asks for the focused window again a moment later, and twice.
    ///
    /// Mission Control and App Exposé report the window that the user picked while the
    /// Dock is still frontmost, and the app's activation can come before its focus moves.
    /// Without a second look, the outline stays on the window that had focus before.
    private func scheduleFocusCheck() {
        for delay in [0.3, 0.8] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let focused = self.focusedWindow(), focused.id != self.prevFocused[1] {
                        self.onFocused(focused)
                    } else {
                        self.scheduleHint()
                    }
                }
            }
        }
    }

    private func onMinimize(_ id: WindowID, minimized: Bool) {
        if id == prevFocused[1] { scheduleHint() }
        guard let autoTiler else { return }

        if minimized {
            if let attachment = autoTiler.attachment(of: id) {
                minimizedAttachments[id] = attachment
                // The fork of the window goes when the window leaves it, unless it is the top one.
                // The whole tree is kept too, to put the window back from.
                let before = autoTiler.forest.snapshot().trees.first { $0.windows.contains(id) }
                autoTiler.detachWindow(id)
                leftTrees[id] = before.map { LeftTree(before: $0, after: autoTiler.snapshot(of: $0.key)) }
            }
        } else if !floating.contains(id), !autoTiler.isAttached(id), isTilable(id) {
            // Return to the old place, unless the window came back on another Space.
            if let attachment = minimizedAttachments.removeValue(forKey: id),
               autoTiler.workspace(of: attachment) == actualKey(of: id),
               autoTiler.restore(id, to: attachment)
            {
                leftTrees.removeValue(forKey: id)
                return
            }
            if returnsToItsTree(id) { return }
            autoTiler.autoTile(id)
        }
    }

    // MARK: - Spaces and displays

    private func onSpaceChanged() {
        spaceSwitches.switched(at: ProcessInfo.processInfo.systemUptime)
        exitTileMode()
        // A dragged stack's windows stay on their Space. They go back to their tiles there.
        cancelStackDrag(buttonDown: isMouseDown)
        // Each Space keeps its own outline, which slides in and out with the Space.
        // A failed query of the Spaces keeps them all.
        let spaces = Set(Spaces.allSpaces().values.joined())
        if !spaces.isEmpty { hint.keep(spaces: spaces) }
        // The tab bars of the Space that comes into view show what changed while it was away.
        scheduleStacksRefresh()
        scheduleFocusCheck()
        mouse?.spaceChanged()
        offscreenStrikes.removeAll()
        untiledStrikes.removeAll()
        scheduleSpaceScan()
    }

    /// Every switch restarts the quiet period, including switches in a rapid sequence.
    private func scheduleSpaceScan() {
        spaceScan?.cancel()
        let scan = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.scanVisibleWindows() }
        }
        spaceScan = scan
        DispatchQueue.main.asyncAfter(deadline: .now() + SpaceSwitchClock.quietPeriod, execute: scan)
    }

    /// Keeps the trees in step with windows that moved between Spaces.
    ///
    /// Mission Control and the window menu can move a window to another Space
    /// without a Space switch, and without any event for it.
    /// - A window that left is still in the tree of a visible Space, but no
    ///   longer on screen. It leaves the tree, so the others fill its tile.
    /// - A window that arrived is on screen, but in no tree. It gets tiled.
    ///
    /// A window must be gone on three checks in a row, and there on two, which takes about a
    /// second. Windows also leave and enter the screen for a moment while a Space switch animates.
    private func checkDepartedWindows(slowTurn: Bool) {
        guard !isSwitchingSpaces, let autoTiler, !isMouseDown, !SpaceMover.isMoving else { return }

        let onScreen = Displays.onScreenWindows()
        let visible = Set(onScreen.map(\.id))
        let visibleKeys = Set(displays.map { currentKey(of: $0) })
        var strikes: [WindowID: Int] = [:]

        // A tiled window that is not at its tile goes there, also when its change sent no event.
        // The window server's frames need no call to the apps. The check asks the app.
        if slowTurn {
            runSecondLooks()
            // A window that sent no event when it opened is found here.
            registerAllWindows(onlyUnknown: true)
        }
        // It runs on the slow turns only: while Mission Control shows the windows elsewhere, every
        // window would have its app asked on every turn.
        for window in onScreen where slowTurn && autoTiler.isAttached(window.id) && stackDrag == nil {
            let id = window.id
            guard pendingChecks[id] == nil, animator.target(of: id) == nil, maximized[id] == nil, let tile = lastApplied[id],
                  !window.frame.approximatelyEquals(tile, tolerance: 2), !keeper.isInPlace(id, frame: window.frame, tile: tile)
            else { continue }
            scheduleCheck(id, after: 0.3)
        }

        // A window whose title now matches a user's float rule leaves its tile.
        for id in Array(autoTiler.attached.keys) where slowTurn && visible.contains(id) && !forceTile.contains(id) {
            if let window = windows[id], matchesFloatRule(window) {
                Log.debug("window \(id) matches a float rule now; floating it")
                autoTiler.detachWindow(id)
            }
        }

        for (id, fork) in autoTiler.attached where !visible.contains(id) {
            // The tree's Space is checked first. Most windows out of view are on another Space,
            // and this check needs no call to their apps.
            guard visibleKeys.contains(autoTiler.forest.toplevel(of: fork).workspace),
                  let window = windows[id], !window.isHidden, !window.isMinimized
            else { continue }

            let count = (offscreenStrikes[id] ?? 0) + 1
            if count >= 3 {
                Log.debug("window \(id) left the visible Space; untiling it")
                detachQuietly(id)
            } else {
                strikes[id] = count
            }
        }
        offscreenStrikes = strikes

        var untiled: [WindowID: Int] = [:]
        for id in visible where windows[id] != nil && !autoTiler.isAttached(id) {
            guard !floating.contains(id), minimizedAttachments[id] == nil, isTilable(id) else { continue }
            let count = (untiledStrikes[id] ?? 0) + 1
            if count >= 2 {
                Log.debug("window \(id) arrived on the visible Space; tiling it")
                autoTileIfNeeded(id)
            } else {
                untiled[id] = count
            }
        }
        untiledStrikes = untiled
    }

    /// Finds new windows on the visible Spaces, and fixes windows that changed Space.
    func scanVisibleWindows() {
        // A window that the mouse drags across Spaces is placed by its drop, not by the scan.
        guard !isSwitchingSpaces, mouse?.isBusy(generation: spaceSwitches.generation) != true else {
            scheduleSpaceScan()
            return
        }
        displays = Displays.all()
        // The windows of a Space are not known before the first visit, the minimized ones included.
        // After that, only the apps with a new window on screen are asked.
        let keys = Set(displays.map { currentKey(of: $0) })
        registerAllWindows(onlyUnknown: keys.isSubset(of: scannedSpaces))
        scannedSpaces.formUnion(keys)

        if let autoTiler {
            restoreSavedTrees()
            let visible = Displays.onScreenWindowIDs()
            for id in visible.reversed() {
                guard windows[id] != nil else { continue }
                if let fork = autoTiler.attached[id] {
                    let key = autoTiler.forest.toplevel(of: fork).workspace
                    if !isTilable(id) {
                        detachQuietly(id)
                    } else if let actual = actualKey(of: id), actual != key {
                        Log.debug("window \(id) moved from \(key) to \(actual)")
                        detachQuietly(id)
                        autoTiler.attachToWorkspace(id, key: actual)
                    }
                } else if !floating.contains(id), isTilable(id), minimizedAttachments[id] == nil, !returnsToItsTree(id) { autoTiler.autoTile(
                    id,
                    ignoreFocus: true
                ) }
            }
        }

        scheduleStacksRefresh()
        if let focused = focusedWindow() { onFocused(focused) }
    }

    private func onDisplaysChanged() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated { self?.rearrangeDisplays() }
        }
    }

    private func rearrangeDisplays() {
        displays = Displays.all()
        guard let autoTiler else { return }

        let present = Set(displays.map(\.id))
        var orphans: [WindowID] = []
        for (key, fork) in autoTiler.forest.toplevels where !present.contains(key.monitor) {
            orphans += autoTiler.forest.windows(in: fork)
        }
        for id in orphans { detachQuietly(id) }
        for id in orphans where isTilable(id) { autoTiler.autoTile(id, ignoreFocus: true) }

        autoTiler.updateAllToplevels()
    }

    func display(_ id: MonitorID) -> Display? {
        displays.first { $0.id == id }
    }

    /// The workspace key of a display's current Space.
    func currentKey(of display: Display) -> WorkspaceKey {
        WorkspaceKey(monitor: display.id, space: Displays.currentSpace(of: display))
    }

    /// The workspace key from the window's real frame and Space.
    func actualKey(of id: WindowID, frame: Rect? = nil) -> WorkspaceKey? {
        // The window server's frame needs no call to the app, but it slides with a Space switch.
        // The app reports its real frame then, and for a window that is not on screen.
        guard windows[id] != nil, let frame = frame ?? currentFrame(of: id),
              let display = Displays.display(for: frame, in: displays)
        else { return nil }
        // After a window crosses displays, macOS can still report its old display's Space.
        // Trust the reported Space only if it belongs to the window's display.
        let all = Spaces.allSpaces()
        let spacesOfDisplay = all[display.uuid] ?? all["Main"] ?? []
        if let space = Spaces.space(of: id), spacesOfDisplay.contains(space) {
            return WorkspaceKey(monitor: display.id, space: space)
        }
        return WorkspaceKey(monitor: display.id, space: Displays.currentSpace(of: display))
    }

    // MARK: - Tiling state

    func isTilable(_ id: WindowID) -> Bool {
        // The checks that need no answer from the window's app come first.
        guard let window = windows[id], !floating.contains(id), !window.isHidden,
              window.isStandard, !window.isMinimized, !window.isFullscreen else { return false }
        // A window that its app keeps above the others floats, like Meet's picture-in-picture window.
        // A window that the window server does not know yet waits: it is looked at again
        // a moment after it opened.
        guard isNormalLevel(id) else { return false }
        if matchesFloatRule(window) {
            return forceTile.contains(id)
        }
        return window.isResizable
    }

    /// True if the window is on the level of normal windows, as far as the window server knows it.
    ///
    /// The answer is kept for two seconds. A drag preview asks for every window of a tree,
    /// many times a second, and a window seldom changes its level.
    private func isNormalLevel(_ id: WindowID) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if let known = levels[id], now - known.time < 2 { return known.normal }
        guard let normal = Displays.isNormalLevel(id) else { return false }
        levels[id] = (normal, now)
        return normal
    }

    /// True if the window matches a float rule in the config.
    func matchesFloatRule(_ window: ManagedWindow) -> Bool {
        FloatRules.windowShallFloat(appName: window.appName, bundleID: window.bundleID, title: window.title, userRules: settings.floatRules)
    }

    func autoTileOn() {
        if autoTiler != nil { return }
        let tiler = AutoTiler(env: self, gapInner: settings.gapInner)
        tiler.forest.tabHeight = 26
        tiler.forest.onAttach = { [weak self] id in self?.onTileAttach(id) }
        tiler.forest.onDetach = { [weak self] id in self?.onTileDetach(id) }
        autoTiler = tiler

        if !settings.tileByDefault {
            settings.tileByDefault = true
            save()
        }

        // The layout from before a restart, or from before tiling was turned off.
        let saved = SavedLayout.load()
        savedTrees = saved?.trees ?? []
        for label in saved?.tabs ?? [] where tabLabels[label.window] == nil {
            tabLabels[label.window] = label
        }
        tabbedApps.formUnion(saved?.tabbedApps ?? [])
        // A window keeps its minimum size over a restart of Pop Mac. Without it, the window would
        // overlap its neighbor again until Pop Mac saw that it does not shrink.
        // Windows on other Spaces are not tracked yet. They get theirs when they are.
        for minimum in saved?.minimums ?? [] where savedMinimums[minimum.window] == nil {
            savedMinimums[minimum.window] = minimum
        }
        for window in windows.values {
            restoreMinimum(of: window)
        }

        // Rebuild the saved layout first, with its stacks. Then tile the other windows
        // from back to front, so the frontmost window is split last.
        // Each window moves once, to its final tile.
        tiler.batch {
            restoreSavedTrees()
            for id in Displays.onScreenWindowIDs().reversed() where windows[id] != nil && isTilable(id) && !tiler.isAttached(id) {
                tiler.autoTile(id, ignoreFocus: true)
            }
        }
        onStateChange?()
    }

    func autoTileOff() {
        guard let tiler = autoTiler else { return }
        exitTileMode()
        cancelStackDrag(buttonDown: isMouseDown)
        // Turning tiling on again rebuilds this layout, with its stacks.
        saveLayout()
        tiler.destroy()
        // Windows stay where they are, instead of returning to their frames from before tiling.
        pendingRestore.removeAll()
        prevRect.removeAll()
        autoTiler = nil
        tabs.removeAll()
        savedTrees.removeAll()
        minimizedAttachments.removeAll()
        // These places are in the trees of the tiler that is gone.
        closedTiles.removeAll()
        leftTrees.removeAll()
        hiddenTrees.removeAll()

        if settings.tileByDefault {
            settings.tileByDefault = false
            save()
        }
        onStateChange?()
    }

    func toggleTiling() {
        autoTiler == nil ? autoTileOn() : autoTileOff()
    }

    func retileAll() {
        autoTiler?.updateAllToplevels()
    }

    private func onTileAttach(_ id: WindowID) {
        Log.debug("window \(id) joins the tree")
        // The tree that the window left before says nothing once it is in a tree again.
        leftTrees.removeValue(forKey: id)
        maximized.removeValue(forKey: id)
        if let rect = pendingRestore.removeValue(forKey: id) {
            prevRect[id] = rect
        } else if prevRect[id] == nil, let frame = currentFrame(of: id) {
            prevRect[id] = frame
        }
    }

    /// Returns a window to its pre-tiling frame, unless it is re-attached in the same turn.
    private func onTileDetach(_ id: WindowID) {
        Log.debug("window \(id) leaves the tree")
        maximized.removeValue(forKey: id)
        keeper.leftTile(id)
        secondLooks.removeValue(forKey: id)
        lookedAgain.removeValue(forKey: id)
        guard let rect = prevRect.removeValue(forKey: id) else { return }
        pendingRestore[id] = rect
        guard !restoreScheduled else { return }
        restoreScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.flushRestores() }
        }
    }

    private func flushRestores() {
        restoreScheduled = false
        let pending = pendingRestore
        pendingRestore.removeAll()
        for (id, rect) in pending {
            guard let window = windows[id] else { continue }
            if autoTiler?.isAttached(id) == true || window.isMinimized || window.isHidden {
                prevRect[id] = rect
                continue
            }
            move(window, to: rect)
        }
        scheduleHint()
    }

    /// Puts the tree that a window left back as it was, with the window in its old place.
    ///
    /// False if the window left no tree, came back on another Space, or the tree changed meanwhile.
    private func returnsToItsTree(_ id: WindowID) -> Bool {
        guard let autoTiler, let left = leftTrees.removeValue(forKey: id), left.before.key == actualKey(of: id),
              autoTiler.rebuild(left, returning: [id], keep: { _ in true })
        else { return false }
        Log.debug("put the tree of \(left.before.key) back as it was before window \(id) left it")
        return true
    }

    /// Detaches a window without moving it back to its pre-tiling frame.
    ///
    /// The window may return, as from full screen or another Space, so its tree is kept as it is now.
    func detachQuietly(_ id: WindowID) {
        let saved = prevRect[id]
        let before = windows[id] != nil ? autoTiler?.forest.snapshot().trees.first { $0.windows.contains(id) } : nil
        autoTiler?.detachWindow(id)
        if let autoTiler, let before {
            leftTrees[id] = LeftTree(before: before, after: autoTiler.snapshot(of: before.key))
        }
        pendingRestore.removeValue(forKey: id)
        if let saved { prevRect[id] = saved }
    }

    // MARK: - Saved layout

    /// Rebuilds the saved trees of the visible Spaces, from before Pop Mac started.
    ///
    /// A tree whose Space is visible is used once. If its Space has a tree already, it is dropped.
    private func restoreSavedTrees() {
        guard let autoTiler, !savedTrees.isEmpty else { return }
        let visible = Set(displays.map { currentKey(of: $0) })
        guard savedTrees.contains(where: { visible.contains($0.key) }) else { return }

        // The windows of a Space are not known before the first visit.
        registerAllWindows()
        savedTrees.removeAll { tree in
            guard visible.contains(tree.key) else { return false }
            let restored = autoTiler.restore(tree) { [self] id in
                windows[id] != nil && !floating.contains(id) && isTilable(id) && actualKey(of: id) == tree.key
            }
            if restored { Log.debug("restored the saved layout of \(tree.key)") }
            return true
        }
    }

    private func scheduleLayoutSave() {
        guard !layoutSaveScheduled else { return }
        layoutSaveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated {
                self?.layoutSaveScheduled = false
                self?.saveLayout()
            }
        }
    }

    /// Saves the trees, so the next start of Pop Mac can rebuild them.
    func saveLayout() {
        guard let autoTiler else { return }
        var layout = autoTiler.forest.snapshot()
        // Saved trees of Spaces not visited since the start stay saved.
        let current = Set(layout.trees.map(\.key))
        layout.trees += savedTrees.filter { !current.contains($0.key) }
        // Labels of windows that closed drop out. Windows on other Spaces still exist.
        // A failed scan keeps every label, instead of dropping them all.
        if let alive = Displays.allWindowIDs() {
            tabLabels = tabLabels.filter { alive.contains($0.key) }
        }
        layout.tabs = tabLabels.values.sorted { $0.window < $1.window }
        layout.tabbedApps = tabbedApps.sorted()
        // Only the minimums that held when the window was asked again: a busy app can fake one.
        // Those of windows that were not seen since the start stay saved while the windows exist.
        if let alive = Displays.allWindowIDs() {
            savedMinimums = savedMinimums.filter { alive.contains($0.key) }
        }
        var minimums = savedMinimums
        for (id, size) in confirmedMinimums where minimumSizes[id] == size {
            guard let window = windows[id], !window.appKey.isEmpty else { continue }
            minimums[id] = SavedMinimum(window: id, size: size, app: window.appKey)
        }
        layout.minimums = minimums.values.sorted { $0.window < $1.window }
        do {
            try layout.save()
        } catch {
            Log.warn("could not save the layout: \(error)")
        }
    }

    // MARK: - Focus

    /// The frames come from the window server, so a focus move never waits for an app.
    /// While a Space switch slides, those frames slide with it, and the apps are asked.
    func selectWindow(_ direction: Direction, from id: WindowID) -> WindowID? {
        let onScreen = Displays.onScreenWindows()
        let sliding = isSwitchingSpaces
        guard let rect = currentFrame(of: id) else { return nil }
        let candidates = onScreen.compactMap { window -> WindowCandidate? in
            guard window.id != id, let known = windows[window.id] else { return nil }
            // Only the selected tab of a stack can take focus this way.
            if let stack = autoTiler?.findStack(window.id)?.stack, stack.active != window.id { return nil }
            guard let frame = sliding ? known.frame : window.frame else { return nil }
            return WindowCandidate(id: window.id, rect: frame)
        }
        return FocusSelector.select(direction, from: rect, among: candidates)
    }

    /// True if the window server shows a tiled window in its tile. Such a frame is the window's
    /// real one, and no thumbnail of Mission Control, so its app need not be asked.
    func isInItsTile(_ id: WindowID, frame: Rect) -> Bool {
        autoTiler?.isAttached(id) == true && lastApplied[id]?.approximatelyEquals(frame, tolerance: 2) == true
    }

    /// A window's frame, from the window server while the window is on screen.
    ///
    /// The window server answers at once. The window's app is asked only for a window that is
    /// not on screen, and may take a while to answer.
    ///
    /// While a Space switch slides, the window server's frames slide with it, so the app is asked then.
    func currentFrame(of id: WindowID) -> Rect? {
        if isSwitchingSpaces, let frame = windows[id]?.frame { return frame }
        return Displays.onScreenFrame(of: id) ?? windows[id]?.frame
    }

    /// Focuses a window, and moves the cursor onto it if enabled.
    func activate(_ id: WindowID, moveCursor: Bool = true) {
        guard let window = windows[id] else { return }
        if let stack = autoTiler?.findStack(id)?.stack, stack.active != id {
            stack.active = id
            scheduleStacksRefresh()
        }
        window.focus()
        if moveCursor, settings.mouseCursorFollowsActiveWindow, let frame = currentFrame(of: id) {
            let point = settings.mouseCursorFocusLocation.point(in: frame)
            CGWarpMouseCursorPosition(CGPoint(x: point.x, y: point.y))
            CGAssociateMouseAndMouseCursorPosition(1)
        }
    }

    // MARK: - Active hint

    /// Updates the outline and the wallpaper dims soon, once for many calls.
    func scheduleHint() {
        guard !hintScheduled else { return }
        hintScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.hintScheduled = false
                self?.updateHint()
                self?.updateWallpaperDims()
            }
        }
    }

    private func updateHint() {
        guard settings.activeHint else {
            hint.hideAll()
            return
        }
        guard tileMode == nil else {
            hint.hide()
            return
        }
        if showHint() { return }
        if isSwitchingSpaces {
            // While a Space switch settles, the frontmost app and the frames can still be the
            // old Space's. Hiding the outline then would make it flash. Look again a moment later.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                MainActor.assumeIsolated { self?.scheduleHint() }
            }
        } else {
            hint.hide()
        }
    }

    /// Shows the outline around the focused window. Returns false if there is none to show now.
    private func showHint() -> Bool {
        guard let id = prevFocused[1], let window = windows[id],
              NSWorkspace.shared.frontmostApplication.flatMap(Processes.pid(of:)) == window.pid,
              // The window server knows the frame without asking the app, which may be busy.
              // A window that glides to a new frame has its outline glide there too.
              var frame = Displays.onScreenFrame(of: id).map({ animator.landing(of: id) ?? $0 }), !window.isFullscreen
        else { return false }
        // A hidden outline waits for its window to arrive, instead of appearing around an empty tile.
        if animator.target(of: id) != nil, !hint.surrounds(id) { return false }
        // In Mission Control and App Exposé, and while they close, the window server
        // reports the frame of the window's thumbnail. Wait for the real frame.
        // A window that the window server shows in its tile is not a thumbnail, and its app need not be asked.
        let inTile = isInItsTile(id, frame: frame)
        if !inTile, animator.target(of: id) == nil, let real = window.frame, !real.approximatelyEquals(frame, tolerance: 2) {
            retryHint()
            return false
        }
        hintWaitStart = nil
        if let autoTiler, autoTiler.findStack(id) != nil {
            // The outline holds the stack's tab bar too.
            frame.y -= autoTiler.forest.tabHeight
            frame.height += autoTiler.forest.tabHeight
        }
        // Checked against the window's display: after a window crosses displays, macOS
        // can still report the old display's Space.
        let space = actualKey(of: id, frame: frame)?.space ?? Spaces.space(of: id) ?? Spaces.activeSpace
        hint.show(around: frame, of: id, on: space)
        tabs.reorder(above: id)
        return true
    }

    /// Darkens the wallpaper of each display that shows exactly one window.
    ///
    /// The tabs of a stack count as one window, because only the selected tab is in view.
    private func updateWallpaperDims() {
        var counts: [MonitorID: Int] = [:]
        if settings.wallpaperDim > 0 {
            for window in Displays.onScreenWindows() where windows[window.id] != nil {
                if let stack = autoTiler?.findStack(window.id)?.stack, stack.active != window.id { continue }
                // Hidden stack tabs and windows off screen do not count.
                guard let display = displays.first(where: { $0.frame.contains(window.frame.center) }) else { continue }
                counts[display.id, default: 0] += 1
            }
        }
        for display in displays where counts[display.id] == 1 {
            let dim = wallpaperDims[display.id] ?? WallpaperDimWindow()
            wallpaperDims[display.id] = dim
            dim.show(on: display, darkness: settings.wallpaperDim / 100)
        }
        for (id, dim) in wallpaperDims where counts[id] != 1 {
            dim.hide()
        }
    }

    /// Updates the outline again soon, for up to 3 seconds after it started to wait.
    private func retryHint() {
        let start = hintWaitStart ?? Date()
        hintWaitStart = start
        guard Date().timeIntervalSince(start) < 3 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            MainActor.assumeIsolated { self?.scheduleHint() }
        }
    }

    // MARK: - Stacks

    func scheduleStacksRefresh() {
        guard !stacksScheduled else { return }
        stacksScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.stacksScheduled = false
                self?.refreshStacks()
            }
        }
    }

    /// Draws a tab bar above each stack on the visible Spaces.
    private func refreshStacks() {
        guard let autoTiler else {
            tabs.removeAll()
            return
        }

        let visible = Set(displays.map { currentKey(of: $0) })
        let height = autoTiler.forest.tabHeight
        // Stacks on Spaces out of view keep their bars. macOS shows a bar again with its
        // Space, so the tabs slide in with the windows instead of fading in after them.
        var hidden = Set<Int>()
        let entries = autoTiler.forest.allStacks().compactMap { stack -> StackTabsController.Entry? in
            guard let rect = stack.rect, let fork = autoTiler.findStack(stack.active)?.fork else { return nil }
            guard visible.contains(autoTiler.forest.toplevel(of: fork).workspace) else {
                hidden.insert(stack.id)
                return nil
            }
            let tabs = stack.entities.compactMap { id -> StackTabBar.Tab? in
                guard let window = windows[id] else { return nil }
                let label = tabLabels[id]
                return StackTabBar.Tab(
                    id: id, title: label?.name ?? window.title, icon: window.app.icon,
                    color: label?.color, isRenamed: label?.name != nil
                )
            }
            return StackTabsController.Entry(stack: stack, frame: Rect(rect.x, rect.y - height, rect.width, height - 2), tabs: tabs)
        }

        let actions = StackTabsController.Actions { [weak self] id in
            MainActor.assumeIsolated { self?.activate(id, moveCursor: false) }
        } reorder: { [weak self] id, index in
            MainActor.assumeIsolated {
                self?.autoTiler?.moveInStack(id, to: index)
                self?.activate(id, moveCursor: false)
            }
        } drag: { [weak self] stack, phase in
            MainActor.assumeIsolated {
                switch phase {
                case let .moved(offset): self?.stackDragMoved(stack, offset: offset)
                case let .ended(flags): self?.stackDragEnded(stack, flags: flags)
                }
            }
        } rename: { [weak self] id, name in
            MainActor.assumeIsolated { self?.renameTab(id, to: name) }
        } color: { [weak self] id, color in
            MainActor.assumeIsolated { self?.changeLabel(of: id) { $0.color = color } }
        }
        tabs.sync(entries, keeping: hidden, actions: actions)
        scheduleHint()
    }

    /// Shows `name` on the window's tab. An empty name, or the window's own title,
    /// shows the title again, and follows it when it changes.
    private func renameTab(_ id: WindowID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let keep = !name.isEmpty && name != windows[id]?.title
        changeLabel(of: id) { $0.name = keep ? name : nil }
    }

    private func changeLabel(of id: WindowID, _ change: (inout TabLabel) -> Void) {
        var label = tabLabels[id] ?? TabLabel(window: id)
        change(&label)
        tabLabels[id] = label.isEmpty ? nil : label
        scheduleStacksRefresh()
        scheduleLayoutSave()
    }

    /// Moves a stack's selected window with the mouse that drags the stack's tab bar,
    /// and shows where the stack would land.
    ///
    /// The other windows of the stack wait out of sight, so the old tile looks empty.
    /// They come back with the selected window after the drop.
    private func stackDragMoved(_ stack: StackNode, offset: CGVector) {
        if stackDrag?.stack !== stack {
            // A drag of another stack is over, even if its mouse-up never came.
            cancelStackDrag(buttonDown: false)
            beginStackDrag(stack)
        }
        if var drag = stackDrag, let window = windows[stack.active] {
            let move = drag.session.move(dx: offset.dx, dy: offset.dy)
            stackDrag = drag
            lastSet[stack.active] = Date()
            animator.animate(window, from: move.from, to: move.to, duration: 0) {}
        }

        // Finding the windows under the cursor asks every app for its frames. Keep it rare.
        guard let autoTiler, Date().timeIntervalSince(stackPreviewTime) > 0.05 else { return }
        stackPreviewTime = Date()
        let cursor = Displays.cursor
        guard let display = Displays.display(at: cursor, in: displays),
              let preview = autoTiler.dropPreview(
                  of: stack, cursor: cursor, key: currentKey(of: display),
                  merge: holdsSuper(CGEventSource.flagsState(.combinedSessionState))
              )
        else {
            overlay.hide()
            return
        }
        overlay.show(preview.area, like: stack.active, label: label(for: preview.action, windows: "windows"))
    }

    /// Hides the windows behind a stack's selected tab, which then follows the mouse.
    private func beginStackDrag(_ stack: StackNode) {
        guard let autoTiler, let fork = autoTiler.findStack(stack.active)?.fork, let window = windows[stack.active],
              let frame = Displays.onScreenFrame(of: stack.active) ?? window.frame
        else { return }
        let session = StackDragSession(workspace: autoTiler.forest.toplevel(of: fork).workspace, frame: frame)
        stackDrag = (stack, session)
        for id in stack.entities where id != stack.active {
            guard let other = windows[id], let hidden = hidingPlace(for: id) else { continue }
            lastSet[id] = Date()
            animator.animate(other, from: hidden, to: hidden, duration: 0) {}
        }
        stackDragWatch?.invalidate()
        stackDragWatch = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, var drag = self.stackDrag else { return }
                let lost = drag.session.mouseUpWasLost(buttonDown: self.isMouseDown)
                self.stackDrag = drag
                if lost {
                    Log.debug("the drop of stack \(drag.stack.id) never came; putting it back")
                    self.cancelStackDrag(buttonDown: false)
                }
            }
        }
    }

    /// Ends a stack drag without a drop. The stack's windows go back to their tiles.
    private func cancelStackDrag(buttonDown: Bool) {
        stackDragWatch?.invalidate()
        stackDragWatch = nil
        guard let drag = stackDrag else { return }
        stackDrag = nil
        overlay.hide()
        stackPreviewTime = .distantPast
        tabs.cancelDrag(of: drag.stack.id, buttonDown: buttonDown)
        autoTiler?.reflow(drag.stack.active)
        scheduleStacksRefresh()
    }

    /// Moves a stack that was dropped after a drag by its tab bar.
    private func stackDragEnded(_ stack: StackNode, flags: CGEventFlags) {
        overlay.hide()
        stackPreviewTime = .distantPast
        stackDragWatch?.invalidate()
        stackDragWatch = nil
        let drag = stackDrag
        stackDrag = nil
        // The bar glides back from the mouse, even when the stack keeps its tile.
        defer { scheduleStacksRefresh() }
        guard let autoTiler else { return }
        if let drag, drag.stack !== stack {
            // A drag of another stack whose mouse-up never came.
            autoTiler.reflow(drag.stack.active)
        }

        let cursor = Displays.cursor
        let key = displays.first(where: { $0.frame.contains(cursor) }).map { currentKey(of: $0) }
        let intact = drag?.stack === stack && autoTiler.findStack(stack.active)?.stack === stack
        let outcome = drag?.session.outcome(at: key, visible: Set(displays.map { currentKey(of: $0) }), stackIntact: intact) ?? .restore
        switch outcome {
        case let .drop(key):
            autoTiler.onDrop(stack, cursor: cursor, key: key, merge: holdsSuper(flags))
            activate(stack.active, moveCursor: false)
        case .restore:
            // The windows moved with the mouse, so they go back to their tiles.
            autoTiler.reflow(stack.active)
        }
    }

    /// True if exactly the Super modifiers are held in `flags`.
    func holdsSuper(_ flags: CGEventFlags) -> Bool {
        let wanted = CGEventFlags(modifiers: settings.superModifiers)
        return !wanted.isEmpty && flags.intersection(.modifiers) == wanted
    }

    // MARK: - Mouse

    /// Shows where a dragged window would land.
    func dragPreview(_ id: WindowID) {
        guard let autoTiler, autoTiler.isAttached(id) else {
            overlay.hide()
            return
        }
        let cursor = Displays.cursor
        // Holding the Super modifiers stacks instead of swaps.
        let stack = holdsSuper(CGEventSource.flagsState(.combinedSessionState))
        guard let display = Displays.display(at: cursor, in: displays),
              let preview = autoTiler.dropPreview(id, cursor: cursor, key: currentKey(of: display), stack: stack)
        else {
            overlay.hide()
            return
        }
        overlay.show(preview.area, like: id, label: label(for: preview.action, windows: "window"))
    }

    /// The label in the middle of a drop preview. Only a swap or a stack has one.
    private func label(for action: AutoTiler.DropPreview.Action, windows: String) -> OverlayWindow.Label? {
        switch action {
        case .move: nil
        case .swap: OverlayWindow.Label(symbol: "rectangle.2.swap", text: "Switch windows")
        case .stack: OverlayWindow.Label(symbol: "square.stack", text: "Stack \(windows)")
        }
    }

    /// True if Pop Mac set the window's frame after `date`.
    func wasMovedByPopMac(_ id: WindowID, since date: Date) -> Bool {
        (lastSet[id] ?? .distantPast) > date
    }

    /// Records that the mouse went down on the windows.
    func noteMouseDown(on ids: some Sequence<WindowID>) {
        let now = Date()
        for id in ids {
            lastClicked[id] = now
        }
    }

    /// True if the mouse went down on the window since Pop Mac last moved it.
    private func wasClickedSinceSet(_ id: WindowID) -> Bool {
        (lastClicked[id] ?? .distantPast) > (lastSet[id] ?? .distantPast)
    }

    /// Handles the end of a mouse drag or resize of a window.
    ///
    /// - Parameters:
    ///   - cursor: The cursor at the mouse-up, which places a moved window.
    ///   - stack: True if the Super modifiers were held at the drop, so a drop on a window's center stacks.
    func onGrabEnd(_ id: WindowID, original: Rect, cursor: Point, stack: Bool = false) {
        overlay.hide()
        defer { scheduleHint() }
        guard let window = windows[id], let current = window.frame else { return }
        if current.approximatelyEquals(original, tolerance: 1) { return }
        Log.debug("grab end \(id): \(original) -> \(current)")
        maximized.removeValue(forKey: id)
        // The window took this size, so it is not too small or too large for it.
        forgetMinimum(id, accepted: current)
        let staysOnDisplay = Displays.display(for: current, in: displays)?.id == Displays.display(for: original, in: displays)?.id
        let resized = Geom.isMouseResize(from: original, to: current, staysOnDisplay: staysOnDisplay)
        if resized {
            let chosen = Geom.sidesChosenByTheWindow(from: original, to: current, cursor: cursor)
            maximumSizes.resized(id, frame: current, tile: lastApplied[id] ?? original, chosen: chosen)
        } else {
            maximumSizes.observe(id, frame: current, tile: lastApplied[id] ?? original)
        }

        guard let autoTiler else {
            if settings.snapToGrid { snap(window) }
            return
        }
        guard autoTiler.isAttached(id) else { return }

        if resized {
            autoTiler.resizeByMouse(id, from: original, to: current)
        } else {
            guard let display = Displays.display(at: cursor, in: displays) else { return }
            let key = currentKey(of: display)
            let previous = autoTiler.attached[id].map { autoTiler.forest.toplevel(of: $0).workspace }
            autoTiler.onDrop(id, cursor: cursor, key: key, viaOverview: previous?.monitor != key.monitor, stack: stack)
        }
    }

    /// Snaps a floating window to the display grid.
    func snap(_ window: ManagedWindow) {
        guard let frame = currentFrame(of: window.id), let display = Displays.display(for: frame, in: displays) else { return }
        let cell = Grid.cell(monitor: display.workArea, columnSize: settings.columnSize, rowSize: settings.rowSize)
        let snapped = Grid.change(frame, cell: cell, dx: 0, dy: 0, dw: 0, dh: 0, monitors: displays.map(\.workArea))
        move(window, to: snapped)
    }

    // MARK: - Debugging

    func dumpTree() -> String {
        guard let autoTiler else { return "Auto-tiling is off" }
        return autoTiler.forest.debugDescription { [weak self] id in self?.windows[id]?.frame }
    }
}

// MARK: - TilingEnvironment

extension WindowManager: @preconcurrency TilingEnvironment {
    var gapOuter: Double { settings.gapOuter }
    var smartGaps: Bool { settings.smartGaps }

    func minimumSize(_ window: WindowID) -> Size? {
        minimumSizes[window]
    }

    func maximumLength(_ window: WindowID, horizontal: Bool, depth: Double) -> Double? {
        maximumSizes.maximumLength(window, horizontal: horizontal, depth: depth)
    }

    func workArea(_ monitor: MonitorID) -> Rect? {
        display(monitor)?.workArea
    }

    /// The window server's frame of a window on screen, which needs no call to the app.
    func windowRect(_ window: WindowID) -> Rect? {
        guard let managed = windows[window] else { return nil }
        return Displays.onScreenFrame(of: window) ?? managed.frame
    }

    func workspaceKey(of window: WindowID) -> WorkspaceKey? {
        if let fork = autoTiler?.attached[window] {
            return autoTiler?.forest.toplevel(of: fork).workspace
        }
        return actualKey(of: window)
    }

    func previouslyFocused(excluding window: WindowID) -> WindowID? {
        for index in [1, 0] {
            if let prev = prevFocused[index], prev != window, windows[prev] != nil {
                return prev
            }
        }
        return nil
    }

    func isMinimized(_ window: WindowID) -> Bool {
        windows[window]?.isMinimized ?? true
    }

    /// The managed windows under a point, from front to back.
    ///
    /// The frames come from the window server, so a drag preview never waits for an app.
    func windows(at point: Point, key: WorkspaceKey) -> [WindowID] {
        Displays.onScreenWindows().compactMap { window in
            guard windows[window.id] != nil, window.frame.contains(point), workspaceKey(of: window.id) == key else { return nil }
            return window.id
        }
    }

    func applyLayout(_ moves: [(WindowID, Rect)]) {
        // Only the selected tab of a moving stack glides. The windows behind it would trail
        // out of step and show at its edges, so they wait out of sight and arrive with it.
        var selectedTab: [WindowID: WindowID] = [:]
        if Motion.isOn, let autoTiler {
            let moving = Set(moves.map(\.0))
            for stack in autoTiler.forest.allStacks() where moving.contains(stack.active) {
                for id in stack.entities where id != stack.active {
                    selectedTab[id] = stack.active
                }
            }
        }
        var followers: [WindowID: [(id: WindowID, target: Rect)]] = [:]

        for (id, rect) in moves {
            guard let window = windows[id], maximized[id] == nil, !window.isFullscreen else { continue }
            var target = rect.rounded()
            let maxWidth = settings.maxWindowWidth
            if maxWidth > 0, target.width > maxWidth {
                target.x += ((target.width - maxWidth) / 2).rounded()
                target.width = maxWidth
            }
            // A window gets no more of its tile than it takes, so it does not fight its frame on the way there.
            target = maximumSizes.fit(id, in: target)
            if lastApplied[id] != target {
                beforeTile[id] = Displays.onScreenFrame(of: id).map { frame in
                    let kept = lastApplied[id].map { keeper.keepsOwnSize(id, frame: frame, tile: $0) } ?? false
                    return (target, frame, kept)
                }
            }
            lastApplied[id] = target
            keeper.assigned(id, tile: target)
            if animator.target(of: id) == target { continue }
            if animator.target(of: id) == nil, let frame = Displays.onScreenFrame(of: id) ?? window.frame,
               frame.approximatelyEquals(target, tolerance: 1) || keeper.isInPlace(id, frame: frame, tile: target) { continue }
            lastSet[id] = Date()
            if let active = selectedTab[id], let hidden = hidingPlace(for: id) {
                animator.animate(window, from: hidden, to: hidden, duration: 0) {}
                followers[active, default: []].append((id, target))
                continue
            }
            place(window, in: target)
        }
        for (active, list) in followers {
            stackFollowers[active] = list
            // A selected tab that is in place already does not glide, so its followers come at once.
            if animator.target(of: active) == nil { placeFollowers(of: active) }
        }
        if tileMode != nil { refreshTileOverlay() }
        scheduleHint()
    }

    /// Records that Pop Mac moved a window to its tile, and checks the frame soon.
    private func arrived(_ id: WindowID, at target: Rect) {
        // The window's own move events trail the move.
        lastSet[id] = Date()
        scheduleCheck(id, after: keeper.settleTime(id, tile: target))
        scheduleHint()
    }

    /// Stops a gliding window where it is. Windows that wait for it go to their tiles at once.
    private func stopAnimation(_ id: WindowID) {
        animator.cancel(id)
        placeFollowers(of: id)
    }

    /// Moves the windows behind a stack's selected tab to their tile, now that the selected window is there.
    private func placeFollowers(of active: WindowID) {
        for follower in stackFollowers.removeValue(forKey: active) ?? [] {
            guard let window = windows[follower.id] else { continue }
            animator.animate(window, from: follower.target, to: follower.target, duration: 0) { [weak self] in
                self?.arrived(follower.id, at: follower.target)
            }
        }
    }

    /// A place just off the bottom-right corner of a window's display, where the window is out of sight.
    ///
    /// macOS keeps a sliver of the window on screen there. Nil if the window is not on screen.
    private func hidingPlace(for id: WindowID) -> Rect? {
        guard let frame = Displays.onScreenFrame(of: id), let display = Displays.display(for: frame, in: displays) else { return nil }
        return Rect(display.frame.maxX - 1, display.frame.maxY - 1, frame.width, frame.height)
    }

    /// Moves a window to `rect`. A window on screen glides there while animations are on.
    ///
    /// `done` runs when the window arrives, but not if another move replaces this one.
    func move(_ window: ManagedWindow, to rect: Rect, done: @escaping @MainActor () -> Void = {}) {
        if Motion.isOn, let from = Displays.onScreenFrame(of: window.id) {
            animator.animate(window, from: from, to: rect, done: done)
        } else {
            animator.cancel(window.id)
            window.setFrame(rect)
            done()
        }
    }

    /// Gives a window the minimum size that was saved for it before a restart of Pop Mac.
    private func restoreMinimum(of window: ManagedWindow) {
        guard let saved = savedMinimums.removeValue(forKey: window.id), saved.app == window.appKey, minimumSizes[window.id] == nil else { return }
        minimumSizes[window.id] = saved.size
        probedMinimums[window.id] = saved.size
        confirmedMinimums[window.id] = saved.size
    }

    /// Records the size a window kept instead of a smaller target. Returns true if it is new.
    ///
    /// A target that fills the display along a side says nothing about a minimum
    /// on that side: some apps grow a window to the full display height.
    ///
    /// Neither does a window that fills the display along a side. No window needs all of it, and
    /// a window of a busy app is still as long as its tile before, which often was. Such a
    /// minimum would leave its neighbor no room at all.
    private func learnMinimum(_ id: WindowID, target: Rect, frame: Rect) -> Bool {
        let old = minimumSizes[id] ?? Size(width: 0, height: 0)
        var size = old
        let work = Displays.display(for: target, in: displays)?.workArea
        let full = 2 * settings.gapOuter + 2
        let fullWidth = (work?.width ?? .infinity) - full
        let fullHeight = (work?.height ?? .infinity) - full
        if frame.width > target.width + 2, target.width < fullWidth, frame.width < fullWidth {
            size.width = max(size.width, frame.width)
        }
        if frame.height > target.height + 2, target.height < fullHeight, frame.height < fullHeight {
            size.height = max(size.height, frame.height)
        }
        guard size != old else { return false }
        Log.debug("window \(id) needs at least \(size.width) x \(size.height)")
        minimumSizes[id] = size
        return true
    }

    /// Records the size that a window kept inside a larger tile. Returns true if it is new.
    private func learnMaximum(_ id: WindowID, tile: Rect, frame: Rect) -> Bool {
        guard maximumSizes.learn(id, frame: frame, tile: tile) else { return false }
        Log.debug("window \(id) takes at most \(frame.width) x \(frame.height) of its tile \(tile)")
        return true
    }

    /// Lowers a learned minimum when the window accepted a smaller size after all.
    private func forgetMinimum(_ id: WindowID, accepted frame: Rect) {
        guard var size = minimumSizes[id] else { return }
        size.width = min(size.width, frame.width)
        size.height = min(size.height, frame.height)
        minimumSizes[id] = size
    }

    /// Called after every layout change.
    func updateStacks(_: [StackNode]) {
        scheduleStacksRefresh()
        scheduleLayoutSave()
    }
}
