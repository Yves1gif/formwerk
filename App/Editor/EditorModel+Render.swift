import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// A saved picture of the model, ready for the share sheet or the save dialog.
struct PictureFile: Identifiable {
    let id = UUID()
    let url: URL
}

// The render look: materials per body, the view mode and backdrop, and saving a picture.
extension EditorModel {
    /// The render look only shows while nothing is being edited: sketches, tool handles and the print
    /// check need edges, the grid and their colours. The setting stays on and comes back afterwards.
    var allowsRenderLook: Bool { sketch == nil && tool == nil && printCheck == nil }

    /// True when the 3D view shows the render look right now.
    var showsRenderLook: Bool { viewMode == .render && allowsRenderLook }

    /// Pushes `viewMode` and `renderBackground` to the renderer (called from their `didSet`).
    func renderSettingsChanged() {
        guard let renderer else { return }
        renderer.viewMode = viewMode
        renderer.background = renderBackground
    }

    // MARK: Materials

    /// The bodies a material choice applies to: the selected ones, or every visible body if none is selected.
    var materialTargets: [String] {
        let picked = selectedBodies
        if !picked.isEmpty { return picked }
        return output.bodies.map(\.id).filter { !design.style($0).hidden }
    }

    /// The material these bodies share, or nil if they differ. Bodies without a choice count as the standard one.
    func renderMaterial(of bodies: [String]) -> RenderMaterial? {
        let all = Set(bodies.map { design.style($0).renderMaterial ?? .standard })
        return all.count == 1 ? all.first : nil
    }

    /// Sets what the bodies are made of (undoable). The colour stays.
    func setRenderMaterial(_ material: RenderMaterial, for bodies: [String]) {
        guard !bodies.isEmpty else { return }
        var d = design
        for b in bodies { var s = d.style(b); s.renderMaterial = material; d.bodyStyles[b] = s }
        commit(d, action: String(localized: "Material"))
    }

    // MARK: Pictures

    /// Renders the current view offscreen, `longSide` pixels on its longer side (4K by default) with 4× MSAA,
    /// framed exactly like the 3D view. No selection colours, handles or sketch overlays.
    /// `transparent`: nothing behind the model; nil = transparent if the render backdrop is "Transparent".
    /// Falls back to half the size if the device can't make the picture that big.
    func renderPicture(longSide: Int = 3840, transparent: Bool? = nil) -> CGImage? {
        guard let renderer else { return nil }
        let size = renderer.viewSize
        guard size.width > 1, size.height > 1 else { return nil }
        let clear = transparent ?? (showsRenderLook && renderBackground == .transparent)
        var side = min(max(longSide, 256), 8192)
        while side >= 256 {
            let scale = CGFloat(side) / max(size.width, size.height)
            let w = max(Int((size.width * scale).rounded()), 1), h = max(Int((size.height * scale).rounded()), 1)
            if let image = renderer.renderImage(width: w, height: h, pointScale: scale, transparent: clear, clean: true) {
                return image
            }
            side /= 2
        }
        return nil
    }

    /// PNG data of the current view (see `renderPicture`). Encoding a 4K picture takes a moment:
    /// for the UI use `savePicture`, which encodes off the main thread.
    func renderPicturePNG(longSide: Int = 3840, transparent: Bool? = nil) -> Data? {
        renderPicture(longSide: longSide, transparent: transparent).flatMap(EditorModel.pngData)
    }

    /// Renders the current view and writes it as a PNG into a temporary folder.
    /// The completion runs on the main thread; nil (plus an error toast) if it didn't work.
    func savePicture(longSide: Int = 3840, transparent: Bool? = nil, name: String = "Formwerk",
                     completion: @escaping (PictureFile?) -> Void) {
        guard !output.bodies.isEmpty, let image = renderPicture(longSide: longSide, transparent: transparent) else {
            show(String(localized: "The picture could not be made."), kind: .error)
            completion(nil)
            return
        }
        let safeName = name.isEmpty ? "Formwerk" : name
        DispatchQueue.global(qos: .userInitiated).async {
            var url: URL?
            if let data = EditorModel.pngData(image) {
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("picture-\(UUID().uuidString)")
                let file = dir.appendingPathComponent("\(safeName).png")
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try data.write(to: file)
                    url = file
                } catch {
                    url = nil
                }
            }
            let result = url
            DispatchQueue.main.async { [weak self] in
                if result == nil { self?.show(String(localized: "The picture could not be made."), kind: .error) }
                completion(result.map { PictureFile(url: $0) })
            }
        }
    }

    nonisolated static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
