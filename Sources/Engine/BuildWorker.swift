import Foundation
import simd

/// A body after a rebuild, with everything the UI needs precomputed off the main thread.
struct BuiltBody: Identifiable {
    let id: String
    let shape: Shape
    let mesh: TriangleMesh
    let meshKey: String
    let props: ShapeProperties
    let faces: [FaceInfo]
    let edges: [EdgeInfo]
    /// edge index → indices of its neighbouring faces
    let edgeFaces: [Int: [Int]]
    let isValid: Bool

    func face(_ i: Int) -> FaceInfo? {
        i >= 1 && i <= faces.count && faces[i - 1].index == i ? faces[i - 1] : faces.first { $0.index == i }
    }
    func edge(_ i: Int) -> EdgeInfo? {
        i >= 1 && i <= edges.count && edges[i - 1].index == i ? edges[i - 1] : edges.first { $0.index == i }
    }

    func faceRef(_ i: Int) -> FaceRef? { face(i).map { FaceRef(body: id, info: $0) } }

    func edgeRef(_ i: Int) -> EdgeRef? {
        guard let e = edge(i) else { return nil }
        let n = (edgeFaces[i] ?? []).compactMap { face($0) }
        return EdgeRef(body: id, kind: e.kind.rawValue, midpoint: e.midpoint, start: e.start, end: e.end,
                       length: e.length, radius: e.radius, faceKinds: n.map { $0.kind.rawValue }, faceNormals: n.map(\.normal))
    }
}

struct BuiltSketch {
    let plane: Plane
    let regions: [SketchRegion]
    let regionTriangles: [[SIMD3<Float>]]
}

struct BuildOutput {
    var bodies: [BuiltBody] = []
    var statuses: [UUID: ModelBuilder.Status] = [:]
    var sketches: [UUID: BuiltSketch] = [:]

    func body(_ id: String) -> BuiltBody? { bodies.first { $0.id == id } }
    var bounds: Box3 {
        var b = Box3.empty
        for body in bodies { b.add(body.props.bounds) }
        return b
    }
}

/// Runs every kernel call on one serial queue: rebuilds, tessellation, measuring, exporting.
/// OCCT may change a shape's cached triangulation while meshing, so nothing else may touch shapes concurrently.
///
/// Rebuilds are "latest wins": while one runs, newer requests replace each other instead of queueing up,
/// and a build that has been superseded stops before meshing its remaining bodies. Only the newest
/// request's completion is called; superseded ones are dropped (the editor ignores stale results anyway).
/// Nothing here ever runs on the main thread.
final class BuildWorker: @unchecked Sendable {
    /// One queue for all open designs: with two windows, OCCT (its STEP code has global state) must not run twice at once.
    private static let sharedQueue = DispatchQueue(label: "com.yvesf.formwerk.build", qos: .userInitiated)
    let queue = BuildWorker.sharedQueue
    private let builder = ModelBuilder()
    private var bodyCache: [ObjectIdentifier: (shape: Shape, body: BuiltBody)] = [:]
    private var sketchCache: [UUID: (plane: Plane, regions: [SketchRegion], built: BuiltSketch)] = [:]
    private var meshSerial = 0

    private struct BuildRequest {
        let design: Design
        let end: Int?
        let completion: @MainActor (BuildOutput) -> Void
    }
    private struct RegionRequest {
        let regions: [SketchRegion]
        let plane: Plane
        let completion: @MainActor ([[SIMD3<Float>]]) -> Void
    }

    /// Guards the request slots below (written from the main thread, read on the queue).
    private let lock = NSLock()
    private var pendingBuild: BuildRequest?
    private var buildScheduled = false
    /// Bumps with every build request; a running build compares it to see whether it is still wanted.
    private var buildSerial = 0
    private var pendingRegions: RegionRequest?
    private var regionsScheduled = false

    /// Builds on the queue and calls back on the main thread. A newer call supersedes this one.
    func build(_ design: Design, end: Int?, completion: @escaping @MainActor (BuildOutput) -> Void) {
        lock.lock()
        pendingBuild = BuildRequest(design: design, end: end, completion: completion)
        buildSerial &+= 1
        let schedule = !buildScheduled
        buildScheduled = true
        lock.unlock()
        if schedule { queue.async { self.runPendingBuild() } }
    }

