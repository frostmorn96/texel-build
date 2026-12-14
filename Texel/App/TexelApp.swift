import SwiftUI

@main
struct TexelApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var cloudSync = CloudSync()
    @State private var app = AppModel()
    @State private var library = LibraryStore()
    @State private var launcher = LauncherStore()
    @State private var pad = ControllerManager()
    @State private var controls = SystemControls()
    @State private var status = DeviceStatus()
    @State private var audio = MenuAudio()
    @State private var music = MusicLink()
    @State private var pro = ProStore()
    @State private var patreon = PatreonMembership()
    @State private var skins = SkinStore()
    @State private var mappings = MappingStore()
    @State private var touchLayouts = TouchLayoutStore()
    #if TEXEL_TEST_PRESET
    @UIApplicationDelegateAdaptor(TestPresetDelegate.self) private var testPresetDelegate
    #endif

    init() {
        // Texel Labs switches that cores read when they start (PS2 speed-ups), set before any core is opened.
        TexelLabs.applyLaunchEnvironment()
        #if TEXEL_TEST_PRESET
        TestPreset.apply()
        #endif
        TexelTips.configure()
        // The "Wii graphics test" screen of the 1.0.6 betas saved engine overrides. The screen is gone (the stretched
        // models were a processor-flag fault, fixed in the engine), so its choices are cleared instead of staying
        // stuck on a tester's phone. Launch arguments (`-coreOption.<key>`) still work.
        ["dolphin_shader_compilation_mode", "dolphin_vertex_rounding", "dolphin_fast_depth_calculation", "dolphin_renderer"]
            .forEach { UserDefaults.standard.removeObject(forKey: "coreOption.\($0)") }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(cloudSync)
                .environment(app)
                .environment(library)
                .environment(launcher)
                .environment(pad)
                .environment(controls)
                .environment(status)
                .environment(audio)
                .environment(music)
                .environment(pro)
                .environment(patreon)
                .environment(skins)
                .environment(mappings)
                .environment(touchLayouts)
                .task { pro.start() }
                .task { patreon.start() }
                // Insider and Champion members get Texel Pro too, alongside any App Store purchase.
                .onChange(of: patreon.unlocksPro, initial: true) { _, unlocks in pro.patronPro = unlocks }
                .onChange(of: pro.isPro, initial: true) { _, isPro in cloudSync.setPro(isPro) }
                .task { if !ScreenshotMode.isOn { RetroAchievements.shared.restoreSession() } }
                .task { if !ScreenshotMode.isOn { cloudSync.attach(library) } }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    cloudSync.foreground(phase == .active)
                    music.spotify.setForeground(phase == .active)
                    if phase == .active { Task { await patreon.refreshIfNeeded() } }
                    if phase == .active && !ScreenshotMode.isOn {
                        ImportFolder.prepare()
                        if !cloudSync.isPlaying && !app.showAddGames { app.importGames(ImportFolder.takeWaiting()) }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .texelLibraryContentsChanged)) { _ in cloudSync.libraryChanged() }
                .preferredColorScheme(.dark)
                .tint(Theme.v)
        }
    }
}
