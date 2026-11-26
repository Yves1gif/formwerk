import Foundation
import simd

/// USDZ files for AR Quick Look (iPad) and for sharing.
/// Written by hand as USDA text (millimetres, Z up, flat faces) and packed as an aligned zip.
enum USDZExport {
    /// `materials`: one entry per body (same order), nil or missing = colour only, as before.
    /// With a material the body gets a UsdPreviewSurface (colour, roughness, metallic, clearcoat, opacity),
    /// so AR Quick Look shows it like the render look does.
    static func write(_ bodies: [ExportBody], materials: [RenderMaterial?] = [], to url: URL) throws {
        try Zip.store([("Formwerk.usda", Data(usda(bodies, materials: materials).utf8))], align: 64).write(to: url)
    }

    static func usda(_ bodies: [ExportBody], materials: [RenderMaterial?] = []) -> String {
        var s = """
        #usda 1.0
        (
            defaultPrim = "Formwerk"
            metersPerUnit = 0.001
            upAxis = "Z"
        )

        def Xform "Formwerk" (
            kind = "component"
        )
        {

        """
        func f(_ v: Float) -> String { String(format: "%.4f", v) }
        for (i, b) in bodies.enumerated() {
            let (verts, tris) = MeshExport.welded(b.mesh)
            let material = i < materials.count ? materials[i] : nil
            let c: SIMD4<Float> = material.map { SIMD4<Float>($0.tinted(SIMD3(b.color.x, b.color.y, b.color.z)), b.color.w) } ?? b.color
            let api = material == nil ? "" : " (\n        prepend apiSchemas = [\"MaterialBindingAPI\"]\n    )"
            let binding = material == nil ? "" : "\n        rel material:binding = </Formwerk/Material\(i + 1)>"
            s += """
                def Mesh "Body\(i + 1)"\(api)
                {
                    uniform token subdivisionScheme = "none"
                    int[] faceVertexCounts = [\(Array(repeating: "3", count: tris.count).joined(separator: ","))]
                    int[] faceVertexIndices = [\(tris.map { "\($0.x),\($0.y),\($0.z)" }.joined(separator: ","))]
                    point3f[] points = [\(verts.map { "(\(f($0.x)),\(f($0.y)),\(f($0.z)))" }.joined(separator: ","))]
                    color3f[] primvars:displayColor = [(\(f(c.x)),\(f(c.y)),\(f(c.z)))]\(binding)
                }

            """
            guard let m = material else { continue }
            s += """
                def Material "Material\(i + 1)"
                {
                    token outputs:surface.connect = </Formwerk/Material\(i + 1)/Surface.outputs:surface>

                    def Shader "Surface"
                    {
                        uniform token info:id = "UsdPreviewSurface"
                        color3f inputs:diffuseColor = (\(f(c.x)),\(f(c.y)),\(f(c.z)))
                        float inputs:roughness = \(f(m.roughness))
                        float inputs:metallic = \(f(m.metallic))
                        float inputs:clearcoat = \(f(m.clearcoat))
                        float inputs:clearcoatRoughness = 0.08
                        float inputs:opacity = \(f(m.opacity))
                        token outputs:surface
                    }
                }

            """
        }
        s += "}\n"
        return s
    }
}
