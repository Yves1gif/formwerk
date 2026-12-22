import Compression
import Foundation

/// A triangle mesh read from a file, in millimetres. Vertices need not be shared between triangles;
/// the kernel welds them when it builds the body.
struct ImportedMesh: Sendable, Equatable {
    /// x, y, z per vertex.
    var positions: [Double] = []
    /// Three vertex numbers per triangle.
    var indices: [UInt32] = []

    var vertexCount: Int { positions.count / 3 }
    var triangleCount: Int { indices.count / 3 }
}

enum MeshImportError: LocalizedError, Equatable {
    /// Not an STL/3MF file, or damaged.
    case unreadable
    /// The file is fine but has no triangles in it.
    case empty
    /// More triangles than the app can turn into an editable body.
    case tooDetailed(limit: Int)
    /// A file type the importer doesn't know.
    case unsupported
    /// The kernel couldn't build anything from the triangles.
    case notABody

    var errorDescription: String? {
        switch self {
        case .unreadable:
            return String(localized: "This file can't be read. It may be damaged.")
        case .empty:
            return String(localized: "There is no 3D model in this file.")
        case .tooDetailed(let limit):
            return String(localized: "This model is too detailed to import (more than \(limit) triangles). Make it simpler in another app first.")
        case .unsupported:
            return String(localized: "Formwerk can't open this kind of file.")
        case .notABody:
            return String(localized: "This model couldn't be turned into a body.")
        }
    }
}

/// Reads STL (binary and text) and 3MF files into plain triangles.
enum MeshImport {
    /// The most triangles an import may have.
    ///
    /// Why 100 000: every triangle that can't be merged into a bigger flat face stays a face of the
    /// body, with its own edges. At this size a model with no flat areas at all (a figurine) still
    /// builds in seconds on an A12 iPad, needs roughly 150 MB while importing and about 50 MB in the
    /// saved design. Twice that already risks the app being closed for memory on older iPads, and
    /// cutting or combining such a body takes minutes. Functional parts are usually far below it.
    static let maxTriangles = 100_000

    static let fileExtensions = ["stl", "3mf"]

    static func canRead(_ url: URL) -> Bool {
        fileExtensions.contains(url.pathExtension.lowercased())
    }

    static func read(_ url: URL, maxTriangles: Int = MeshImport.maxTriangles) throws -> ImportedMesh {
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch { throw MeshImportError.unreadable }
        return try parse(data, fileExtension: url.pathExtension, maxTriangles: maxTriangles)
    }

    static func parse(_ data: Data, fileExtension: String, maxTriangles: Int = MeshImport.maxTriangles) throws -> ImportedMesh {
        // A zip is a 3MF whatever the file is called.
        if data.count >= 4, data.prefix(4).elementsEqual([0x50, 0x4B, 0x03, 0x04]) {
            return try parse3MF(data, maxTriangles: maxTriangles)
        }
        switch fileExtension.lowercased() {
        case "stl": return try parseSTL(data, maxTriangles: maxTriangles)
        case "3mf": throw MeshImportError.unreadable
        default: throw MeshImportError.unsupported
        }
    }

    // MARK: - STL

