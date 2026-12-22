import SwiftUI

/// The show above the title of the iPad and iPhone start screen. On short screens (landscape phones, small windows)
/// there is no room above the title: the part then stands beside it, or is left out.
struct LaunchStage: View {
    /// Where the system put the title, in the start screen's coordinates.
    let title: CGRect
    let screen: CGSize
    /// Fixed moment for still pictures; nil = play.
    var time: Double?

    var body: some View {
        let room = title.minY
        let height = min(max(room - 16, 0), 520), width = min(screen.width, height * 1.5)
        if height >= 150 {
            LaunchShowView(time: time)
                .frame(width: width, height: height)
                .position(x: title.midX, y: room - height / 2 - 4)
        } else if title.minX >= 170 {
            LaunchShowView(time: time)
                .frame(width: title.minX * 1.15, height: min(title.minX, screen.height * 0.8))
                .position(x: title.minX * 0.52, y: screen.height / 2)
        }
    }
}

#if os(macOS)
/// The Mac's start window: the same show, "New Design", "Open" and the templates (macOS has no built-in one).
struct StartWindow: View {
    static let id = "start"

    @Environment(\.newDocument) private var newDocument
    @Environment(\.openDocument) private var openDocument
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var recent: [URL] = []

    var body: some View {
        HStack(spacing: 0) {
            stage
            side
        }
        .frame(width: 900, height: 540)
        .onAppear { recent = NSDocumentController.shared.recentDocumentURLs.prefix(4).filter { $0.pathExtension == "formwerk" } }
    }

    private var stage: some View {
        ZStack {
            LaunchBackdrop()
            LaunchShowView()
                .padding(.bottom, 96)
            VStack(spacing: 4) {
                Spacer()
                Text(verbatim: "Formwerk").font(Theme.title(40)).foregroundStyle(.white)
                Text("Design it. Print it.").font(.title3).foregroundStyle(.white.opacity(0.75))
            }
            .padding(.bottom, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }

    private var side: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            Button { create(Design()) } label: {
                Label("New Design", systemImage: "plus").font(.headline).frame(maxWidth: .infinity, minHeight: 30)
            }
            .formwerkGlassButton(prominent: true)
            .keyboardShortcut(.defaultAction)
            Button(action: open) {
                Label("Open…", systemImage: "folder").frame(maxWidth: .infinity, minHeight: 26)
            }
            .formwerkGlassButton()
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if !recent.isEmpty {
                        caption("Recent")
                        ForEach(recent, id: \.self) { url in
                            row(Text(verbatim: url.deletingPathExtension().lastPathComponent), icon: "doc") {
                                Task { try? await openDocument(at: url); dismissWindow(id: Self.id) }
                            }
                        }
                    }
                    caption("Templates")
                    ForEach(TemplateKind.allCases) { t in
                        row(Text(t.title), icon: t.icon) { create(t.design()) }
                    }
                }
            }
            .scrollIndicators(.never)
        }
        .controlSize(.large)
        .buttonBorderShape(.capsule)
        .padding(Theme.Space.l)
        .padding(.top, Theme.Space.xs)
        .frame(width: 300)
        .background(.background)
    }

    private func caption(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.top, Theme.Space.xs).padding(.bottom, 2).padding(.leading, 8)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ title: Text, icon: String, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Button(action: action) {
            HStack(spacing: Theme.Space.xs) {
                Image(systemName: icon).frame(width: 22).foregroundStyle(Theme.blue).accessibilityHidden(true)
                title.lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(minHeight: 32)
            .contentShape(shape)
            .hoverHighlight(shape)
        }
        .buttonStyle(PressScaleButtonStyle(scale: 0.98))
    }

    private func create(_ design: Design) {
        newDocument { FormwerkDocument(design: design) }
        dismissWindow(id: Self.id)
    }

    private func open() {
        dismissWindow(id: Self.id)
        NSDocumentController.shared.openDocument(nil)
    }
}
#endif
