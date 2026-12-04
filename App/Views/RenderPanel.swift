import simd
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

/// Make the part look like the real thing and save a picture of it:
/// working/render look, backdrop, material for the selected bodies (or all), "Save picture".
/// Meant for a popover on iPad and Mac; on iPhone the popover becomes a half-height sheet
/// that leaves the 3D view usable behind it.
struct RenderPanel: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var picture: PictureFile?
    @State private var savedCount = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                header
                lookSection
                if model.viewMode == .render {
                    backgroundSection
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                materialSection
            }
            .padding(Theme.Space.m)
            .animation(Theme.Motion.snappy, value: model.viewMode)
        }
        .formwerkBottomBar { saveBar }
        .frame(minWidth: 320, idealWidth: 380, maxWidth: 460, minHeight: 360, idealHeight: 560)
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationDragIndicator(.visible)
        .formwerkFeedback(.selection, trigger: model.viewMode)
        .formwerkFeedback(.selection, trigger: model.renderBackground)
        .formwerkFeedback(.success, trigger: savedCount)
        .onAppear {
            // Opening the panel is asking for the render look.
            if model.viewMode == .working { model.viewMode = .render }
        }
        #if os(iOS)
        .sheet(item: $picture) { file in ShareSheet(url: file.url) }
        #else
        .onChange(of: picture?.id) { _, _ in if let p = picture { saveOnMac(p); picture = nil } }
        #endif
    }

    // MARK: Sections

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Label {
                Text("Render")
            } icon: {
                Image(systemName: "camera.aperture").foregroundStyle(Theme.signal)
            }
            .font(Theme.title(Theme.panelTitleSize, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
            Spacer()
            Button("Done") { dismiss() }
                .font(.body.weight(.semibold))
                .keyboardShortcut(.cancelAction)
        }
    }

    private var lookSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Picker("View", selection: $model.viewMode) {
                Text("Working").tag(ViewMode.working)
                Text("Render").tag(ViewMode.render)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if model.viewMode == .render && !model.allowsRenderLook {
                Label("Finish the sketch or tool to see the render look.", systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var backgroundSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            sectionTitle("Background")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Space.xs), count: 4), spacing: Theme.Space.xs) {
                ForEach(RenderBackground.allCases) { bg in
                    let selected = model.renderBackground == bg
                    Button { model.renderBackground = bg } label: {
                        VStack(spacing: Theme.Space.xxs) {
                            BackgroundSwatch(background: bg)
                                .frame(height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                                    .strokeBorder(selected ? Theme.blue : Color.primary.opacity(0.18), lineWidth: selected ? 2.5 : 1))
                            Text(bg.title)
                                .font(.caption2.weight(selected ? .semibold : .regular))
                                .foregroundStyle(selected ? Color.primary : Color.secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity, minHeight: 26, alignment: .top)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleButtonStyle(scale: 0.94))
                    .accessibilityLabel(Text(bg.title))
                    .demoAnchor("render.bg.\(bg.rawValue)")  // Demo
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .animation(Theme.Motion.snappy, value: model.renderBackground)
        }
    }

    private var materialSection: some View {
        let targets = model.materialTargets
        let current = model.renderMaterial(of: targets)
        let style = targets.first.map { model.design.style($0) } ?? BodyStyle()
        let color = Palette.bodies[style.colorIndex % Palette.bodies.count]
        return VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(alignment: .firstTextBaseline) {
                sectionTitle("Material")
                Spacer()
                Text(targetName).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            if targets.isEmpty {
                Text("No bodies yet. Start with a sketch or a box.").font(.footnote).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: Theme.Space.xs)], spacing: Theme.Space.xs) {
                    ForEach(RenderMaterial.allCases) { m in
                        let selected = current == m
                        Button { model.setRenderMaterial(m, for: targets) } label: {
                            VStack(spacing: Theme.Space.xxs) {
                                MaterialSwatch(material: m, color: color, size: 40)
                                    .padding(4)
                                    .overlay(Circle().strokeBorder(selected ? Theme.blue : .clear, lineWidth: 2.5))
                                Text(m.title)
                                    .font(.caption2.weight(selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                                    .minimumScaleFactor(0.8)
                                    .frame(maxWidth: .infinity, minHeight: 26, alignment: .top)
                            }
                            .padding(.vertical, Theme.Space.xxs)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressScaleButtonStyle(scale: 0.92))
                        .accessibilityLabel(Text(m.title))
                        .demoAnchor("render.mat.\(m.rawValue)")  // Demo
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .animation(Theme.Motion.snappy, value: current)
                .formwerkFeedback(.selection, trigger: current)
            }
        }
    }

    private var saveBar: some View {
        VStack(spacing: Theme.Space.xxs) {
            Button {
                save()
            } label: {
                HStack(spacing: Theme.Space.xs) {
                    if saving {
                        ProgressView().controlSize(.small).tint(.white)
                    } else {
                        Image(systemName: "square.and.arrow.down")
                    }
                    Text("Save picture")
                }
            }
            .buttonStyle(PanelButtonStyle(prominent: true))
            .disabled(saving || model.output.bodies.isEmpty)
            Text("Saves what you see as a 4K PNG.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: 460)
        .padding(.horizontal, Theme.Space.m)
        .padding(.vertical, Theme.Space.s)
    }

    private func sectionTitle(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
    }

    /// Whose material the chips change: the picked body, "3 bodies", or all of them.
    private var targetName: String {
        let picked = model.selectedBodies
        if picked.count == 1, let id = picked.first {
            if let name = model.design.style(id).name { return name }
            if let i = model.output.bodies.firstIndex(where: { $0.id == id }) { return String(localized: "Body \(i + 1)") }
        }
        if picked.count > 1 { return String(localized: "\(picked.count) bodies") }
        return String(localized: "All bodies")
    }

    // MARK: Saving

    private func save() {
        saving = true
        // A moment later, so the spinner shows before the 4K frame is rendered.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 40_000_000)
            model.savePicture { file in
                saving = false
                picture = file
                if file != nil { savedCount += 1 }
            }
        }
    }

    #if os(macOS)
    private func saveOnMac(_ file: PictureFile) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.url.lastPathComponent
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let dest = panel.url {
            try? FileManager.default.removeItem(at: dest)
            do { try FileManager.default.copyItem(at: file.url, to: dest) } catch { model.show(error.localizedDescription, kind: .error) }
        }
    }
    #endif
}

// MARK: - Names

extension RenderMaterial {
    var title: String {
        switch self {
        case .plaMatte: String(localized: "PLA matte")
        case .plaSilk: String(localized: "PLA silk")
        case .petg: String(localized: "PETG")
        case .resin: String(localized: "Resin")
        case .metal: String(localized: "Metal")
        case .wood: String(localized: "Wood")
        case .rubber: String(localized: "Rubber (TPU)")
        case .clear: String(localized: "Clear")
        }
    }
}

extension RenderBackground {
    var title: String {
        switch self {
        case .studioLight: String(localized: "Studio light")
        case .studioDark: String(localized: "Studio dark")
        case .werkBlue: String(localized: "Werk Blue")
        case .transparent: String(localized: "Transparent")
        }
    }
}

// MARK: - Swatches

/// A small lit ball in the body's colour that hints at the material: matte, glossy, metal, clear …
struct MaterialSwatch: View {
    let material: RenderMaterial
    let color: SIMD4<Float>
    var size: CGFloat = 40

    var body: some View {
        let t = material.tinted(SIMD3(color.x, color.y, color.z))
        let base = Color(red: Double(t.x), green: Double(t.y), blue: Double(t.z))
        let gloss = Double(1 - material.roughness)
        ZStack {
            Circle().fill(base.opacity(Double(material.opacity < 1 ? 0.35 : 1)))
            if material.metallic > 0.5 {
                // Metal mirrors the room: light and dark bands instead of a soft falloff.
                Circle().fill(LinearGradient(stops: [
                    .init(color: .white.opacity(0.55), location: 0.0),
                    .init(color: .white.opacity(0.0), location: 0.35),
                    .init(color: .black.opacity(0.30), location: 0.55),
                    .init(color: .white.opacity(0.25), location: 0.8),
                    .init(color: .black.opacity(0.15), location: 1.0),
                ], startPoint: .top, endPoint: .bottom))
            } else {
                Circle().fill(LinearGradient(colors: [.white.opacity(0.08 + 0.2 * gloss), .clear, .black.opacity(0.28)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            Circle().fill(RadialGradient(colors: [.white.opacity(0.2 + 0.75 * gloss), .white.opacity(0)],
                                         center: UnitPoint(x: 0.34, y: 0.28), startRadius: 0,
                                         endRadius: size * CGFloat(0.14 + 0.42 * material.roughness)))
        }
        .overlay(Circle().strokeBorder(Color.primary.opacity(0.22)))
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A small preview of a render backdrop (a checkerboard for "Transparent").
private struct BackgroundSwatch: View {
    let background: RenderBackground

    var body: some View {
        if background == .transparent {
            Canvas { context, size in
                let cell: CGFloat = 8
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.9)))
                var row = 0
                var y: CGFloat = 0
                while y < size.height {
                    var x: CGFloat = row % 2 == 0 ? 0 : cell
                    while x < size.width {
                        context.fill(Path(CGRect(x: x, y: y, width: cell, height: cell)), with: .color(Color(white: 0.76)))
                        x += cell * 2
                    }
                    y += cell
                    row += 1
                }
            }
            .accessibilityHidden(true)
        } else {
            let g = background.gradient
            LinearGradient(colors: [Color(red: Double(g.top.x), green: Double(g.top.y), blue: Double(g.top.z)),
                                    Color(red: Double(g.bottom.x), green: Double(g.bottom.y), blue: Double(g.bottom.z))],
                           startPoint: .top, endPoint: .bottom)
                .accessibilityHidden(true)
        }
    }
}
