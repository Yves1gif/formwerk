import SwiftUI

extension EditorModel {
    /// Makes a USDZ of the visible bodies and hands back its URL.
    func makeUSDZ(completion: @escaping (URL?) -> Void) {
        let bodies = output.bodies.filter { !design.style($0.id).hidden }
        guard !bodies.isEmpty else { show(String(localized: "There is nothing to export yet.")); completion(nil); return }
        let styles = bodies.map { design.style($0.id) }
        worker.run({ () -> URL? in
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ar-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("Formwerk.usdz")
            let export = bodies.enumerated().map { i, b in
                ExportBody(name: "Body\(i + 1)", mesh: b.shape.mesh(linear: 0.05, angular: 0.3),
                           color: Palette.bodies[styles[i].colorIndex % Palette.bodies.count])
            }
            return (try? USDZExport.write(export, materials: styles.map(\.renderMaterial), to: url)) != nil ? url : nil
        }) { [weak self] url in
            if url == nil { self?.show(String(localized: "Couldn't make the AR file."), kind: .error) }
            completion(url)
        }
    }
}