    /// STL has no units; millimetres are what slicers assume.
    static func parseSTL(_ data: Data, maxTriangles: Int = MeshImport.maxTriangles) throws -> ImportedMesh {
        let data = data.startIndex == 0 ? data : Data(data)
        // Binary: 80 bytes of header, a count, then 50 bytes per triangle. If the size fits, it is binary,
        // even when the header happens to start with "solid" (some exporters do that).
        var declared: Int?
        if data.count >= 84 {
            let n = Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self)) })
            declared = n
            if 84 + n * 50 == data.count {
                return try parseBinarySTL(data, count: n, maxTriangles: maxTriangles)
            }
        }
        if looksLikeTextSTL(data) {
            return try parseTextSTL(data, maxTriangles: maxTriangles)
        }
        // Binary with extra bytes at the end.
        if let n = declared, n > 0, 84 + n * 50 <= data.count {
            return try parseBinarySTL(data, count: n, maxTriangles: maxTriangles)
        }
        throw MeshImportError.unreadable
    }

    private static func parseBinarySTL(_ data: Data, count: Int, maxTriangles: Int) throws -> ImportedMesh {
        guard count > 0 else { throw MeshImportError.empty }
        guard count <= maxTriangles else { throw MeshImportError.tooDetailed(limit: maxTriangles) }
        var mesh = ImportedMesh()
        mesh.positions.reserveCapacity(count * 9)
        data.withUnsafeBytes { raw in
            var o = 84
            for _ in 0..<count {
                o += 12  // the stored normal: not needed, the kernel works it out from the corners
                for _ in 0..<9 {
                    let bits = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: o, as: UInt32.self))
                    mesh.positions.append(Double(Float(bitPattern: bits)))
                    o += 4
                }
                o += 2  // attribute bytes
            }
        }
        mesh.indices = (0..<UInt32(count * 3)).map { $0 }
        return mesh
    }

    private static func looksLikeTextSTL(_ data: Data) -> Bool {
        let head = String(decoding: data.prefix(4096), as: UTF8.self).lowercased()
        let trimmed = head.drop { $0 == "\u{FEFF}" || $0.isWhitespace }
        return trimmed.hasPrefix("solid") && (head.contains("facet") || head.contains("endsolid"))
    }

    /// Text STL: only the "vertex x y z" lines matter; every three of them are one triangle.
    private static func parseTextSTL(_ data: Data, maxTriangles: Int) throws -> ImportedMesh {
        var bytes = [UInt8](data)
        bytes.append(0)  // strtod needs an end
        var positions: [Double] = []
        try bytes.withUnsafeBufferPointer { buf in
            let base = UnsafeRawPointer(buf.baseAddress!).assumingMemoryBound(to: CChar.self)
            let end = buf.count - 1
            func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0 }
            let word: [UInt8] = Array("vertex".utf8)
            var i = 0
            while i < end {
                if isSpace(buf[i]) { i += 1; continue }
                var j = i
                while j < end, !isSpace(buf[j]) { j += 1 }
                var isVertex = j - i == word.count
                if isVertex {
                    for k in 0..<word.count where buf[i + k] | 0x20 != word[k] { isVertex = false; break }
                }
                if isVertex {
                    var p = base + j
                    for _ in 0..<3 {
                        var next: UnsafeMutablePointer<CChar>?
                        // strtod follows the C locale, which stays "C" (decimal point) unless the app
                        // calls setlocale, and Formwerk never does.
                        let v = strtod(p, &next)
                        guard let next, UnsafePointer(next) != p, v.isFinite else { throw MeshImportError.unreadable }
                        positions.append(v)
                        p = UnsafePointer(next)
                    }
                    j = max(j, base.distance(to: p))
                    if positions.count / 9 > maxTriangles { throw MeshImportError.tooDetailed(limit: maxTriangles) }
                }
                i = j
            }
        }
        positions.removeLast(positions.count % 9)
        guard !positions.isEmpty else { throw MeshImportError.empty }
        var mesh = ImportedMesh()
        mesh.positions = positions
        mesh.indices = (0..<UInt32(positions.count / 3)).map { $0 }
        return mesh
    }

    // MARK: - 3MF

    /// 3MF: a zip with one or more XML model files. Everything the build list places gets merged into
    /// one mesh, with the transforms applied and the lengths converted to millimetres.
    /// Files from Bambu Studio / MakerWorld keep the triangles in extra model files
    /// (`3D/Objects/…`) that the main file points to; those are followed too.
    static func parse3MF(_ data: Data, maxTriangles: Int = MeshImport.maxTriangles) throws -> ImportedMesh {
        let zip = try ZipReader(data)
        var loader = ThreeMFLoader(zip: zip, maxTriangles: maxTriangles)
        return try loader.load()
    }
}

// MARK: - 3MF model files

/// A 3MF transform: 12 numbers, three rows of the rotation/scale part, then the shift.
/// A point is a row vector: p' = p · M.
struct MeshTransform: Equatable {
    var m: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0]

    static let identity = MeshTransform()

    init() {}

    /// Parses the `transform` attribute. `unit` scales the shift to millimetres.
    init?(_ text: String?, unit: Double) {
        guard let text else { return }
        let parts = text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }).compactMap { Double($0) }
        guard parts.count == 12, parts.allSatisfy(\.isFinite) else { return nil }
        m = parts
        m[9] *= unit; m[10] *= unit; m[11] *= unit
    }

    func apply(_ x: Double, _ y: Double, _ z: Double) -> (Double, Double, Double) {
        (x * m[0] + y * m[3] + z * m[6] + m[9],
         x * m[1] + y * m[4] + z * m[7] + m[10],
         x * m[2] + y * m[5] + z * m[8] + m[11])
    }

    /// This transform first, then `outer`.
    func then(_ outer: MeshTransform) -> MeshTransform {
        var r = MeshTransform()
        let o = outer.m
        for row in 0..<4 {
            let a = m[row * 3], b = m[row * 3 + 1], c = m[row * 3 + 2]
            for col in 0..<3 {
                var v = a * o[col] + b * o[3 + col] + c * o[6 + col]
                if row == 3 { v += o[9 + col] }
                r.m[row * 3 + col] = v
            }
        }
        return r
    }

    var isIdentity: Bool { self == .identity }
}

