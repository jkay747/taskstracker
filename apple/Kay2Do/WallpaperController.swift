#if os(macOS)
import AppKit
import ServiceManagement
import SwiftUI

/// "Show on Desktop": draws the list on the Mac desktop, above the desktop
/// picture and behind every app window, on every Space. It updates as tasks
/// change on the web or on other devices, and (when Clickable is on) you can
/// check tasks off right there.
@MainActor
final class WallpaperController: ObservableObject {
    static let shared = WallpaperController()

    enum Position: String, CaseIterable, Identifiable {
        case right, left, full
        var id: String { rawValue }
        var label: String {
            switch self {
            case .right: return "Right Side"
            case .left: return "Left Side"
            case .full: return "Full Screen"
            }
        }
    }

    /// All displays (including ones connected later), or only the ones picked.
    enum DisplayMode: String { case all, chosen }

    enum TextSize: String, CaseIterable, Identifiable {
        case small, medium, large
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
        var scale: CGFloat {
            switch self {
            case .small: return 0.88
            case .medium: return 1.0
            case .large: return 1.22
            }
        }
    }

    @Published var isOn: Bool { didSet { save(); rebuild() } }
    @Published var position: Position { didSet { save(); rebuild() } }
    @Published var textSize: TextSize { didSet { save(); rebuild() } }
    /// Clickable: sits above the desktop icons so its checkboxes work.
    /// Otherwise it sits below the icons and ignores the mouse entirely.
    @Published var clickable: Bool { didSet { save(); rebuild() } }
    @Published var displayMode: DisplayMode { didSet { save(); rebuild() } }
    /// The displays picked when `displayMode` is `.chosen`, by DisplayInfo.id. Ones that
    /// aren't connected now are kept, so the list comes back when they are.
    @Published var chosenDisplays: Set<String> { didSet { save(); rebuild() } }
    @Published var mineOnly: Bool { didSet { save() } }
    /// Fills the screen with the list's background picture, behind the desktop icons.
    @Published var usePhoto: Bool { didSet { save(); rebuild() } }
    /// Menu bar mode: closing the window takes Kay2-Do out of the Dock, and it keeps
    /// running from a menu bar icon, so the desktop list stays live.
    @Published var runsInMenuBar: Bool {
        didSet {
            guard runsInMenuBar != oldValue else { return }
            save()
            updateDockIcon()
        }
    }
    @Published private(set) var loginError: String?

    private var store: Store?
    private var panels: [DesktopPanel] = []
    private var screenObserver: NSObjectProtocol?
    /// Keeps macOS from napping the app (which slows its refresh timer to a crawl)
    /// while the list is on the desktop.
    private var keepAwake: NSObjectProtocol?
    private var refreshObservers: [NSObjectProtocol] = []
    private var lastRefresh = Date.distantPast
    /// Watches the pointer so the desktop list takes clicks only over its cards.
    private var pointerMonitor: Any?
    /// Runs while the pointer is over a card, to notice when it leaves (the list's own
    /// window gets those moves, so the monitor above doesn't see them).
    private var hoverTimer: Timer?

