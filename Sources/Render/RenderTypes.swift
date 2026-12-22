import Foundation
import simd

// Memory layouts shared with Shaders.metal.

struct GPUUniforms {
    var viewProj: simd_float4x4
    var cameraPos: SIMD4<Float>
    var viewDir: SIMD4<Float>
    /// The camera's screen-right and screen-up axes in world space (the light rig follows the camera).
    var cameraRight: SIMD4<Float>
    var cameraUp: SIMD4<Float>
    var clipPlane: SIMD4<Float>
    var viewport: SIMD2<Float>
    var clipOn: Float
    var pixelScale: Float
    /// x: 1 = render look (0 = working look), y: how bright the studio is, z: ground height,
    /// w: height over which bodies get a little darker towards the ground.
    var look: SIMD4<Float> = SIMD4(0, 1, 0, 1)
    /// Backdrop gradient, top: rgb, w = 1 draws a checkerboard instead ("transparent" on screen).
    var bgTop: SIMD4<Float> = .zero
    /// Backdrop gradient, bottom: rgb, w = strength of the soft bright spot behind the model.
    var bgBottom: SIMD4<Float> = .zero
    /// World → key light's shadow map (xy 0…1, z = depth from the light).
    var keyProj = matrix_identity_float4x4
    /// World → floor map: the bodies seen from below (xy 0…1, z = height above the ground, 0…1).
    var floorProj = matrix_identity_float4x4
    /// xyz: direction towards the key light, w: how much of its light a shadow takes (0 = no shadow map).
    var keyLight = SIMD4<Float>(0, 0, 1, 0)
    /// x: world size of the key map (mm), y: its texel (0…1), z: height the floor map covers (mm), w: unused.
    var shadowInfo = SIMD4<Float>(1, 1, 1, 0)
}

struct GPUMeshVertex {
    var px, py, pz: Float
    var nx, ny, nz: Float
    var face: UInt32
}

struct GPUBodyUniforms {
    var color: SIMD4<Float>
    var hoverColor: SIMD4<Float>
    var selectColor: SIMD4<Float>
    var pickBase: UInt32
    var alpha: Float
    var pad: SIMD2<Float> = .zero
    /// Render look: roughness, metallic, clearcoat, sheen.
    var material = SIMD4<Float>(0.62, 0, 0, 0)
    /// x: shader variant (0 plain, 1 wood grain, 2 clear), y: unused,
    /// z, w: sharpness and strength of the working look's highlight.
    var extra = SIMD4<Float>(0, 0, 48, 0.16)
}

struct GPULineSegment {
    var ax, ay, az: Float
    var bx, by, bz: Float
    var r, g, b, a: Float
    var width: Float
    var pick: UInt32

    init(_ p: SIMD3<Float>, _ q: SIMD3<Float>, color: SIMD4<Float>, width: Float, pick: UInt32 = 0) {
        ax = p.x; ay = p.y; az = p.z
        bx = q.x; by = q.y; bz = q.z
        r = color.x; g = color.y; b = color.z; a = color.w
        self.width = width
        self.pick = pick
    }
}

/// Grid fade: lines thin out towards the edge of the grid and where the plane turns edge-on (horizon).
struct GPUGridUniforms {
    /// xyz = the point the camera orbits, projected on the grid plane; w = radius where the grid is gone.
    var center: SIMD4<Float>
    /// xyz = grid plane normal.
    var normal: SIMD4<Float>
}

/// The patch of ground that receives shadows.
struct GPUFloor {
    /// minX, minY, maxX, maxY of the patch.
    var rect: SIMD4<Float>
    /// x = ground height, y = reach of the contact shadow (mm), z = its darkness, w = darkness of the cast shadow.
    var params: SIMD4<Float>
}

struct GPUPointSprite {
    var x, y, z: Float
    var r, g, b, a: Float
    var size: Float
    var pick: UInt32

