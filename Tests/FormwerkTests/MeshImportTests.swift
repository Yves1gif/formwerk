import Compression
import simd
import XCTest

final class MeshImportTests: XCTestCase {
    // MARK: - Test meshes

    /// The 8 corners of a box; bit 0 = x, bit 1 = y, bit 2 = z.
    private func corners(origin: SIMD3<Double>, size: SIMD3<Double>) -> [SIMD3<Double>] {
        (0..<8).map { i in
            origin + SIMD3(Double(i & 1), Double((i >> 1) & 1), Double((i >> 2) & 1)) * size
        }
    }

    /// 12 triangles, counter-clockwise seen from outside.
    private let boxTriangles: [[Int]] = [
        [0, 2, 3], [0, 3, 1],  // bottom
        [4, 5, 7], [4, 7, 6],  // top
        [0, 1, 5], [0, 5, 4],  // front
        [2, 6, 7], [2, 7, 3],  // back
        [0, 4, 6], [0, 6, 2],  // left
        [1, 3, 7], [1, 7, 5],  // right
    ]

    /// A box the way STL stores it: three own vertices per triangle.
    private func boxSoup(origin: SIMD3<Double> = .zero, size: SIMD3<Double> = SIMD3(10, 10, 10),
                         reversed: Bool = false, skip: Set<Int> = []) -> ImportedMesh {
        let c = corners(origin: origin, size: size)
        var mesh = ImportedMesh()
        for (n, t) in boxTriangles.enumerated() where !skip.contains(n) {
            for i in reversed ? [t[0], t[2], t[1]] : t {
                mesh.positions += [c[i].x, c[i].y, c[i].z]
                mesh.indices.append(UInt32(mesh.indices.count))
            }
        }
        return mesh
    }

    private func merged(_ meshes: [ImportedMesh]) -> ImportedMesh {
        var out = ImportedMesh()
        for m in meshes {
            let base = UInt32(out.vertexCount)
            out.positions += m.positions
            out.indices += m.indices.map { $0 + base }
        }
        return out
    }

    private func binarySTL(_ mesh: ImportedMesh, header: String = "Formwerk test") -> Data {
        var d = Data(header.utf8.prefix(80))
        d.append(Data(count: 80 - d.count))
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        put(UInt32(mesh.triangleCount).littleEndian)
        for t in 0..<mesh.triangleCount {
            for _ in 0..<3 { put(Float(0).bitPattern.littleEndian) }
            for k in 0..<3 {
                let v = Int(mesh.indices[t * 3 + k])
                for c in 0..<3 { put(Float(mesh.positions[v * 3 + c]).bitPattern.littleEndian) }
            }
            put(UInt16(0))
        }
        return d
    }

    private func textSTL(_ mesh: ImportedMesh) -> Data {
        var s = "solid box\n"
        for t in 0..<mesh.triangleCount {
            s += " facet normal 0 0 0\n  outer loop\n"
            for k in 0..<3 {
                let v = Int(mesh.indices[t * 3 + k])
                s += "   vertex \(mesh.positions[v * 3]) \(mesh.positions[v * 3 + 1])   \(mesh.positions[v * 3 + 2])e0\r\n"
            }
            s += "  endloop\n endfacet\n"
        }
        s += "endsolid box\n"
        return Data(s.utf8)
    }