    private init() {
        let d = UserDefaults.standard
        isOn = d.bool(forKey: "wallpaper.on")
        position = Position(rawValue: d.string(forKey: "wallpaper.position") ?? "") ?? .right
        textSize = TextSize(rawValue: d.string(forKey: "wallpaper.textSize") ?? "") ?? .medium
        clickable = d.object(forKey: "wallpaper.clickable") as? Bool ?? true
        // Before displays could be picked one by one, there was just "all" or "main".
        displayMode = DisplayMode(rawValue: d.string(forKey: "wallpaper.displayMode") ?? "")
            ?? (d.bool(forKey: "wallpaper.allScreens") ? .all : .chosen)
        var chosen = Set(d.stringArray(forKey: "wallpaper.displays") ?? [])
        if chosen.isEmpty, let main = NSScreen.screens.first { chosen = [DisplayInfo.id(of: main)] }
        chosenDisplays = chosen
        mineOnly = d.bool(forKey: "wallpaper.mineOnly")
        usePhoto = d.bool(forKey: "wallpaper.usePhoto")
        runsInMenuBar = d.object(forKey: "wallpaper.menuBar") as? Bool ?? true
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.rebuild() }
        }
        // Catch up right away when the Mac wakes, the screen unlocks, you switch
        // Spaces, or you come back to Kay2-Do, instead of waiting for the next refresh.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            refreshObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let restart = note.name == NSWorkspace.didWakeNotification
                Task { @MainActor in self?.catchUp(restartPolling: restart) }
            })
        }
        refreshObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.catchUp(restartPolling: false) }
        })
        // Menu bar mode: the Dock icon comes back while a window is open and goes away
        // when the last one closes.
        refreshObservers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { note in
            guard let window = note.object as? NSWindow else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if Self.isAppWindow(window), NSApp.activationPolicy() != .regular {
                        NSApp.setActivationPolicy(.regular)
                    }
                }
            }
        })
        refreshObservers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { [weak self] note in
            let closing = note.object as? NSWindow
            Task { @MainActor in
                // Wait until the window is gone before counting what's left.
                try? await Task.sleep(nanoseconds: 100_000_000)
                self?.updateDockIcon(ignoring: closing)
            }
        })
    }

    // MARK: Menu bar mode

    /// The app's own windows: the list and Desktop Settings, not the desktop panels or menus.
    static func isAppWindow(_ window: NSWindow) -> Bool {
        !(window is NSPanel) && window.canBecomeMain
    }

    /// Set a few seconds after launch; until then the Dock icon is left alone, so
    /// windows SwiftUI opens and closes while starting up can't flip it back and forth.
    private var launchSettled = false

    private func updateDockIcon(ignoring closing: NSWindow? = nil) {
        guard launchSettled else { return }
        let windowOpen = NSApp.windows.contains { $0 !== closing && Self.isAppWindow($0) && $0.isVisible }
        let policy: NSApplication.ActivationPolicy = runsInMenuBar && !windowOpen ? .accessory : .regular
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }

    /// Opened at login in menu bar mode: start quietly, with just the desktop list
    /// and the menu bar icon.
    func startQuietlyIfLaunchedAtLogin() {
        let quiet = AppDelegate.launchedAtLogin && runsInMenuBar
        AppDelegate.launchedAtLogin = false
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: quiet ? 300_000_000 : 2_000_000_000)
            launchSettled = true
            if quiet { NSApp.windows.filter { Self.isAppWindow($0) }.forEach { $0.close() } }
            updateDockIcon()
        }
    }

    /// Brings the list window forward, opening one if none is open.
    func showMainWindow(_ open: () -> Void) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(Kay2DoApp.mainWindowID) == true || (Self.isAppWindow($0) && $0.title != "Desktop Settings" && $0.title != StuckGuide.windowTitle) }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            open()
        }
    }

    /// Fetches the list now (at most every few seconds) so the desktop and the
    /// app window show the latest tasks.
    private func catchUp(restartPolling: Bool) {
        guard let store, store.phase == .ready else { return }
        if restartPolling, isOn { store.startPolling() }
        guard Date().timeIntervalSince(lastRefresh) > 3 else { return }
        lastRefresh = Date()
        store.refreshNow()
    }

    /// Called once the app's data store exists; restores the desktop list if it was on.
    func attach(_ store: Store) {
        guard self.store !== store else { return }
        self.store = store
        rebuild()
    }

    private func save() {
        let d = UserDefaults.standard
        d.set(isOn, forKey: "wallpaper.on")
        d.set(position.rawValue, forKey: "wallpaper.position")
        d.set(textSize.rawValue, forKey: "wallpaper.textSize")
        d.set(clickable, forKey: "wallpaper.clickable")
        d.set(displayMode.rawValue, forKey: "wallpaper.displayMode")
        d.set(chosenDisplays.sorted(), forKey: "wallpaper.displays")
        d.set(mineOnly, forKey: "wallpaper.mineOnly")
        d.set(usePhoto, forKey: "wallpaper.usePhoto")
        d.set(runsInMenuBar, forKey: "wallpaper.menuBar")
    }

    // MARK: Displays

    func shows(on display: String) -> Bool { displayMode == .all || chosenDisplays.contains(display) }

    func showOnAllDisplays() { displayMode = .all }

    func showOnlyOn(_ displays: Set<String>) {
        guard !displays.isEmpty else { return }
        chosenDisplays = displays
        displayMode = .chosen
    }

    /// Puts the list on a display, or takes it off. At least one connected display keeps it.
    func toggleDisplay(_ display: String, among connected: [String]) {
        if displayMode == .all {
            let rest = Set(connected).subtracting([display])
            guard !rest.isEmpty else { return }
            showOnlyOn(rest)
        } else if chosenDisplays.contains(display) {
            guard !chosenDisplays.subtracting([display]).intersection(connected).isEmpty else { return }
            chosenDisplays.remove(display)
        } else {
            chosenDisplays.insert(display)
        }
    }

    /// The screens the list goes on now. If none of the picked ones is connected, the main one.
    var screens: [NSScreen] {
        let all = NSScreen.screens
        guard displayMode == .chosen else { return all }
        let picked = all.filter { chosenDisplays.contains(DisplayInfo.id(of: $0)) }
        return picked.isEmpty ? Array(all.prefix(1)) : picked
    }

    private func rebuild() {
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        stopTrackingPointer()
        guard let store else { return }
        // Keep refreshing while the app is in the background, so the desktop stays current.
        store.keepsRefreshing = isOn
        if isOn, keepAwake == nil {
            keepAwake = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Keeping the to-do list on the desktop up to date")
        } else if !isOn, let token = keepAwake {
            ProcessInfo.processInfo.endActivity(token)
            keepAwake = nil
        }
        guard isOn else { return }
        if store.phase == .ready { store.startPolling() }

        let screens = self.screens
        if usePhoto {
            // The picture goes in its own window at the desktop-picture level, under the
            // icons and under the list, and never takes clicks.
            for screen in screens {
                let panel = DesktopPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                         backing: .buffered, defer: false)
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.hasShadow = false
                panel.hidesOnDeactivate = false
                panel.isReleasedWhenClosed = false
                panel.animationBehavior = .none
                panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
                panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
                panel.ignoresMouseEvents = true
                let host = DesktopHostingView(rootView: AnyView(DesktopPhotoView().environmentObject(store)))
                host.sizingOptions = []
                panel.contentView = host
                panel.setFrame(screen.frame, display: true)
                panel.orderFront(nil)
                panels.append(panel)
            }
        }
        for screen in screens {
            let frame = frame(on: screen)
            let panel = DesktopPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                     backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.isFloatingPanel = false
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
            let base = CGWindowLevelForKey(clickable ? .desktopIconWindow : .desktopWindow)
            panel.level = NSWindow.Level(rawValue: Int(base) + 1)
            // Clickable: above the desktop icons, but only the cards take clicks. Everywhere
            // else (the gaps in Full Screen) clicks go through to the icons and the desktop.
            panel.ignoresMouseEvents = true
            panel.takesClicksOnlyOnCards = clickable

            let root = WallpaperView(fillsScreen: position == .full, onHitRegions: { [weak self, weak panel] regions in
                    panel?.cardRegions = regions
                    self?.updatePointer()
                })
                .environmentObject(store)
                .environmentObject(self)
            let host = DesktopHostingView(rootView: AnyView(root))
            host.sizingOptions = []
            panel.contentView = host
            panel.setFrame(frame, display: true)
            panel.orderFront(nil)
            panels.append(panel)
        }
        if clickable { startTrackingPointer() }
    }

    // MARK: Clicks over the cards only

    private func startTrackingPointer() {
        guard pointerMonitor == nil else { return }
        // Moves over other apps and the desktop (where clicks pass through the list).
        pointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePointer() }
        }
        updatePointer()
    }

    private func stopTrackingPointer() {
        if let monitor = pointerMonitor { NSEvent.removeMonitor(monitor) }
        pointerMonitor = nil
        hoverTimer?.invalidate()
        hoverTimer = nil
    }

    /// Lets each desktop list window take clicks if the pointer is over one of its cards.
    private func updatePointer() {
        let point = NSEvent.mouseLocation
        var overCard = false
        for panel in panels where panel.takesClicksOnlyOnCards {
            if panel.updateClicks(at: point) { overCard = true }
        }
        if overCard, hoverTimer == nil {
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updatePointer() }
            }
            RunLoop.main.add(timer, forMode: .common)
            hoverTimer = timer
        } else if !overCard {
            hoverTimer?.invalidate()
            hoverTimer = nil
        }
    }

    private func frame(on screen: NSScreen) -> NSRect {
        let area = screen.visibleFrame
        let margin: CGFloat = 24
        switch position {
        case .full:
            return area
        case .right, .left:
            let width = min(420 * textSize.scale, area.width * 0.45)
            let x = position == .right ? area.maxX - width - margin : area.minX + margin
            return NSRect(x: x, y: area.minY + margin, width: width, height: area.height - margin * 2)
        }
    }

    // MARK: Open at Login

    /// Read once and after each change, not on every redraw of the menus.
    private(set) lazy var opensAtLogin: Bool = SMAppService.mainApp.status == .enabled

    func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
        }
        objectWillChange.send()
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: Opening the app from the desktop

    func openApp() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        if let window = NSApp.windows.first(where: { !($0 is DesktopPanel) && $0.canBecomeMain && $0.isVisible }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            // No window open: ask macOS to reopen the app, which brings back its main window.
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

/// A borderless panel that never takes keyboard focus or activates the app,
/// so clicking a checkbox on the desktop leaves your other apps in front.
final class DesktopPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// The clickable desktop list: takes clicks over its cards and nowhere else.
    var takesClicksOnlyOnCards = false
    /// The cards' frames in the content view, top left origin (SwiftUI's global space).
    var cardRegions: [CGRect] = []

    /// Turns clicks on when `screenPoint` is over a card and off when it isn't. Returns
    /// whether it's over a card. Leaves things alone mid-drag, so a scroll or drag that
    /// started on a card isn't cut off.
    @discardableResult
    func updateClicks(at screenPoint: NSPoint) -> Bool {
        guard takesClicksOnlyOnCards, isVisible, let content = contentView else { return false }
        var over = false
        if frame.contains(screenPoint) {
            let p = convertPoint(fromScreen: screenPoint)
            let top = CGPoint(x: p.x, y: content.bounds.height - p.y)
            over = cardRegions.contains { $0.insetBy(dx: -4, dy: -4).contains(top) }
        }
        if NSEvent.pressedMouseButtons != 0 && !ignoresMouseEvents { return true }
        if ignoresMouseEvents == over { ignoresMouseEvents = !over }
        return over
    }
}