    /// Runs the newest build request. One request per queue block, so exports and measurements
    /// queued in between don't wait behind a whole drag's worth of rebuilds.
    private func runPendingBuild() {
        lock.lock()
        let request = pendingBuild
        pendingBuild = nil
        let serial = buildSerial
        lock.unlock()

        if let request, let out = buildNow(request.design, end: request.end, serial: serial) {
            let completion = request.completion
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(out) } }
        }

        lock.lock()
        let more = pendingBuild != nil
        if !more { buildScheduled = false }
        lock.unlock()
        if more { queue.async { self.runPendingBuild() } }
    }

    private func isSuperseded(_ serial: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return buildSerial != serial
    }

    /// Runs any kernel work on the queue and returns the result on the main thread.
    func run<T>(_ work: @escaping () -> T, completion: @escaping @MainActor (T) -> Void) {
        queue.async {
            let r = work()
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(r) } }
        }
    }

    /// Nil when a newer request arrived while meshing (the work done so far stays cached).
    private func buildNow(_ design: Design, end: Int?, serial: Int) -> BuildOutput? {
        let state = builder.build(design, upTo: end)
        var out = BuildOutput()
        out.statuses = state.statuses
        var keep: [ObjectIdentifier: (shape: Shape, body: BuiltBody)] = [:]
        for b in state.bodies {
            let key = ObjectIdentifier(b.shape)
            if let cached = bodyCache[key], cached.body.id == b.id {
                out.bodies.append(cached.body)
                keep[key] = cached
                continue
            }
            // Meshing is the slow part: don't mesh for a design nobody waits for any more.
            if isSuperseded(serial) {
                // Keep both old and new entries; the next complete build trims the cache.
                bodyCache.merge(keep) { _, new in new }
                return nil
            }
            let built = describe(b)
            out.bodies.append(built)
            keep[key] = (b.shape, built)
        }
        bodyCache = keep

        var sketches: [UUID: BuiltSketch] = [:]
        for (id, info) in state.sketches {
            if let c = sketchCache[id], c.plane == info.plane, c.regions == info.regions {
                sketches[id] = c.built
                continue
            }
            let built = BuiltSketch(plane: info.plane, regions: info.regions,
                                    regionTriangles: info.regions.map { Self.triangles(of: $0, on: info.plane) })
            sketches[id] = built
            sketchCache[id] = (info.plane, info.regions, built)
        }
        out.sketches = sketches
        // Forget sketches that no longer exist in the design.
        sketchCache = sketchCache.filter { sketches[$0.key] != nil }
        return out
    }

    private func describe(_ b: ModelBuilder.Body) -> BuiltBody {
        let props = b.shape.properties
        let size = max(props.bounds.diagonal, 1)
        let faces = b.shape.faces
        // Round edges must look round, also close up. Very detailed (mostly imported) bodies stay a little coarser.
        let angular = faces.count < 200 ? 0.12 : faces.count < 800 ? 0.2 : 0.3
        var mesh = b.shape.mesh(linear: min(max(size * 0.0004, 0.004), 0.12), angular: angular)
        let edges = b.shape.edges
        var edgeFaces: [Int: [Int]] = [:]
        for e in edges { edgeFaces[e.index] = b.shape.facesOfEdge(e.index) }
        mesh.edgeLook = Self.edgeLook(mesh, faces: faces, edges: edges, edgeFaces: edgeFaces, size: size)
        meshSerial += 1
        return BuiltBody(id: b.id, shape: b.shape, mesh: mesh, meshKey: "\(b.id)#\(meshSerial)", props: props,
                         faces: faces, edges: edges, edgeFaces: edgeFaces, isValid: b.shape.isValidSolid)
    }

    /// Tells real corners from places where the surface just runs on, by comparing the surface normals
    /// of the two faces at an end of each edge (only the ends are sure to be corners of both meshes).
    static func edgeLook(_ mesh: TriangleMesh, faces: [FaceInfo], edges: [EdgeInfo], edgeFaces: [Int: [Int]], size: Double) -> [Int32: TriangleMesh.EdgeLook] {
        /// A point rounded to a hundredth of a millimetre.
        struct Spot: Hashable {
            let x, y, z: Int32
            init(_ p: SIMD3<Float>) {
                let q = simd_clamp(p * 100, SIMD3(repeating: -2e9), SIMD3(repeating: 2e9)).rounded(.toNearestOrAwayFromZero)
                x = Int32(q.x); y = Int32(q.y); z = Int32(q.z)
            }
        }
        var wanted: [Int32: [Spot]] = [:]
        for (edge, points) in mesh.edgePolylines where points.count > 1 && wanted[edge] == nil {
            wanted[edge] = [Spot(points[0]), Spot(points[points.count - 1])]
        }
        let spots = Set(wanted.values.joined())
        var normals: [Spot: [(face: Int32, normal: SIMD3<Float>)]] = [:]
        for i in mesh.positions.indices {
            let s = Spot(mesh.positions[i])
            if spots.contains(s) { normals[s, default: []].append((mesh.vertexFaces[i], mesh.normals[i])) }
        }
        func info(_ i: Int) -> FaceInfo? { i >= 1 && i <= faces.count ? faces[i - 1] : nil }
        var out: [Int32: TriangleMesh.EdgeLook] = [:]
        for e in edges {
            guard let ends = wanted[Int32(e.index)] else { continue }
            let pair = edgeFaces[e.index] ?? []
            if pair.count == 1 {
                // The seam of a full cylinder: the same face on both sides.
                if let f = info(pair[0]), !f.isPlanar { out[Int32(e.index)] = .smooth }
                continue
            }
            guard pair.count == 2, let a = info(pair[0]), let b = info(pair[1]) else { continue }
            var cosine: Float?
            for spot in ends {
                guard let around = normals[spot], let na = around.first(where: { $0.face == Int32(pair[0]) })?.normal,
                      let nb = around.first(where: { $0.face == Int32(pair[1]) })?.normal else { continue }
                // The sharper end decides: a crease that fades out is still a crease.
                cosine = min(cosine ?? 1, simd_dot(simd_normalize(na), simd_normalize(nb)))
            }
            guard let cosine else { continue }
            if a.isPlanar && b.isPlanar {
                let strip = max(a.area, b.area) / max(e.length, 1e-6)
                if cosine > 0.966 && strip < size * 0.03 { out[Int32(e.index)] = .facet }        // 15°
            } else if cosine > 0.985 {                                                            // 10°
                out[Int32(e.index)] = .smooth
            }
        }
        return out
    }

    /// Triangles of a sketch region for drawing (lets the kernel triangulate holes and arcs).
    static func triangles(of region: SketchRegion, on plane: Plane) -> [SIMD3<Float>] {
        guard let face = try? Kernel.face(on: plane, loops: region.loops) else { return [] }
        let m = face.mesh(linear: 0.05, angular: 0.25)
        var tris: [SIMD3<Float>] = []
        tris.reserveCapacity(m.indices.count)
        for i in m.indices { tris.append(m.positions[Int(i)]) }
        return tris
    }

    /// Fills for a sketch that is being edited (computed on the queue, regions may change at any time).
    /// Latest wins: a newer call replaces one that hasn't started yet (its completion is dropped).
    func regionTriangles(_ regions: [SketchRegion], plane: Plane, completion: @escaping @MainActor ([[SIMD3<Float>]]) -> Void) {
        lock.lock()
        pendingRegions = RegionRequest(regions: regions, plane: plane, completion: completion)
        let schedule = !regionsScheduled
        regionsScheduled = true
        lock.unlock()
        if schedule { queue.async { self.runPendingRegions() } }
    }

    private func runPendingRegions() {
        lock.lock()
        let request = pendingRegions
        pendingRegions = nil
        lock.unlock()
        if let request {
            let fills = request.regions.map { Self.triangles(of: $0, on: request.plane) }
            let completion = request.completion
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(fills) } }
        }
        lock.lock()
        let more = pendingRegions != nil
        if !more { regionsScheduled = false }
        lock.unlock()
        if more { queue.async { self.runPendingRegions() } }
    }
}