    init(_ p: SIMD3<Float>, color: SIMD4<Float>, size: Float, pick: UInt32 = 0) {
        x = p.x; y = p.y; z = p.z
        r = color.x; g = color.y; b = color.z; a = color.w
        self.size = size
        self.pick = pick
    }
}

/// What the renderer draws. Built by the editor; cheap to rebuild when only states change.
struct RenderScene {
    struct Body {
        /// Changes whenever the mesh changes (the renderer caches GPU buffers by it).
        var meshKey: String
        var mesh: TriangleMesh
        var faceCount: Int
        var color: SIMD4<Float>
        var alpha: Float = 1
        /// Per face (index 0 unused): 0 normal, 1 hover, 2 selected, 3 overhang, 4 thin.
        var faceStates: [UInt8]
        /// Edge index → 0 normal, 1 hover, 2 selected.
        var edgeStates: [Int32: UInt8]
        var pickable = true
        /// What the body is made of (render look; the working look only adapts its highlight). nil = none chosen.
        var material: RenderMaterial? = nil
    }

    var bodies: [Body] = []
    /// Extra lines (sketch, grid, axes, gizmos).
    var lines: [GPULineSegment] = []
    /// Lines drawn on top of everything (the active sketch).
    var overlayLines: [GPULineSegment] = []
    var overlayPoints: [GPUPointSprite] = []
    /// Translucent fills (sketch regions): triangles + colour.
    var fills: [(triangles: [SIMD3<Float>], color: SIMD4<Float>)] = []
    var clipPlane: SIMD4<Float>? = nil
    var showGrid = true
    var gridPlane: Plane = .xy
    /// Soft shadows of the opaque bodies, on each other and on the ground (z = 0, or lower if a body reaches below).
    var showShadows = true
    /// False while sketching, using a tool or checking for print: the view then keeps the working look
    /// (edges, grid, highlights) even if the render look is switched on.
    var allowsRenderLook = true
    var edgeColor = SIMD4<Float>(0.19, 0.21, 0.275, 1)
    /// Werk Blue for "you could pick this", Signal Orange for "picked" (design system).
    var hoverColor = SIMD4<Float>(0.12, 0.37, 0.84, 1)
    var selectColor = SIMD4<Float>(1.0, 0.54, 0.165, 1)
}

/// What a tap or hover hit in the 3D view.
enum PickHit: Equatable {
    case face(body: Int, face: Int)
    case edge(body: Int, edge: Int)
}

enum PickCode {
    static let edgeFlag: UInt32 = 1 << 19
    static func face(body: Int, face: Int) -> UInt32 { UInt32(body + 1) << 20 | UInt32(face) }
    static func edge(body: Int, edge: Int) -> UInt32 { UInt32(body + 1) << 20 | edgeFlag | UInt32(edge) }
    static func decode(_ v: UInt32) -> PickHit? {
        guard v != 0 else { return nil }
        let body = Int(v >> 20) - 1
        guard body >= 0 else { return nil }
        let index = Int(v & 0x7FFFF)
        return v & edgeFlag != 0 ? .edge(body: body, edge: index) : .face(body: body, face: index)
    }
}

enum Palette {
    /// Body colours: calm, distinct, readable in light and dark mode.
    static let bodies: [SIMD4<Float>] = [
        SIMD4(0.80, 0.825, 0.87, 1),  // aluminium
        SIMD4(0.36, 0.62, 0.90, 1),  // blue
        SIMD4(0.95, 0.60, 0.25, 1),  // orange
        SIMD4(0.40, 0.76, 0.52, 1),  // green
        SIMD4(0.88, 0.42, 0.48, 1),  // red
        SIMD4(0.66, 0.52, 0.88, 1),  // violet
        SIMD4(0.93, 0.80, 0.30, 1),  // yellow
        SIMD4(0.30, 0.30, 0.33, 1),  // graphite
    ]
}