/// Lets the first click on the desktop list press a button, even though
/// Kay2-Do isn't the active app.
final class DesktopHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The "Desktop" menu: in the menu bar and in the list's toolbar menu.
struct WallpaperMenu: View {
    @ObservedObject private var wall = WallpaperController.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Toggle("Show List on Desktop", isOn: $wall.isOn)
            .keyboardShortcut("d", modifiers: [.command, .shift])
        Picker("Position", selection: $wall.position) {
            ForEach(WallpaperController.Position.allCases) { Text($0.label).tag($0) }
        }
        Picker("Text Size", selection: $wall.textSize) {
            ForEach(WallpaperController.TextSize.allCases) { Text($0.label).tag($0) }
        }
        Toggle("Only My Tasks", isOn: $wall.mineOnly)
        Toggle("Check Off from the Desktop", isOn: $wall.clickable)
        Menu("Displays") {
            Toggle("All Displays", isOn: Binding(
                get: { wall.displayMode == .all },
                set: { if $0 { wall.showOnAllDisplays() } }
            ))
            Divider()
            let displays = DisplayInfo.all()
            ForEach(displays) { display in
                Toggle(display.name + (display.isMain ? " (Main)" : ""), isOn: Binding(
                    get: { wall.shows(on: display.id) },
                    set: { _ in wall.toggleDisplay(display.id, among: displays.map(\.id)) }
                ))
            }
        }
        Toggle("Use the List's Picture as the Desktop Picture", isOn: $wall.usePhoto)
        Button("Desktop Settings…") {
            openWindow(id: DesktopSettingsView.windowID)
            NSApp.activate()
        }
        Divider()
        Toggle("Open Kay2-Do at Login", isOn: Binding(
            get: { wall.opensAtLogin },
            set: { wall.setOpensAtLogin($0) }
        ))
        Toggle("Keep Running in the Menu Bar", isOn: $wall.runsInMenuBar)
    }
}

