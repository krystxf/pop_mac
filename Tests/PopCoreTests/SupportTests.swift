import Foundation
@testable import PopCore
import Testing

struct SupportTests {
    @Test func focusPicksNearestWindowInDirection() {
        let focused = Rect(0, 0, 800, 1000)
        let windows = [
            WindowCandidate(id: 2, rect: Rect(800, 0, 800, 500)),
            WindowCandidate(id: 3, rect: Rect(800, 500, 800, 500)),
        ]
        #expect(FocusSelector.select(.right, from: focused, among: windows) == 2)
        #expect(FocusSelector.select(.left, from: focused, among: windows) == nil)
        #expect(FocusSelector.select(.down, from: windows[0].rect, among: windows) == 3)
    }

    @Test func monitorLocatorFindsNeighbor() {
        let a = MonitorCandidate(id: 1, workArea: Rect(0, 0, 1600, 1000))
        let b = MonitorCandidate(id: 2, workArea: Rect(1600, 0, 1000, 800))
        #expect(MonitorLocator.locate(.right, from: a, among: [a, b])?.id == 2)
        #expect(MonitorLocator.locate(.left, from: a, among: [a, b]) == nil)
    }

    @Test func parsesKeyCombos() {
        let combo = KeyCombo.parse("<Super><Shift>Left", superModifiers: [.control, .option], primaryModifiers: [.command])
        #expect(combo == KeyCombo(key: "Left", modifiers: [.control, .option, .shift]))
        #expect(combo?.description == "⌃⌥⇧←")
        #expect(KeyCombo.parse("<Bogus>x", superModifiers: [], primaryModifiers: []) == nil)
        #expect(KeyCombo.parse("Escape", superModifiers: [], primaryModifiers: [])?.modifiers.isEmpty == true)
    }

    @Test func tabBindingsCycleStackTabs() {
        let settings = Settings()
        let sup: Set<MacModifier> = [.control, .option]
        #expect(settings.combos(for: .focusNextTab) == [KeyCombo(key: "Tab", modifiers: sup)])
        #expect(settings.combos(for: .focusPreviousTab) == [KeyCombo(key: "Tab", modifiers: sup.union([.shift]))])
    }

