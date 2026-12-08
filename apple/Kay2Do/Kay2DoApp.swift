import SwiftUI

@main
struct Kay2DoApp: App {
    static let mainWindowID = "main"
    @StateObject private var store = Store()
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage("wallpaper.menuBar") private var menuBarShown = true
    #endif

    var body: some Scene {
        WindowGroup(id: Self.mainWindowID) {
            RootView()
                .environmentObject(store)
                .onOpenURL { store.open($0) }
                #if os(macOS)
                .onAppear {
                    WallpaperController.shared.attach(store)
                    WallpaperController.shared.startQuietlyIfLaunchedAtLogin()
                }
                #endif
        }
        .onChange(of: scenePhase) { _, phase in
            store.setActive(phase == .active)
        }
        .commands {
            // Frees Command-N for "New Task" (the toolbar button owns the shortcut).
            CommandGroup(replacing: .newItem) { }
            #if os(macOS)
            CommandMenu("Desktop") {
                WallpaperMenu()
            }
            CommandGroup(before: .help) {
                StuckMenuButton()
            }
            #endif
        }
        #if os(macOS)
        Window("Desktop Settings", id: DesktopSettingsView.windowID) {
            DesktopSettingsView()
                .environmentObject(store)
        }
        .windowResizability(.contentMinSize)

        Window(StuckGuide.windowTitle, id: StuckView.windowID) {
            StuckView()
        }
        .defaultSize(width: 760, height: 640)

        MenuBarExtra("Kay2-Do", systemImage: "checklist", isInserted: Binding(
            get: { menuBarShown },
            set: { shown in
                if shown != WallpaperController.shared.runsInMenuBar {
                    WallpaperController.shared.runsInMenuBar = shown
                }
            }
        )) {
            MenuBarContent()
                .environmentObject(store)
        }
        #endif
    }
}