/// Opens the "When You're Stuck" window, from the Help menu and the menu bar icon.
struct StuckMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("When You're Stuck…") {
            openWindow(id: StuckView.windowID)
            NSApp.activate()
        }
        .keyboardShortcut("u", modifiers: [.command, .shift])
    }
}

/// The menu under the Kay2-Do icon in the menu bar.
struct MenuBarContent: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var wall = WallpaperController.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open Kay2-Do") {
            wall.showMainWindow { openWindow(id: Kay2DoApp.mainWindowID) }
        }
        Button("Refresh Now") { store.refreshNow() }
            .disabled(store.phase != .ready)
        StuckMenuButton()
        Divider()
        Menu("Desktop") { WallpaperMenu() }
        Divider()
        Button("Quit Kay2-Do") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

/// Notes whether macOS opened Kay2-Do as a login item, and keeps it running
/// after its last window closes.
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var launchedAtLogin = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        if let event = NSAppleEventManager.shared().currentAppleEvent,
           event.eventID == AEEventID(kAEOpenApplication),
           event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem) {
            Self.launchedAtLogin = true
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Only one Kay2-Do at a time. Two copies (say, one opened at login and a newer
    /// build from Xcode) would each draw their own layers over the desktop, and the
    /// stale one can block clicks on desktop icons. The copy that just started wins.
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let me = NSRunningApplication.current
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .filter { $0.processIdentifier != me.processIdentifier }
        guard !others.isEmpty else { return }
        others.forEach { $0.terminate() }
        // A copy too old or too stuck to quit when asked is stopped after a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            others.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
        }
    }
}
#endif