    @Test func floatRulesMatch() {
        #expect(!FloatRules.windowShallFloat(appName: "Calculator", bundleID: "com.apple.calculator", title: "Calculator", userRules: []))
        // The Google Meet web app floats. A browser window on a Meet call tiles.
        #expect(!FloatRules.windowShallFloat(
            appName: "Brave Browser",
            bundleID: "com.brave.Browser",
            title: "Meet - Ambient Intelligence stand-up",
            userRules: []
        ))
        #expect(FloatRules.windowShallFloat(
            appName: "Google Meet",
            bundleID: "com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan",
            title: "Google Meet",
            userRules: []
        ))
        #expect(!FloatRules.windowShallFloat(appName: "Brave Browser", bundleID: "com.brave.Browser", title: "Google Meet", userRules: []))
        #expect(!FloatRules.windowShallFloat(appName: "Safari", bundleID: "com.apple.Safari", title: "Meeting notes - Google Docs", userRules: []))
        // Keka floats by default, and a disabled user rule makes it tile.
        #expect(FloatRules.windowShallFloat(appName: "Keka", bundleID: "com.aone.keka", title: "Keka", userRules: []))
        #expect(!FloatRules.windowShallFloat(appName: "Keka", bundleID: "com.aone.keka", title: "Keka", userRules: [FloatRule(app: "Keka", disabled: true)]))
        let byApp = [FloatRule(app: "Terminal")]
        #expect(FloatRules.windowShallFloat(appName: "Terminal", bundleID: "com.apple.Terminal", title: "zsh", userRules: byApp))
        let byBundle = [FloatRule(app: "^com\\.apple\\.calculator$")]
        #expect(FloatRules.windowShallFloat(appName: "Calculator", bundleID: "com.apple.calculator", title: "", userRules: byBundle))
        let byTitle = [FloatRule(app: "Slack", title: "huddle")]
        #expect(FloatRules.windowShallFloat(appName: "Slack", bundleID: "com.tinyspeck.slackmacgap", title: "Huddle with Ana", userRules: byTitle))
        #expect(!FloatRules.windowShallFloat(appName: "Slack", bundleID: "com.tinyspeck.slackmacgap", title: "general", userRules: byTitle))
        // An earlier disabled rule wins over a later matching rule.
        let override = [FloatRule(app: "Finder", title: "Applications", disabled: true), FloatRule(app: "Finder")]
        #expect(!FloatRules.windowShallFloat(appName: "Finder", bundleID: "com.apple.finder", title: "Applications", userRules: override))
        #expect(FloatRules.windowShallFloat(appName: "Finder", bundleID: "com.apple.finder", title: "Downloads", userRules: override))
    }

    /// Reading a title can mean a slow call to the window's app.
    @Test func floatRulesReadTheTitleOnlyWhenARuleNeedsIt() {
        var reads = 0
        // Called outside `#expect`, which would read the title to show it in a failure.
        func title() -> String {
            reads += 1
            return "Huddle with Ana"
        }
        func floats(_ appName: String, _ rules: [FloatRule]) -> Bool {
            FloatRules.windowShallFloat(appName: appName, bundleID: "", title: title(), userRules: rules)
        }
        // No rule has a title pattern.
        let terminal = floats("Terminal", [FloatRule(app: "Terminal")])
        let safari = floats("Safari", [FloatRule(app: "Terminal")])
        #expect(terminal && !safari)
        #expect(reads == 0)
        // The title rules are of another app.
        let slackRules = [FloatRule(app: "Slack", title: "call"), FloatRule(app: "Slack", title: "huddle")]
        let other = floats("Safari", slackRules)
        #expect(!other)
        #expect(reads == 0)
        // Two rules need the title. It is read once.
        let slack = floats("Slack", slackRules)
        #expect(slack)
        #expect(reads == 1)
    }

    @Test func settingsDecodeFloatRules() throws {
        let json = #"{"floatRules": [{"app": "Calculator"}, {"title": "Picture in Picture", "disabled": false}]}"#
        let settings = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
        #expect(settings.floatRules == [FloatRule(app: "Calculator"), FloatRule(title: "Picture in Picture", disabled: false)])
    }

    @Test func settingsDecodeWithDefaults() throws {
        let json = #"{"gapInner": 4, "keybindings": {"focus-left": ["<Super>a"]}}"#
        let settings = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
        #expect(settings.gapInner == 4)
        #expect(settings.gapOuter == 8)
        #expect(settings.bindings(for: .focusLeft) == ["<Super>a"])
        #expect(settings.bindings(for: .focusRight) == ["<Super>Right", "<Super>l"])
        #expect(settings.activeHint)
        #expect(settings.activeHintWidth == 3)
    }

    @Test func settingsDecodeActiveHint() throws {
        let json = #"{"activeHint": false, "activeHintWidth": 5}"#
        let settings = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
        #expect(!settings.activeHint)
        #expect(settings.activeHintWidth == 5)
    }

    @Test func settingsDecodeWallpaperDim() throws {
        #expect(Settings().wallpaperDim == 45)
        let settings = try JSONDecoder().decode(Settings.self, from: Data(#"{"wallpaperDim": 70}"#.utf8))
        #expect(settings.wallpaperDim == 70)
    }

    @Test func gridChangeSnapsToCells() {
        let monitor = Rect(0, 0, 1280, 768)
        let cell = Grid.cell(monitor: monitor, columnSize: 64, rowSize: 64)
        #expect(cell.width == 64)
        let moved = Grid.change(Rect(0, 0, 640, 384), cell: cell, dx: 1, dy: 0, dw: 0, dh: 0, monitors: [monitor])
        #expect(moved == Rect(64, 0, 640, 384))
        let blocked = Grid.change(Rect(0, 0, 640, 384), cell: cell, dx: -1, dy: 0, dw: 0, dh: 0, monitors: [monitor])
        #expect(blocked == Rect(0, 0, 640, 384))
    }

    @Test func aMouseResizeKeepsTheOppositeCorner() {
        let original = Rect(100, 100, 600, 800)
        #expect(Geom.isMouseResize(from: original, to: Rect(100, 100, 700, 900)))
        #expect(Geom.isMouseResize(from: original, to: Rect(50, 100, 650, 800)))
        #expect(Geom.isMouseResize(from: original, to: Rect(50, 50, 650, 850)))
    }

    @Test func aMouseResizeOfAWindowThatKeepsItsAspectRatioKeepsOneEdge() {
        // The iOS Simulator keeps its left edge and its vertical center.
        #expect(Geom.isMouseResize(from: Rect(-255, -1347, 611, 1285), to: Rect(-255, -1401, 665, 1392)))
        #expect(Geom.isMouseResize(from: Rect(-251, -1409, 665, 1392), to: Rect(-251, -1234, 488, 1042)))
    }

    @Test func aMoveIsNoResize() {
        let original = Rect(100, 100, 600, 800)
        #expect(!Geom.isMouseResize(from: original, to: Rect(400, 300, 600, 800)))
        // Straight down: the window keeps its left and right edges, and its size.
        #expect(!Geom.isMouseResize(from: original, to: Rect(100, 400, 600, 800)))
        // macOS changed the size during the drag.
        #expect(!Geom.isMouseResize(from: original, to: Rect(400, 300, 500, 700)))
        // Straight down to a smaller display, which made the window shorter.
        #expect(!Geom.isMouseResize(from: original, to: Rect(100, 1200, 600, 600), staysOnDisplay: false))
    }

    @Test func theSimulatorChoosesItsHeightWhenTheMouseDragsItsRightEdge() {
        // Smaller: it keeps its vertical center, far from the cursor.
        let smaller = Geom.sidesChosenByTheWindow(from: Rect(4, 44, 611, 1285), to: Rect(4, 199, 455, 975), cursor: Point(455, 686))
        #expect(!smaller.width && smaller.height)
        // Larger: the menu bar stops its top edge after a few points.
        let larger = Geom.sidesChosenByTheWindow(from: Rect(4, 48, 455, 977), to: Rect(4, 45, 611, 1285), cursor: Point(857, 536))
        #expect(!larger.width && larger.height)
    }

    @Test func theMouseChoosesTheSizeOfANormalWindow() {
        // From the bottom-right corner.
        let corner = Geom.sidesChosenByTheWindow(from: Rect(0, 0, 500, 400), to: Rect(0, 0, 600, 500), cursor: Point(600, 500))
        #expect(!corner.width && !corner.height)
        // With ⌥, both edges move, but the cursor holds one of them.
        let centered = Geom.sidesChosenByTheWindow(from: Rect(100, 0, 500, 400), to: Rect(50, 0, 600, 400), cursor: Point(650, 200))
        #expect(!centered.width && !centered.height)
    }
}