    /// A model file with one box object (shared vertices) and whatever else is passed in.
    private func modelXML(unit: String, size: Double, extraResources: String = "", build: String) -> String {
        let c = corners(origin: .zero, size: SIMD3(size, size, size))
        let vertices = c.map { "<vertex x=\"\($0.x)\" y=\"\($0.y)\" z=\"\($0.z)\"/>" }.joined()
        let triangles = boxTriangles.map { "<triangle v1=\"\($0[0])\" v2=\"\($0[1])\" v3=\"\($0[2])\"/>" }.joined()
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <model unit="\(unit)" xml:lang="en-US" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02" \
        xmlns:p="http://schemas.microsoft.com/3dmanufacturing/production/2015/06">
        <resources>
        <object id="1" type="model"><mesh><vertices>\(vertices)</vertices><triangles>\(triangles)</triangles></mesh></object>
        \(extraResources)
        </resources>
        <build>\(build)</build>
        </model>
        """
    }

    private let rels = """
    <?xml version="1.0" encoding="UTF-8"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
    <Relationship Target="/3D/3dmodel.model" Id="rel0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/>
    </Relationships>
    """

    private func le<T: FixedWidthInteger>(_ d: inout Data, _ v: T) {
        withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
    }

    /// A zip with deflate-compressed files, the way real 3MF files are packed.
    private func deflatedZip(_ files: [(String, Data)]) -> Data {
        var out = Data(), central = Data()
        for (name, data) in files {
            var packed = Data(count: data.count + 1024)
            let n = packed.withUnsafeMutableBytes { dst in
                data.withUnsafeBytes { src in
                    compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, dst.count,
                                              src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
                }
            }
            XCTAssertGreaterThan(n, 0)
            packed = packed.prefix(n)
            let nameData = Data(name.utf8), crc = CRC32.checksum(data), offset = UInt32(out.count)
            le(&out, UInt32(0x04034b50)); le(&out, UInt16(20)); le(&out, UInt16(0)); le(&out, UInt16(8))
            le(&out, UInt16(0)); le(&out, UInt16(0x21))
            le(&out, crc); le(&out, UInt32(packed.count)); le(&out, UInt32(data.count))
            le(&out, UInt16(nameData.count)); le(&out, UInt16(0))
            out.append(nameData); out.append(packed)
            le(&central, UInt32(0x02014b50)); le(&central, UInt16(20)); le(&central, UInt16(20)); le(&central, UInt16(0))
            le(&central, UInt16(8)); le(&central, UInt16(0)); le(&central, UInt16(0x21))
            le(&central, crc); le(&central, UInt32(packed.count)); le(&central, UInt32(data.count))
            le(&central, UInt16(nameData.count)); le(&central, UInt16(0)); le(&central, UInt16(0))
            le(&central, UInt16(0)); le(&central, UInt16(0)); le(&central, UInt32(0)); le(&central, offset)
            central.append(nameData)
        }
        let cdOffset = UInt32(out.count)
        out.append(central)
        le(&out, UInt32(0x06054b50)); le(&out, UInt16(0)); le(&out, UInt16(0))
        le(&out, UInt16(files.count)); le(&out, UInt16(files.count))
        le(&out, UInt32(central.count)); le(&out, cdOffset); le(&out, UInt16(0))
        return out
    }

    private func bounds(_ mesh: ImportedMesh) -> (min: SIMD3<Double>, max: SIMD3<Double>) {
        var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
        for i in 0..<mesh.vertexCount {
            let p = SIMD3(mesh.positions[i * 3], mesh.positions[i * 3 + 1], mesh.positions[i * 3 + 2])
            lo = simd_min(lo, p); hi = simd_max(hi, p)
        }
        return (lo, hi)
    }

    // MARK: - STL

    func testBinarySTL() throws {
        let box = boxSoup()
        let mesh = try MeshImport.parse(binarySTL(box), fileExtension: "STL")
        XCTAssertEqual(mesh.triangleCount, 12)
        XCTAssertEqual(mesh.vertexCount, 36)
        XCTAssertEqual(mesh, box)
    }

    func testBinarySTLWhoseHeaderStartsWithSolid() throws {
        let mesh = try MeshImport.parseSTL(binarySTL(boxSoup(), header: "solid made by some exporter"))
        XCTAssertEqual(mesh.triangleCount, 12)
    }

    func testTextSTL() throws {
        let box = boxSoup(origin: SIMD3(-2.5, 0, 1), size: SIMD3(5, 7.25, 3))
        let mesh = try MeshImport.parseSTL(textSTL(box))
        XCTAssertEqual(mesh.triangleCount, 12)
        XCTAssertEqual(mesh.positions.count, box.positions.count)
        for (a, b) in zip(mesh.positions, box.positions) { XCTAssertEqual(a, b, accuracy: 1e-9) }
    }

    func testTooManyTrianglesIsRefused() {
        XCTAssertThrowsError(try MeshImport.parseSTL(binarySTL(boxSoup()), maxTriangles: 5)) {
            XCTAssertEqual($0 as? MeshImportError, .tooDetailed(limit: 5))
        }
        XCTAssertThrowsError(try MeshImport.parseSTL(textSTL(boxSoup()), maxTriangles: 5)) {
            XCTAssertEqual($0 as? MeshImportError, .tooDetailed(limit: 5))
        }
        XCTAssertThrowsError(try Kernel.solid(from: boxSoup(), maxTriangles: 5)) {
            XCTAssertEqual($0 as? MeshImportError, .tooDetailed(limit: 5))
        }
    }

    func testRubbishIsRefused() {
        XCTAssertThrowsError(try MeshImport.parse(Data("hello".utf8), fileExtension: "stl")) {
            XCTAssertEqual($0 as? MeshImportError, .unreadable)
        }
        XCTAssertThrowsError(try MeshImport.parse(Data("hello".utf8), fileExtension: "obj")) {
            XCTAssertEqual($0 as? MeshImportError, .unsupported)
        }
        XCTAssertThrowsError(try MeshImport.parse(Data(count: 84), fileExtension: "stl")) {
            XCTAssertEqual($0 as? MeshImportError, .empty)
        }
    }

    // MARK: - Zip and 3MF

    func testZipReaderReadsStoredAndDeflatedFiles() throws {
        let text = Data(String(repeating: "Formwerk reads zips. ", count: 500).utf8)
        let stored = try ZipReader(Zip.store([("a/One.txt", text), ("two.bin", Data([1, 2, 3]))]))
        XCTAssertEqual(stored.file("/a/one.txt"), text)
        XCTAssertEqual(stored.file("two.bin"), Data([1, 2, 3]))
        XCTAssertNil(stored.file("missing"))

        let packed = deflatedZip([("a/One.txt", text), ("two.bin", Data([1, 2, 3]))])
        XCTAssertLessThan(packed.count, text.count)
        let deflated = try ZipReader(packed)
        XCTAssertEqual(deflated.file("a/One.txt"), text)
        XCTAssertEqual(deflated.file("two.bin"), Data([1, 2, 3]))
        XCTAssertEqual(deflated.names, ["a/One.txt", "two.bin"])
    }

    func test3MFUnitsAndTransforms() throws {
        // A 1 inch cube, used through a part that shifts it 2 inches in x, placed 1 inch up.
        let xml = modelXML(
            unit: "inch", size: 1,
            extraResources: "<object id=\"2\"><components><component objectid=\"1\" transform=\"1 0 0 0 1 0 0 0 1 2 0 0\"/></components></object>",
            build: "<item objectid=\"2\" transform=\"1 0 0 0 1 0 0 0 1 0 0 1\"/>")
        let file = deflatedZip([("_rels/.rels", Data(rels.utf8)), ("3D/3dmodel.model", Data(xml.utf8))])
        let mesh = try MeshImport.parse(file, fileExtension: "3mf")
        XCTAssertEqual(mesh.triangleCount, 12)
        XCTAssertEqual(mesh.vertexCount, 8)
        let b = bounds(mesh)
        XCTAssertEqual(b.min.x, 50.8, accuracy: 1e-9); XCTAssertEqual(b.max.x, 76.2, accuracy: 1e-9)
        XCTAssertEqual(b.min.y, 0, accuracy: 1e-9); XCTAssertEqual(b.max.y, 25.4, accuracy: 1e-9)
        XCTAssertEqual(b.min.z, 25.4, accuracy: 1e-9); XCTAssertEqual(b.max.z, 50.8, accuracy: 1e-9)

        let solid = try Kernel.solid(from: mesh)
        XCTAssertTrue(solid.isClosed)
        XCTAssertEqual(try Kernel.shape(fromBREP: solid.brep).properties.volume, 25.4 * 25.4 * 25.4, accuracy: 1e-3)
    }

    func test3MFSeveralItemsAndRotation() throws {
        // Two copies of a 10 mm cube; the second one is turned 90° about z and moved.
        let xml = modelXML(unit: "millimeter", size: 10,
                           build: "<item objectid=\"1\"/><item objectid=\"1\" transform=\"0 1 0 -1 0 0 0 0 1 40 0 0\"/>")
        let mesh = try MeshImport.parse(Zip.store([("3D/3dmodel.model", Data(xml.utf8))]), fileExtension: "3mf")
        XCTAssertEqual(mesh.triangleCount, 24)
        let b = bounds(mesh)
        XCTAssertEqual(b.min.x, 0, accuracy: 1e-9); XCTAssertEqual(b.max.x, 40, accuracy: 1e-9)
        XCTAssertEqual(b.max.y, 10, accuracy: 1e-9)
        let solid = try Kernel.solid(from: mesh)
        XCTAssertEqual(solid.solidCount, 2)
        XCTAssertTrue(solid.isClosed)
    }

    func test3MFWithMeshInASecondFile() throws {
        // Bambu Studio / MakerWorld style: the main file only points to 3D/Objects/part.model.
        let part = modelXML(unit: "millimeter", size: 10, build: "")
        let main = """
        <?xml version="1.0" encoding="UTF-8"?>
        <model unit="millimeter" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02" \
        xmlns:p="http://schemas.microsoft.com/3dmanufacturing/production/2015/06">
        <resources><object id="5" type="model"><components>
        <component p:path="/3D/Objects/part.model" objectid="1" transform="1 0 0 0 1 0 0 0 1 0 0 0"/>
        </components></object></resources>
        <build><item objectid="5" transform="1 0 0 0 1 0 0 0 1 100 100 5" printable="1"/></build>
        </model>
        """
        let file = deflatedZip([("_rels/.rels", Data(rels.utf8)), ("3D/3dmodel.model", Data(main.utf8)),
                                ("3D/Objects/part.model", Data(part.utf8))])
        let mesh = try MeshImport.parse(file, fileExtension: "3mf")
        XCTAssertEqual(mesh.triangleCount, 12)
        let b = bounds(mesh)
        XCTAssertEqual(b.min.x, 100, accuracy: 1e-9); XCTAssertEqual(b.max.z, 15, accuracy: 1e-9)
    }

    func test3MFWithoutModelIsRefused() {
        XCTAssertThrowsError(try MeshImport.parse(Zip.store([("readme.txt", Data("x".utf8))]), fileExtension: "3mf")) {
            XCTAssertEqual($0 as? MeshImportError, .unreadable)
        }
        let empty = "<?xml version=\"1.0\"?><model unit=\"millimeter\"><resources/><build/></model>"
        XCTAssertThrowsError(try MeshImport.parse(Zip.store([("3D/3dmodel.model", Data(empty.utf8))]), fileExtension: "3mf")) {
            XCTAssertEqual($0 as? MeshImportError, .empty)
        }
    }

    // MARK: - Mesh → solid

    func testCubeMeshBecomesAValidSolid() throws {
        let stl = try MeshImport.parseSTL(binarySTL(boxSoup()))
        let solid = try Kernel.solid(from: stl)
        XCTAssertTrue(solid.isClosed)
        XCTAssertEqual(solid.solidCount, 1)
        XCTAssertEqual(solid.triangleCount, 12)
        XCTAssertEqual(solid.faceCount, 6, "coplanar triangles should merge into six flat faces")
        let shape = try Kernel.shape(fromBREP: solid.brep)
        XCTAssertTrue(shape.isValidSolid)
        XCTAssertEqual(shape.solidCount, 1)
        XCTAssertEqual(shape.faceCount, 6)
        XCTAssertEqual(shape.edgeCount, 12)
        XCTAssertTrue(shape.faces.allSatisfy(\.isPlanar))
        XCTAssertEqual(shape.properties.volume, 1000, accuracy: 1e-6)
        XCTAssertEqual(shape.properties.area, 600, accuracy: 1e-6)
        // The top face points up: the body is not inside out.
        XCTAssertNotNil(shape.faces.first { $0.normal.z > 0.9 && abs($0.centroid.z - 10) < 1e-6 })
    }

    func testInsideOutMeshIsRepaired() throws {
        let shape = try Kernel.shape(fromBREP: Kernel.solid(from: boxSoup(reversed: true)).brep)
        XCTAssertTrue(shape.isValidSolid)
        XCTAssertEqual(shape.properties.volume, 1000, accuracy: 1e-6)
    }

    func testMixedWindingIsRepaired() throws {
        // Flip three of the twelve triangles.
        var mesh = boxSoup()
        for t in [1, 4, 9] { mesh.indices.swapAt(t * 3 + 1, t * 3 + 2) }
        let solid = try Kernel.solid(from: mesh)
        XCTAssertTrue(solid.isClosed)
        let shape = try Kernel.shape(fromBREP: solid.brep)
        XCTAssertTrue(shape.isValidSolid)
        XCTAssertEqual(shape.properties.volume, 1000, accuracy: 1e-6)
    }

    func testDuplicateAndZeroAreaTrianglesAreDropped() throws {
        var mesh = boxSoup()
        // the first triangle once more, and a triangle squashed to a line
        mesh.positions += Array(mesh.positions[0..<9])
        mesh.positions += [0, 0, 0, 5, 0, 0, 10, 0, 0]
        mesh.indices += (36..<42).map { UInt32($0) }
        let solid = try Kernel.solid(from: mesh)
        XCTAssertEqual(solid.triangleCount, 12)
        XCTAssertTrue(solid.isClosed)
        XCTAssertEqual(try Kernel.shape(fromBREP: solid.brep).properties.volume, 1000, accuracy: 1e-6)
    }

    func testTwoSeparateCubesBecomeTwoSolids() throws {
        let mesh = merged([boxSoup(), boxSoup(origin: SIMD3(30, 0, 0), size: SIMD3(5, 5, 5))])
        let solid = try Kernel.solid(from: mesh)
        XCTAssertEqual(solid.solidCount, 2)
        XCTAssertTrue(solid.isClosed)
        let shape = try Kernel.shape(fromBREP: solid.brep)
        XCTAssertEqual(shape.solids().count, 2)
        XCTAssertEqual(shape.properties.volume, 1125, accuracy: 1e-6)
    }

    func testCubeWithAHollowInside() throws {
        // The inner skin is wound like an outer one on purpose: nesting, not winding, decides.
        let mesh = merged([boxSoup(), boxSoup(origin: SIMD3(4, 4, 4), size: SIMD3(2, 2, 2))])
        let solid = try Kernel.solid(from: mesh)
        XCTAssertEqual(solid.solidCount, 1)
        XCTAssertTrue(solid.isClosed)
        let shape = try Kernel.shape(fromBREP: solid.brep)
        XCTAssertEqual(shape.properties.volume, 1000 - 8, accuracy: 1e-6)
    }

    func testOpenMeshStillImportsAndIsFlagged() throws {
        // A box without its lid.
        let solid = try Kernel.solid(from: boxSoup(skip: [2, 3]))
        XCTAssertFalse(solid.isClosed)
        XCTAssertEqual(solid.solidCount, 0)
        let shape = try Kernel.shape(fromBREP: solid.brep)
        XCTAssertEqual(shape.faceCount, 5)
        XCTAssertFalse(shape.isValidSolid)
        XCTAssertEqual(shape.properties.area, 500, accuracy: 1e-6)
        XCTAssertGreaterThan(shape.mesh().triangleCount, 0, "it must still show up in the viewport")
    }

    func testFloatNoiseStillGivesFlatFaces() throws {
        // A box at awkward coordinates, cut into many triangles and stored as 32-bit floats like an STL.
        let origin = SIMD3(123.456, -78.9, 0.123), size = SIMD3(37.7, 21.3, 9.1)
        var mesh = ImportedMesh()
        let n = 6
        func add(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) {
            for p in [a, b, c] {
                mesh.positions += [Double(Float(p.x)), Double(Float(p.y)), Double(Float(p.z))]
                mesh.indices.append(UInt32(mesh.indices.count))
            }
        }
        // Each side as an n × n grid: corner, u step, v step (u × v points outwards).
        let sides: [(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)] = [
            (SIMD3(0, 0, 0), SIMD3(0, 1, 0), SIMD3(1, 0, 0)), (SIMD3(0, 0, 1), SIMD3(1, 0, 0), SIMD3(0, 1, 0)),
            (SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 0, 1)), (SIMD3(0, 1, 0), SIMD3(0, 0, 1), SIMD3(1, 0, 0)),
            (SIMD3(0, 0, 0), SIMD3(0, 0, 1), SIMD3(0, 1, 0)), (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)),
        ]
        for (o, u, v) in sides {
            for i in 0..<n {
                for j in 0..<n {
                    func p(_ a: Int, _ b: Int) -> SIMD3<Double> {
                        origin + (o + u * (Double(a) / Double(n)) + v * (Double(b) / Double(n))) * size
                    }
                    add(p(i, j), p(i + 1, j), p(i + 1, j + 1))
                    add(p(i, j), p(i + 1, j + 1), p(i, j + 1))
                }
            }
        }
        let solid = try Kernel.solid(from: mesh)
        XCTAssertTrue(solid.isClosed)
        XCTAssertEqual(solid.faceCount, 6)
        let shape = try Kernel.shape(fromBREP: solid.brep)
        XCTAssertTrue(shape.isValidSolid)
        XCTAssertEqual(shape.properties.volume, size.x * size.y * size.z, accuracy: 0.01)
    }

    // MARK: - Editing an imported mesh

    func testImportedMeshCanBeDrilledCombinedAndSplit() throws {
        let body = try Kernel.shape(fromBREP: Kernel.solid(from: boxSoup(size: SIMD3(20, 20, 10))).brep)
        // a hole through the top
        let tool = try Kernel.holeTool(at: Vec3(10, 10, 10), direction: Vec3(0, 0, -1), diameter: 4, depth: 0)
        let drilled = try Kernel.boolean(body, tool, .cut)
        XCTAssertEqual(drilled.properties.volume, 20 * 20 * 10 - .pi * 4 * 10, accuracy: 1e-3)
        XCTAssertTrue(drilled.isValidSolid)
        // joined with another body
        let other = try Kernel.box(corner: Vec3(15, 5, 0), size: Vec3(10, 10, 10))
        let joined = try Kernel.boolean(body, other, .union)
        XCTAssertEqual(joined.properties.volume, 4000 + 500, accuracy: 1e-3)
        // split in two
        let plane = Plane(origin: Vec3(5, 0, 0), normal: Vec3(1, 0, 0), xDir: Vec3(0, 1, 0))
        let pieces = try Kernel.split(body, plane: plane).solids()
        XCTAssertEqual(pieces.count, 2)
        XCTAssertEqual(pieces.map(\.properties.volume).reduce(0, +), 4000, accuracy: 1e-3)
    }

    func testImportedMeshBuildsLikeASTEPImport() throws {
        let solid = try Kernel.solid(from: boxSoup())
        var d = Design()
        d.importedShapes["mesh"] = solid.brep
        d.features.append(Feature(name: d.nextName(for: .importBody),
                                  operation: .importBody(ImportFeature(shapeKey: "mesh", fileName: "cube.stl"))))
        let state = ModelBuilder().build(d)
        XCTAssertEqual(state.bodies.count, 1)
        XCTAssertTrue(state.statuses.values.allSatisfy { $0 == .ok })
        XCTAssertEqual(state.bodies[0].shape.properties.volume, 1000, accuracy: 1e-6)
        XCTAssertTrue(state.bodies[0].shape.isValidSolid)
    }
}