private struct ThreeMFReference {
    var path: String?
    var objectID: String
    var transform: MeshTransform
}

private struct ThreeMFObject {
    var positions: [Double] = []
    var indices: [UInt32] = []
    var components: [ThreeMFReference] = []
    var skipped = false
}

private struct ThreeMFModel {
    var objects: [String: ThreeMFObject] = [:]
    var objectOrder: [String] = []
    var build: [ThreeMFReference] = []
}

private struct ThreeMFLoader {
    let zip: ZipReader
    let maxTriangles: Int
    private var models: [String: ThreeMFModel] = [:]
    private var mesh = ImportedMesh()
    /// Objects placed so far, parts of parts included.
    private var visits = 0

    init(zip: ZipReader, maxTriangles: Int) {
        self.zip = zip
        self.maxTriangles = maxTriangles
    }

    mutating func load() throws -> ImportedMesh {
        guard let rootPath = rootModelPath() else { throw MeshImportError.unreadable }
        let root = try model(at: rootPath)
        if !root.build.isEmpty {
            for item in root.build {
                try append(item.objectID, in: item.path ?? rootPath, transform: item.transform, depth: 0)
            }
        } else {
            // No build list (not allowed, but seen): take every object that isn't a part of another one.
            var used = Set<String>()
            for o in root.objects.values { for c in o.components where c.path == nil { used.insert(c.objectID) } }
            for id in root.objectOrder where !used.contains(id) {
                try append(id, in: rootPath, transform: .identity, depth: 0)
            }
        }
        guard mesh.triangleCount > 0 else { throw MeshImportError.empty }
        return mesh
    }

    /// The main model file: named by the package's relationships, normally `3D/3dmodel.model`.
    private func rootModelPath() -> String? {
        if (zip.uncompressedSize("_rels/.rels") ?? .max) <= 1 << 20, let rels = zip.file("_rels/.rels"), let target = RelsParser.modelTarget(in: rels), zip.has(target) {
            return target
        }
        if zip.has("3D/3dmodel.model") { return "3D/3dmodel.model" }
        return zip.names.filter { $0.lowercased().hasSuffix(".model") }.min { $0.count < $1.count }
    }

    private mutating func model(at path: String) throws -> ThreeMFModel {
        let key = ZipReader.normalize(path)
        if let m = models[key] { return m }
        // 64 MB of XML is far beyond the triangle limit; don't even unpack it.
        guard let size = zip.uncompressedSize(path) else { throw MeshImportError.unreadable }
        guard size <= 64 << 20 else { throw MeshImportError.tooDetailed(limit: maxTriangles) }
        guard let data = zip.file(path) else { throw MeshImportError.unreadable }
        let parser = ThreeMFModelParser(maxTriangles: maxTriangles)
        let m = try parser.parse(data)
        models[key] = m
        return m
    }

    private mutating func append(_ id: String, in path: String, transform: MeshTransform, depth: Int) throws {
        visits += 1
        guard depth < 16, visits < 20_000 else { throw MeshImportError.unreadable }  // nested parts can multiply
        let file = try model(at: path)
        guard let object = file.objects[id], !object.skipped else { return }
        if !object.indices.isEmpty {
            let count = object.indices.count / 3
            guard mesh.triangleCount + count <= maxTriangles else { throw MeshImportError.tooDetailed(limit: maxTriangles) }
            let base = UInt32(mesh.vertexCount)
            mesh.positions.reserveCapacity(mesh.positions.count + object.positions.count)
            if transform.isIdentity {
                mesh.positions.append(contentsOf: object.positions)
            } else {
                var i = 0
                while i + 2 < object.positions.count {
                    let p = transform.apply(object.positions[i], object.positions[i + 1], object.positions[i + 2])
                    mesh.positions.append(p.0); mesh.positions.append(p.1); mesh.positions.append(p.2)
                    i += 3
                }
            }
            mesh.indices.reserveCapacity(mesh.indices.count + object.indices.count)
            for index in object.indices { mesh.indices.append(base + index) }
        }
        for c in object.components {
            try append(c.objectID, in: c.path ?? path, transform: c.transform.then(transform), depth: depth + 1)
        }
    }
}

