import SwiftUI

@main
struct FormwerkApp: App {
    init() {
        Theme.registerFonts()
        if SelfTest.requested { MainActor.assumeIsolated { SelfTest.run() } }
        if SelfTest.walkRequested { MainActor.assumeIsolated { SelfTest.walk() } }
        #if os(iOS)
        if ScreenshotMode.current != nil { MainActor.assumeIsolated { ScreenshotMode.presentOverLaunch() } }
        if DemoDirector.requested { MainActor.assumeIsolated { DemoDirector.launch() } }  // Demo: -formwerkDemo <chapter>
        MainActor.assumeIsolated { TouchShowcase.install() }
        #else
        if ScreenshotMode.current != nil { MainActor.assumeIsolated { ScreenshotMode.openOnMac() } }
        #endif
    }

    var body: some Scene {
        #if os(macOS)
        startWindow
        #endif
        documents

        #if os(iOS)
        // The start screen: big title on Werk Blue, "New Design" and the templates.
        DocumentGroupLaunchScene {
            NewDocumentButton("New Design")
            ForEach(TemplateKind.allCases) { t in
                NewDocumentButton(t.title, for: FormwerkDocument.self) { FormwerkDocument(design: t.design()) }
            }
        } background: {
            LaunchBackdrop()
        } backgroundAccessoryView: { geometry in
            LaunchStage(title: geometry.titleViewFrame, screen: geometry.frame.size)
        }
        #endif

        #if os(macOS)
        Settings {
            TabView {
                InputSettingsView().tabItem { Label("Input", systemImage: "keyboard") }
                NavigationStack { AboutView() }.tabItem { Label("About", systemImage: "info.circle") }
            }
            .frame(width: 520, height: 520)
        }
        #endif
    }

    #if os(macOS)
    /// Comes up when the app starts without a document (macOS 15; before that from the Window menu).
    private var startWindow: some Scene {
        let window = Window(Text(verbatim: "Formwerk"), id: StartWindow.id) { StartWindow() }
            .windowStyle(.hiddenTitleBar)
            .windowResizability(.contentSize)
            .defaultPosition(.center)
        if #available(macOS 15, *) {
            return window.restorationBehavior(.disabled).defaultLaunchBehavior(ScreenshotMode.current == nil || ScreenshotMode.current == .start ? .presented : .suppressed)
        } else {
            return window
        }
    }
    #endif

    private var documents: some Scene {
        DocumentGroup(newDocument: { FormwerkDocument.new() }) { file in
            // A reload (iCloud change, Revert) can bring a new document object: start a fresh editor for it,
            // otherwise the old one would keep editing a document that is no longer saved.
            EditorView(document: file.document)
                .id(ObjectIdentifier(file.document))
        }
        .commands { FormwerkCommands() }
    }
}

enum TemplateKind: String, CaseIterable, Identifiable {
    case keychain, box, bracket, pot, stand, hook, coaster, comb, handle
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .keychain: "Keychain"
        case .box: "Open box"
        case .bracket: "Wall bracket"
        case .pot: "Plant pot"
        case .stand: "Phone stand"
        case .hook: "Wall hook"
        case .coaster: "Hex coaster"
        case .comb: "Cable comb"
        case .handle: "Drawer handle"
        }
    }

    var icon: String {
        switch self {
        case .keychain: "tag"
        case .box: "shippingbox"
        case .bracket: "square.split.bottomrightquarter"
        case .pot: "leaf"
        case .stand: "iphone"
        case .hook: "paperclip"
        case .coaster: "hexagon"
        case .comb: "cable.connector"
        case .handle: "hand.draw"
        }
    }

    func design() -> Design {
        switch self {
        case .keychain: Templates.keychain()
        case .box: Templates.box()
        case .bracket: Templates.wallBracket()
        case .pot: Templates.plantPot()
        case .stand: Templates.phoneStand()
        case .hook: Templates.wallHook()
        case .coaster: Templates.hexCoaster()
        case .comb: Templates.cableComb()
        case .handle: Templates.drawerHandle()
        }
    }
}

/// Menu bar (Mac) and hardware keyboard shortcuts (iPad). The focused editor answers them.
struct FormwerkCommands: Commands {
    @FocusedObject private var model: EditorModel?
    #if os(macOS)
    @Environment(\.newDocument) private var newDocument
    #endif

    var body: some Commands {
        #if os(macOS)
        CommandGroup(after: .newItem) {
            Menu("New from Template") {
                ForEach(TemplateKind.allCases) { t in
                    Button(t.title) { newDocument { FormwerkDocument(design: t.design()) } }
                }
            }
        }
        #endif
        CommandMenu("Model") {
            Button("New Sketch") { if model?.sketch == nil { model?.startSketch() } }.keyboardShortcut("k", modifiers: [.command, .shift])
            Divider()
            Button("Extrude") { model?.start(.extrude) }.keyboardShortcut("e", modifiers: [.command, .shift])
            Button("Revolve") { model?.start(.revolve) }
            Button("Sweep along a path") { model?.start(.sweep) }
            Button("Blend between shapes") { model?.start(.loft) }
            Button("Push/Pull") { model?.start(.pushPull) }
            Button("Fillet") { model?.start(.fillet) }.keyboardShortcut("f", modifiers: [.command, .shift])
            Button("Chamfer") { model?.start(.chamfer) }
            Button("Hollow") { model?.start(.shell) }
            Button("Hole") { model?.start(.hole) }.keyboardShortcut("h", modifiers: [.command, .shift])
            Button("Text") { model?.start(.text) }
            Divider()
            Button("Box") { model?.start(.box) }
            Button("Cylinder") { model?.start(.cylinder) }
            Divider()
            Button("Move") { model?.start(.move) }.keyboardShortcut("m", modifiers: [.command, .shift])
            Button("Mirror") { model?.start(.mirror) }
            Button("Pattern") { model?.start(.pattern) }
            Button("Combine") { model?.start(.combine) }
            Button("Split") { model?.start(.split) }
            Divider()
            Button("Measure") { model?.start(.measure) }
        }
        CommandMenu("View") {
            Button("Fit All") { model?.fitView() }.keyboardShortcut("0", modifiers: .command)
            Button("Top") { model?.setView(.top) }.keyboardShortcut("1", modifiers: .command)
            Button("Front") { model?.setView(.front) }.keyboardShortcut("2", modifiers: .command)
            Button("Right") { model?.setView(.right) }.keyboardShortcut("3", modifiers: .command)
            Button("3D View") { model?.setView(.iso) }.keyboardShortcut("4", modifiers: .command)
            Button("Perspective / Orthographic") { model?.toggleOrthographic() }.keyboardShortcut("5", modifiers: .command)
            Divider()
            Button("Section View") { model?.toggleSection() }
            Button("Show All Sketches") { model?.showAllSketches.toggle() }
        }
    }
}
