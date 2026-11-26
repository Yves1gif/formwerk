// FWMesh: turns a triangle mesh (STL, 3MF) into a real solid for the geometry kernel.
//
// Same rules as FWKernel.h: plain C, millimetres, errors go into `err` (may be NULL).
// The result comes back as BREP text, the format imported bodies are stored in
// (`Design.importedShapes`), so it never needs FWKernel's private shape handle.

#ifndef FWMESH_H
#define FWMESH_H

#include "FWKernel.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
  int32_t triangleCount;  // triangles used (after dropping duplicates and zero-area ones)
  int32_t solidCount;     // closed solids in the result
  int32_t faceCount;      // faces after merging flat areas
  bool closed;            // true: everything became a closed solid. false: the mesh has holes
                          // (or edges shared by 3+ triangles); those parts come back as open shells.
} FWMeshSolidInfo;

/// Builds a body from an indexed triangle mesh and returns it as BREP text.
/// positions: xyz per vertex (mm). indices: 3 per triangle. Vertices need not be shared: they are
/// welded here. Triangle winding may be wrong or mixed: it is repaired.
/// maxTriangles: refuse bigger meshes (<= 0 = no limit).
/// Returns a malloc'd buffer of `*length` bytes (free it with fw_mesh_free_buffer), or NULL on failure.
char *fw_mesh_to_brep(const double *positions, int32_t vertexCount,
                      const uint32_t *indices, int32_t triangleCount,
                      int32_t maxTriangles, FWMeshSolidInfo *info, int64_t *length, FWError *err);

void fw_mesh_free_buffer(char *buffer);

#ifdef __cplusplus
}
#endif

#endif