/// Finds the 3D model target in `_rels/.rels`.
private final class RelsParser: NSObject, XMLParserDelegate {
    private var target: String?

    static func modelTarget(in data: Data) -> String? {
        let d = RelsParser()
        let parser = XMLParser(data: data)
        parser.delegate = d
        parser.parse()
        return d.target
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        guard target == nil, elementName.hasSuffix("Relationship"),
              let type = attributeDict["Type"], type.hasSuffix("/3dmodel"),
              let t = attributeDict["Target"] else { return }
        target = t
    }
}

/// Reads one `.model` file: objects with their vertices and triangles, parts made of other objects,
/// and the build list.
private final class ThreeMFModelParser: NSObject, XMLParserDelegate {
    private let maxTriangles: Int
    private var model = ThreeMFModel()
    private var unit = 1.0
    private var currentID: String?
    private var current = ThreeMFObject()
    private var failure: MeshImportError?
    private var sawModel = false

    init(maxTriangles: Int) { self.maxTriangles = maxTriangles }

    func parse(_ data: Data) throws -> ThreeMFModel {
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true  // element names without their prefix
        parser.delegate = self
        let ok = parser.parse()
        if let failure { throw failure }
        guard ok, sawModel else { throw MeshImportError.unreadable }
        return model
    }

    private func fail(_ parser: XMLParser, _ error: MeshImportError) {
        if failure == nil { failure = error }
        parser.abortParsing()
    }

    /// Millimetres per unit of the file.
    private static func scale(forUnit unit: String?) -> Double? {
        switch (unit ?? "millimeter").lowercased() {
        case "micron": return 0.001
        case "millimeter": return 1
        case "centimeter": return 10
        case "inch": return 25.4
        case "foot": return 304.8
        case "meter": return 1000
        default: return nil
        }
    }

    /// Attributes keep their prefix ("p:path"), whatever prefix the file chose.
    private static func attribute(_ name: String, in attributes: [String: String]) -> String? {
        if let v = attributes[name] { return v }
        return attributes.first { $0.key.hasSuffix(":" + name) }?.value
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes a: [String: String] = [:]) {
        switch elementName {
        case "vertex":
            guard currentID != nil else { return }
            guard let x = a["x"].flatMap({ Double($0) }), let y = a["y"].flatMap({ Double($0) }), let z = a["z"].flatMap({ Double($0) }),
                  x.isFinite, y.isFinite, z.isFinite else { return fail(parser, .unreadable) }
            current.positions.append(x * unit); current.positions.append(y * unit); current.positions.append(z * unit)
        case "triangle":
            guard currentID != nil else { return }
            guard let v1 = a["v1"].flatMap({ UInt32($0) }), let v2 = a["v2"].flatMap({ UInt32($0) }),
                  let v3 = a["v3"].flatMap({ UInt32($0) }) else { return fail(parser, .unreadable) }
            current.indices.append(v1); current.indices.append(v2); current.indices.append(v3)
            if current.indices.count / 3 > maxTriangles { fail(parser, .tooDetailed(limit: maxTriangles)) }
        case "model":
            sawModel = true
            guard let s = Self.scale(forUnit: a["unit"]) else { return fail(parser, .unreadable) }
            unit = s
        case "object":
            guard let id = a["id"] else { return fail(parser, .unreadable) }
            currentID = id
            current = ThreeMFObject()
            // Support structures and "other" helpers are not part of the model.
            let type = (a["type"] ?? "model").lowercased()
            current.skipped = type == "support" || type == "other"
        case "component":
            guard currentID != nil, let id = a["objectid"] else { return }
            guard let t = MeshTransform(a["transform"], unit: unit) else { return fail(parser, .unreadable) }
            current.components.append(ThreeMFReference(path: Self.attribute("path", in: a), objectID: id, transform: t))
        case "item":
            guard let id = a["objectid"] else { return }
            if a["printable"] == "0" { return }
            guard let t = MeshTransform(a["transform"], unit: unit) else { return fail(parser, .unreadable) }
            model.build.append(ThreeMFReference(path: Self.attribute("path", in: a), objectID: id, transform: t))
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard elementName == "object", let id = currentID else { return }
        // Triangles that point at vertices that don't exist make the file unusable.
        let count = UInt32(current.positions.count / 3)
        if current.indices.contains(where: { $0 >= count }) { return fail(parser, .unreadable) }
        if model.objects[id] == nil { model.objectOrder.append(id) }
        model.objects[id] = current
        currentID = nil
        current = ThreeMFObject()
    }
}

// MARK: - Zip reading

/// A small zip reader: file list from the central directory, stored and deflated files.
/// (`Zip` in Exporters.swift only writes.) No Zip64, no encryption: 3MF files don't need them.
struct ZipReader {
    private struct Entry {
        let name: String
        let method: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localOffset: Int
    }

