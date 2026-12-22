import CoreGraphics
import Foundation
import simd

/// Orbit camera around a target point. Z is up (as in 3D printing).
struct Camera: Equatable {
    var target: Vec3 = Vec3(0, 0, 0)
    var distance: Double = 180
    /// Rotation around Z (radians), 0 = looking from +X.
    var yaw: Double = -.pi / 3
    /// Height angle (radians), positive = looking down from above.
    var pitch: Double = 0.55
    var fovY: Double = 35 * .pi / 180
    var orthographic = false

    static let maxPitch = 89.5 * Double.pi / 180

    var direction: Vec3 { Vec3(cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch)) }
    var eye: Vec3 { target + direction * distance }
    var forward: Vec3 { -direction }
    var right: Vec3 {
        let r = forward.cross(Vec3(0, 0, 1))
        return r.length < 1e-9 ? Vec3(1, 0, 0) : r.normalized
    }
    var up: Vec3 { right.cross(forward).normalized }

    var viewMatrix: simd_double4x4 {
        let f = forward, r = right, u = up, e = eye
        return simd_double4x4(rows: [
            SIMD4(r.x, r.y, r.z, -r.dot(e)),
            SIMD4(u.x, u.y, u.z, -u.dot(e)),
            SIMD4(-f.x, -f.y, -f.z, f.dot(e)),
            SIMD4(0, 0, 0, 1),
        ])
    }

    func projectionMatrix(aspect: Double) -> simd_double4x4 {
        let near = max(distance * 0.02, 0.05), far = distance * 30 + 1000
        if orthographic {
            // Without perspective the eye has no real place: parts behind it must stay visible when zoomed in.
            let near = -far
            let h = distance * tan(fovY / 2), w = h * aspect
            return simd_double4x4(rows: [
                SIMD4(1 / w, 0, 0, 0),
                SIMD4(0, 1 / h, 0, 0),
                SIMD4(0, 0, -1 / (far - near), -near / (far - near)),
                SIMD4(0, 0, 0, 1),
            ])
        }
        let y = 1 / tan(fovY / 2), x = y / aspect
        // Metal clip space: z in [0, 1]
        return simd_double4x4(rows: [
            SIMD4(x, 0, 0, 0),
            SIMD4(0, y, 0, 0),
            SIMD4(0, 0, far / (near - far), near * far / (near - far)),
            SIMD4(0, 0, -1, 0),
        ])
    }

    func viewProjection(size: CGSize) -> simd_double4x4 {
        projectionMatrix(aspect: Double(max(size.width, 1) / max(size.height, 1))) * viewMatrix
    }

    /// Screen point (points, origin top-left) for a world position.
    func project(_ p: Vec3, size: CGSize) -> CGPoint? {
        let c = viewProjection(size: size) * SIMD4(p.x, p.y, p.z, 1)
        if c.w <= 1e-9 { return nil }
        let ndc = SIMD2(c.x / c.w, c.y / c.w)
        return CGPoint(x: (ndc.x + 1) / 2 * size.width, y: (1 - ndc.y) / 2 * size.height)
    }

    /// The ray from the eye through a screen point.
    func ray(at point: CGPoint, size: CGSize) -> (origin: Vec3, direction: Vec3) {
        let nx = Double(point.x / max(size.width, 1)) * 2 - 1
        let ny = 1 - Double(point.y / max(size.height, 1)) * 2
        let aspect = Double(size.width / max(size.height, 1))
        let h = tan(fovY / 2), w = h * aspect
        if orthographic {
            // Start as far back as the projection reaches, so nothing in front of the eye is missed.
            let o = eye - forward * (distance * 30 + 1000) + right * (nx * w * distance) + up * (ny * h * distance)
            return (o, forward)
        }
        let d = (forward + right * (nx * w) + up * (ny * h)).normalized
        return (eye, d)
    }

    /// World units per screen point at the target's depth.
    func unitsPerPoint(size: CGSize) -> Double {
        2 * distance * tan(fovY / 2) / Double(max(size.height, 1))
    }

    mutating func orbit(dx: Double, dy: Double) {
        yaw -= dx * 0.008
        pitch = min(max(pitch + dy * 0.008, -Camera.maxPitch), Camera.maxPitch)
    }

    mutating func pan(dx: Double, dy: Double, size: CGSize) {
        let s = unitsPerPoint(size: size)
        target += right * (-dx * s) + up * (dy * s)
    }

    /// Zooms by `factor` (< 1 = closer) towards the point under the cursor.
    mutating func zoom(factor: Double, at point: CGPoint?, size: CGSize) {
        guard factor.isFinite, factor > 0 else { return }
        // Clamp the distance first and move the target only by the zoom that really happens,
        // so zooming against the near/far limit doesn't keep sliding the view sideways.
        let wanted = min(max(factor, 0.2), 5)
        let newDistance = min(max(distance * wanted, 1), 20000)
        let f = newDistance / distance
        guard abs(f - 1) > 1e-12 else { return }
        if let point {
            let (o, d) = ray(at: point, size: size)
            let plane = Plane(origin: target, normal: forward, xDir: right)
            if let t = plane.intersect(rayOrigin: o, rayDir: d) {
                let hit = o + d * t
                target += (hit - target) * (1 - f)
            }
        }
        distance = newDistance
    }

    /// Frames a bounding box.
    /// `aspect` = width / height of the view; narrow (portrait phone) views need to back off further.
    mutating func fit(_ box: Box3, aspect: Double = 1.5) {
        guard !box.isEmpty else { return }
        target = box.center
        let fitHeight = max(box.diagonal, 10) / (2 * tan(fovY / 2))
        distance = fitHeight / min(max(aspect, 0.2), 1) * 1.25
    }

    /// Frames a bounding box in the part of the view that no panel covers.
    /// `free`: that part (points, origin top-left); the box fills it up to `fill`, seen from the current direction.
    mutating func fit(_ box: Box3, size: CGSize, free: CGRect, fill: Double = 0.84) {
        guard !box.isEmpty, size.width > 1, size.height > 1, free.width > 1, free.height > 1 else { return }
        target = box.center
        let smallest = 10 / (2 * tan(fovY / 2))   // tiny parts keep some air around them
        distance = max(box.diagonal, 10) / (2 * tan(fovY / 2)) * 3
        let corners = (0..<8).map { k in
            Vec3(k & 1 == 0 ? box.min.x : box.max.x, k & 2 == 0 ? box.min.y : box.max.y, k & 4 == 0 ? box.min.z : box.max.z)
        }
        // Perspective makes near corners bigger, so approach the right distance in a few steps.
        for _ in 0..<8 {
            let p = corners.compactMap { project($0, size: size) }
            guard p.count == 8 else { return fit(box, aspect: Double(size.width / size.height)) }
            let x0 = p.map(\.x).min()!, x1 = p.map(\.x).max()!, y0 = p.map(\.y).min()!, y1 = p.map(\.y).max()!
            pan(dx: Double(free.midX - (x0 + x1) / 2), dy: Double(free.midY - (y0 + y1) / 2), size: size)
            let scale = max(Double((x1 - x0) / free.width), Double((y1 - y0) / free.height)) / fill
            distance = min(max(distance * scale, smallest), 20000)
        }
    }

    /// Looks straight at a plane (for sketching).
    mutating func face(_ plane: Plane) {
        let n = plane.normal.normalized
        pitch = asin(min(max(n.z, -1), 1))
        pitch = min(max(pitch, -Camera.maxPitch), Camera.maxPitch)
        if abs(n.z) < 0.999 {
            yaw = atan2(n.y, n.x)
        } else {
            // Top/bottom view: the screen's right is (-sin yaw, cos yaw, 0); make it the plane's x axis.
            yaw = atan2(-plane.xDir.x, plane.xDir.y)
        }
        // Keep looking at the same spot, moved onto the plane.
        target -= plane.normal * plane.signedDistance(target)
    }

    /// Where the camera looks from, without position: what the view cube shows.
    var orientation: CameraOrientation { CameraOrientation(yaw: yaw, pitch: pitch, orthographic: orthographic) }

    /// Ease-in-out (cubic): starts and lands softly, quicker in the middle than smoothstep.
    static func ease(_ t: Double) -> Double {
        let t = min(max(t, 0), 1)
        return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }

    static func interpolate(_ a: Camera, _ b: Camera, _ t: Double) -> Camera {
        var c = b
        let s = ease(t)
        c.target = a.target + (b.target - a.target) * s
        // Distance in log space: zooming from 20 to 2000 mm feels even instead of rushing at the start.
        let da = max(a.distance, 1e-6), db = max(b.distance, 1e-6)
        c.distance = da * pow(db / da, s)
        var dyaw = b.yaw - a.yaw
        while dyaw > .pi { dyaw -= 2 * .pi }
        while dyaw < -.pi { dyaw += 2 * .pi }
        c.yaw = a.yaw + dyaw * s
        c.pitch = a.pitch + (b.pitch - a.pitch) * s
        c.fovY = a.fovY + (b.fovY - a.fovY) * s
        c.orthographic = s < 0.5 ? a.orthographic : b.orthographic
        return c
    }
}

/// The camera's turn and tilt only (published once per frame for the view cube).
struct CameraOrientation: Equatable {
    var yaw: Double = Camera().yaw
    var pitch: Double = Camera().pitch
    var orthographic = false

    /// A camera with this orientation, for its `right`, `up` and `direction` vectors.
    var camera: Camera {
        var c = Camera()
        c.yaw = yaw
        c.pitch = pitch
        return c
    }
}

extension simd_double4x4 {
    var float: simd_float4x4 {
        simd_float4x4(columns: (
            SIMD4<Float>(Float(columns.0.x), Float(columns.0.y), Float(columns.0.z), Float(columns.0.w)),
            SIMD4<Float>(Float(columns.1.x), Float(columns.1.y), Float(columns.1.z), Float(columns.1.w)),
            SIMD4<Float>(Float(columns.2.x), Float(columns.2.y), Float(columns.2.z), Float(columns.2.w)),
            SIMD4<Float>(Float(columns.3.x), Float(columns.3.y), Float(columns.3.z), Float(columns.3.w))))
    }
}
