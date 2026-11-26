import Foundation

/// A body built from a triangle mesh, ready to be stored like a STEP import.
struct MeshSolid: Sendable {
    /// BREP text, the format of `Design.importedShapes`.
    let brep: Data
    /// False when the mesh has holes: the body is then an open skin that shows and exports,
    /// but cutting, combining and splitting may not work on it.
    let isClosed: Bool
    let solidCount: Int
    /// Faces after merging flat areas.
    let faceCount: Int
    /// Triangles used (duplicates and zero-area ones are dropped).
    let triangleCount: Int
}

extension Kernel {
    /// Turns a mesh into a solid body: welds the vertices, repairs the winding, builds a watertight
    /// shell and merges coplanar triangles into real flat faces.
    /// Call it on the build worker like every other kernel function.
    static func solid(from mesh: ImportedMesh, maxTriangles: Int = MeshImport.maxTriangles) throws -> MeshSolid {
        guard mesh.triangleCount > 0, mesh.vertexCount > 0 else { throw MeshImportError.empty }
        guard mesh.triangleCount <= maxTriangles else { throw MeshImportError.tooDetailed(limit: maxTriangles) }
        var err = FWError()
        var info = FWMeshSolidInfo()
        var length: Int64 = 0
        let buffer = mesh.positions.withUnsafeBufferPointer { positions in
            mesh.indices.withUnsafeBufferPointer { indices in
                fw_mesh_to_brep(positions.baseAddress, Int32(mesh.vertexCount),
                                indices.baseAddress, Int32(mesh.triangleCount),
                                Int32(maxTriangles), &info, &length, &err)
            }
        }
        guard let buffer else { throw MeshImportError.notABody }
        defer { fw_mesh_free_buffer(buffer) }
        guard length > 0 else { throw MeshImportError.notABody }
        return MeshSolid(brep: Data(bytes: buffer, count: Int(length)), isClosed: info.closed,
                         solidCount: Int(info.solidCount), faceCount: Int(info.faceCount),
                         triangleCount: Int(info.triangleCount))
    }

    /// Reads an STL or 3MF file and builds the body in one go.
    static func readMesh(_ url: URL) throws -> MeshSolid {
        try solid(from: MeshImport.read(url))
    }
}