    private let data: Data
    private var entries: [String: Entry] = [:]
    /// File names as they are written in the archive.
    private(set) var names: [String] = []

    init(_ source: Data) throws {
        data = source.startIndex == 0 ? source : Data(source)
        let n = data.count
        guard n >= 22 else { throw MeshImportError.unreadable }
        // The end record sits at the very end, before an optional comment of up to 65 535 bytes.
        var eocd = -1
        var i = n - 22
        let stop = max(0, n - 22 - 65_535)
        while i >= stop {
            if u32(i) == 0x0605_4b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw MeshImportError.unreadable }
        let total = Int(u16(eocd + 10))
        let cdSize = Int(u32(eocd + 12)), cdOffset = Int(u32(eocd + 16))
        guard total != 0xFFFF, cdOffset != 0xFFFF_FFFF, cdOffset + cdSize <= n else { throw MeshImportError.unreadable }
        var o = cdOffset
        for _ in 0..<total {
            guard o + 46 <= n, u32(o) == 0x0201_4b50 else { throw MeshImportError.unreadable }
            let flags = u16(o + 8), method = u16(o + 10)
            let compressed = Int(u32(o + 20)), uncompressed = Int(u32(o + 24))
            let nameLength = Int(u16(o + 28)), extraLength = Int(u16(o + 30)), commentLength = Int(u16(o + 32))
            let local = Int(u32(o + 42))
            guard o + 46 + nameLength <= n else { throw MeshImportError.unreadable }
            let name = String(decoding: data[(o + 46)..<(o + 46 + nameLength)], as: UTF8.self)
            o += 46 + nameLength + extraLength + commentLength
            // Encrypted or Zip64 entries can't be read; they are simply left out.
            if flags & 1 != 0 || compressed == 0xFFFF_FFFF || uncompressed == 0xFFFF_FFFF || local == 0xFFFF_FFFF { continue }
            names.append(name)
            entries[Self.normalize(name)] = Entry(name: name, method: method, compressedSize: compressed,
                                                  uncompressedSize: uncompressed, localOffset: local)
        }
    }

    /// Names are compared without a leading slash and without caring about upper/lower case.
    static func normalize(_ path: String) -> String {
        var p = path.replacingOccurrences(of: "\\", with: "/")
        while p.hasPrefix("/") { p.removeFirst() }
        return p.lowercased()
    }

    func has(_ path: String) -> Bool { entries[Self.normalize(path)] != nil }

    func uncompressedSize(_ path: String) -> Int? { entries[Self.normalize(path)]?.uncompressedSize }

    /// The unpacked contents of a file, or nil when it is missing or damaged.
    func file(_ path: String) -> Data? {
        guard let e = entries[Self.normalize(path)] else { return nil }
        let n = data.count
        guard e.localOffset + 30 <= n, u32(e.localOffset) == 0x0403_4b50 else { return nil }
        let start = e.localOffset + 30 + Int(u16(e.localOffset + 26)) + Int(u16(e.localOffset + 28))
        guard start + e.compressedSize <= n else { return nil }
        let body = data.subdata(in: start..<(start + e.compressedSize))
        switch e.method {
        case 0:
            return body.count == e.uncompressedSize ? body : nil
        case 8:
            return Self.inflate(body, size: e.uncompressedSize)
        default:
            return nil
        }
    }

    /// Raw DEFLATE, which is what Apple's `COMPRESSION_ZLIB` reads.
    private static func inflate(_ source: Data, size: Int) -> Data? {
        guard size > 0 else { return Data() }
        guard !source.isEmpty, size <= 1 << 30 else { return nil }
        var out = Data(count: size)
        let written = out.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
            source.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                      let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(d, size, s, source.count, nil, COMPRESSION_ZLIB)
            }
        }
        return written == size ? out : nil
    }

    private func u16(_ offset: Int) -> UInt16 {
        data.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) }
    }

    private func u32(_ offset: Int) -> UInt32 {
        data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }
}
