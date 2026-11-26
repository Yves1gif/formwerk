import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// STL and 3MF files (whatever type the system knows for these extensions).
    static var meshFiles: [UTType] {
        MeshImport.fileExtensions.compactMap { UTType(filenameExtension: $0) }
    }

    /// Everything the Import button can open: STEP, STL and 3MF.
    static var importableFiles: [UTType] { stepFiles + meshFiles }
}

extension EditorModel {
    /// Imports any supported file: STEP goes to the STEP reader, STL and 3MF become a solid body.
    func importFile(_ url: URL) {
        switch url.pathExtension.lowercased() {
        case "step", "stp":
            importSTEP(url)
        case "stl", "3mf":
            importMesh(url)
        default:
            show(MeshImportError.unsupported.localizedDescription, kind: .error)
        }
    }

    /// Imports an STL or 3MF file as a body. It is stored exactly like a STEP import (BREP data in
    /// `importedShapes` plus an import step), so every tool works on it and old files stay valid.
    func importMesh(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        worker.run({ () -> Result<MeshSolid, Error> in
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do { return .success(try Kernel.readMesh(url)) } catch { return .failure(error) }
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let solid):
                var d = self.design
                let key = UUID().uuidString
                d.importedShapes[key] = solid.brep
                d.features.append(Feature(name: d.nextName(for: .importBody),
                                          operation: .importBody(ImportFeature(shapeKey: key, fileName: url.lastPathComponent))))
                self.commit(d, action: String(localized: "Import"))
                if !solid.isClosed {
                    self.show(String(localized: "This model has holes. Some tools may not work on it."))
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.fitView() }
            case .failure(let e):
                self.show(e.localizedDescription, kind: .error)
            }
        }
    }
}
