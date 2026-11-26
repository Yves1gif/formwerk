// FWMesh.cpp: triangle mesh → solid.
//
// How it works:
//  1. Weld vertices (STL shares none), drop zero-area and duplicate triangles.
//  2. Find connected parts, make each part's winding consistent, and work out which closed parts
//     are outer skins and which are hollow spaces inside another part (ray test).
//  3. Build the topology directly: one vertex per welded point, one edge per triangle side shared by
//     both neighbours, one flat face per triangle. That gives a watertight shell without sewing,
//     which matters for speed (sewing 100k faces takes minutes).
//  4. Only parts that are still open go through BRepBuilderAPI_Sewing, which can close small cracks.
//  5. ShapeUpgrade_UnifySameDomain merges coplanar triangles into real flat faces.

#include "FWMesh.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <sstream>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include <Standard_Failure.hxx>
#include <Precision.hxx>
#include <gp_Pnt.hxx>
#include <gp_Vec.hxx>
#include <gp_Dir.hxx>
#include <gp_Pln.hxx>
#include <Geom_Surface.hxx>
#include <Geom_Plane.hxx>
#include <TopAbs_ShapeEnum.hxx>
#include <TopAbs_Orientation.hxx>
#include <TopLoc_Location.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Shape.hxx>
#include <TopoDS_Vertex.hxx>
#include <TopoDS_Edge.hxx>
#include <TopoDS_Wire.hxx>
#include <TopoDS_Face.hxx>
#include <TopoDS_Shell.hxx>
#include <TopoDS_Solid.hxx>
#include <TopoDS_Compound.hxx>
#include <TopExp.hxx>
#include <TopExp_Explorer.hxx>
#include <TopTools_IndexedMapOfShape.hxx>
#include <TopTools_FormatVersion.hxx>
#include <BRep_Builder.hxx>
#include <BRep_Tool.hxx>
#include <BRepTools.hxx>
#include <BRepBuilderAPI_MakeEdge.hxx>
#include <BRepBuilderAPI_MakeSolid.hxx>
#include <BRepBuilderAPI_Sewing.hxx>
#include <BRepLib.hxx>
#include <BRepCheck_Analyzer.hxx>
#include <ShapeUpgrade_UnifySameDomain.hxx>

namespace {

void setMeshError(FWError *err, const char *msg) {
  if (!err) return;
  std::strncpy(err->message, msg ? msg : "unknown error", sizeof(err->message) - 1);
  err->message[sizeof(err->message) - 1] = 0;
}

// MARK: - Small vector maths

struct V3 { double x, y, z; };
inline V3 operator-(const V3 &a, const V3 &b) { return V3{a.x - b.x, a.y - b.y, a.z - b.z}; }
inline V3 cross(const V3 &a, const V3 &b) {
  return V3{a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x};
}
inline double dot(const V3 &a, const V3 &b) { return a.x * b.x + a.y * b.y + a.z * b.z; }

struct Tri { uint32_t v[3]; };

// MARK: - Welding

struct Cell {
  int64_t x, y, z;
  bool operator==(const Cell &o) const { return x == o.x && y == o.y && z == o.z; }
};
struct CellHash {
  size_t operator()(const Cell &c) const noexcept {
    uint64_t h = (uint64_t)c.x * 0x9E3779B97F4A7C15ull;
    h ^= (uint64_t)c.y * 0xC2B2AE3D27D4EB4Full + (h << 6) + (h >> 2);
    h ^= (uint64_t)c.z * 0x165667B19E3779F9ull + (h << 6) + (h >> 2);
    return (size_t)h;
  }
};

/// Merges points closer than `tol`. Every kept point is more than `tol` away from all others,
/// so no edge can come out shorter than the kernel's precision.
class Welder {
 public:
  Welder(double tol, std::vector<V3> &pts) : tol_(tol), tol2_(tol * tol), pts_(pts) {}

  uint32_t add(const V3 &p) {
    const Cell c{(int64_t)std::floor(p.x / tol_), (int64_t)std::floor(p.y / tol_),
                 (int64_t)std::floor(p.z / tol_)};
    for (int dx = -1; dx <= 1; dx++)
      for (int dy = -1; dy <= 1; dy++)
        for (int dz = -1; dz <= 1; dz++) {
          auto it = heads_.find(Cell{c.x + dx, c.y + dy, c.z + dz});
          if (it == heads_.end()) continue;
          for (int32_t i = it->second; i >= 0; i = next_[(size_t)i]) {
            const V3 d = pts_[(size_t)i] - p;
            if (dot(d, d) <= tol2_) return (uint32_t)i;
          }
        }
    const int32_t idx = (int32_t)pts_.size();
    pts_.push_back(p);
    auto ins = heads_.emplace(c, idx);
    if (ins.second) {
      next_.push_back(-1);
    } else {
      next_.push_back(ins.first->second);
      ins.first->second = idx;
    }
    return (uint32_t)idx;
  }

 private:
  double tol_, tol2_;
  std::vector<V3> &pts_;
  std::unordered_map<Cell, int32_t, CellHash> heads_;
  std::vector<int32_t> next_;
};

struct TriKey {
  uint32_t a, b, c;
  bool operator==(const TriKey &o) const { return a == o.a && b == o.b && c == o.c; }
};
struct TriKeyHash {
  size_t operator()(const TriKey &k) const noexcept {
    uint64_t h = (uint64_t)k.a * 0x9E3779B97F4A7C15ull;
    h ^= (uint64_t)k.b * 0xC2B2AE3D27D4EB4Full + (h << 6) + (h >> 2);
    h ^= (uint64_t)k.c * 0x165667B19E3779F9ull + (h << 6) + (h >> 2);
    return (size_t)h;
  }
};

// MARK: - Connected parts

struct Part {
  std::vector<int32_t> tris;
  bool closed = true;   // every edge has exactly two triangles and the winding can be made consistent
  double volume = 0;    // signed, with the current winding
  V3 lo{0, 0, 0}, hi{0, 0, 0};
  int depth = 0;        // how many other closed parts enclose this one
  int parent = -1;      // the smallest part that encloses it
};

struct Mesh {
  std::vector<V3> pts;
  std::vector<Tri> tris;
  std::vector<char> flip;                      // per triangle: reverse its winding
  std::vector<std::array<int32_t, 3>> triEdge; // edge k runs between v[k] and v[(k+1)%3]
  std::vector<uint32_t> eA, eB;                // edge end points, eA < eB
  std::vector<int32_t> eCount;                 // triangles using the edge
  std::vector<std::array<int32_t, 2>> eTri;    // the first two of them
  std::vector<Part> parts;
  double diag = 0;

  bool forward(int32_t t, int k) const {
    const Tri &tr = tris[(size_t)t];
    return tr.v[k] < tr.v[(k + 1) % 3];
  }
};

int32_t findRoot(std::vector<int32_t> &parent, int32_t i) {
  while (parent[(size_t)i] != i) {
    parent[(size_t)i] = parent[(size_t)parent[(size_t)i]];
    i = parent[(size_t)i];
  }
  return i;
}

/// Counts how often a ray from `p` crosses the part's surface (odd = inside).
bool pointInside(const Mesh &m, const Part &part, const V3 &p) {
  const V3 d{0.36214, 0.58731, 0.72381};  // an odd direction, so it rarely hits an edge exactly
  int hits = 0;
  for (int32_t t : part.tris) {
    const Tri &tr = m.tris[(size_t)t];
    const V3 &a = m.pts[tr.v[0]];
    const V3 e1 = m.pts[tr.v[1]] - a, e2 = m.pts[tr.v[2]] - a;
    const V3 h = cross(d, e2);
    const double det = dot(e1, h);
    if (std::fabs(det) < 1e-300) continue;
    const double f = 1.0 / det;
    const V3 s = p - a;
    const double u = f * dot(s, h);
    if (u < 0 || u > 1) continue;
    const V3 q = cross(s, e1);
    const double v = f * dot(d, q);
    if (v < 0 || u + v > 1) continue;
    if (f * dot(e2, q) > 0) hits++;
  }
  return (hits & 1) == 1;
}

V3 centroid(const Mesh &m, int32_t t) {
  const Tri &tr = m.tris[(size_t)t];
  const V3 &a = m.pts[tr.v[0]], &b = m.pts[tr.v[1]], &c = m.pts[tr.v[2]];
  return V3{(a.x + b.x + c.x) / 3, (a.y + b.y + c.y) / 3, (a.z + b.z + c.z) / 3};
}

/// True when `inner` lies inside `outer` (two of three sample points agree).
bool partInside(const Mesh &m, const Part &inner, const Part &outer) {
  if (inner.lo.x < outer.lo.x || inner.lo.y < outer.lo.y || inner.lo.z < outer.lo.z) return false;
  if (inner.hi.x > outer.hi.x || inner.hi.y > outer.hi.y || inner.hi.z > outer.hi.z) return false;
  const size_t n = inner.tris.size();
  const size_t picks[3] = {0, n / 2, n - 1};
  int votes = 0;
  for (size_t k : picks)
    if (pointInside(m, outer, centroid(m, inner.tris[k]))) votes++;
  return votes >= 2;
}

/// Steps 1 and 2: clean the input and analyse it. Returns false with a message when nothing is left.
bool prepare(const double *positions, int32_t vertexCount, const uint32_t *indices,
             int32_t triangleCount, Mesh &m, const char **why) {
  // Bounding box of the points that are really used.
  V3 lo{1e300, 1e300, 1e300}, hi{-1e300, -1e300, -1e300};
  std::vector<char> okTri((size_t)triangleCount, 0);
  for (int32_t t = 0; t < triangleCount; t++) {
    bool ok = true;
    for (int k = 0; k < 3 && ok; k++) {
      const uint32_t i = indices[(size_t)t * 3 + k];
      if (i >= (uint32_t)vertexCount) { ok = false; break; }
      for (int c = 0; c < 3; c++) {
        const double v = positions[(size_t)i * 3 + c];
        if (!std::isfinite(v) || std::fabs(v) > 1e7) ok = false;
      }
    }
    if (!ok) continue;
    okTri[(size_t)t] = 1;
    for (int k = 0; k < 3; k++) {
      const double *p = positions + (size_t)indices[(size_t)t * 3 + k] * 3;
      lo.x = std::min(lo.x, p[0]); lo.y = std::min(lo.y, p[1]); lo.z = std::min(lo.z, p[2]);
      hi.x = std::max(hi.x, p[0]); hi.y = std::max(hi.y, p[1]); hi.z = std::max(hi.z, p[2]);
    }
  }
  if (lo.x > hi.x) { *why = "the mesh has no usable triangles"; return false; }
  const V3 size = hi - lo;
  m.diag = std::sqrt(dot(size, size));
  if (m.diag < 1e-6) { *why = "the mesh has no size"; return false; }

  // Weld. A millionth of the model size, never finer than 0.01 µm.
  const double weldTol = std::max(m.diag * 1e-6, 1e-5);
  Welder welder(weldTol, m.pts);
  std::vector<int32_t> remap((size_t)vertexCount, -1);
  std::unordered_set<TriKey, TriKeyHash> seen;
  seen.reserve((size_t)triangleCount * 2);
  m.tris.reserve((size_t)triangleCount);
  for (int32_t t = 0; t < triangleCount; t++) {
    if (!okTri[(size_t)t]) continue;
    Tri tr;
    for (int k = 0; k < 3; k++) {
      const uint32_t i = indices[(size_t)t * 3 + k];
      if (remap[i] < 0) {
        const double *p = positions + (size_t)i * 3;
        remap[i] = (int32_t)welder.add(V3{p[0], p[1], p[2]});
      }
      tr.v[k] = (uint32_t)remap[i];
    }
    if (tr.v[0] == tr.v[1] || tr.v[1] == tr.v[2] || tr.v[0] == tr.v[2]) continue;
    // Zero area: the three points are on one line.
    const V3 e1 = m.pts[tr.v[1]] - m.pts[tr.v[0]], e2 = m.pts[tr.v[2]] - m.pts[tr.v[0]];
    const V3 e3 = m.pts[tr.v[2]] - m.pts[tr.v[1]];
    const V3 n = cross(e1, e2);
    const double longest = std::max(dot(e1, e1), std::max(dot(e2, e2), dot(e3, e3)));
    if (std::sqrt(dot(n, n)) <= 1e-10 * longest) continue;
    // The same triangle twice (some exporters do that) would make every edge non-manifold.
    uint32_t s[3] = {tr.v[0], tr.v[1], tr.v[2]};
    std::sort(s, s + 3);
    if (!seen.insert(TriKey{s[0], s[1], s[2]}).second) continue;
    m.tris.push_back(tr);
  }
  const int32_t nt = (int32_t)m.tris.size();
  if (nt == 0) { *why = "the mesh has no usable triangles"; return false; }

  // Edges and connected parts.
  std::unordered_map<uint64_t, int32_t> edgeOf;
  edgeOf.reserve((size_t)nt * 2);
  m.triEdge.resize((size_t)nt);
  std::vector<int32_t> uf((size_t)nt);
  for (int32_t t = 0; t < nt; t++) uf[(size_t)t] = t;
  for (int32_t t = 0; t < nt; t++) {
    const Tri &tr = m.tris[(size_t)t];
    for (int k = 0; k < 3; k++) {
      const uint32_t a = std::min(tr.v[k], tr.v[(k + 1) % 3]);
      const uint32_t b = std::max(tr.v[k], tr.v[(k + 1) % 3]);
      const uint64_t key = ((uint64_t)a << 32) | (uint64_t)b;
      auto ins = edgeOf.emplace(key, (int32_t)m.eA.size());
      const int32_t e = ins.first->second;
      if (ins.second) {
        m.eA.push_back(a);
        m.eB.push_back(b);
        m.eCount.push_back(0);
        m.eTri.push_back({t, -1});
      } else {
        if (m.eCount[(size_t)e] == 1) m.eTri[(size_t)e][1] = t;
        const int32_t ra = findRoot(uf, t), rb = findRoot(uf, m.eTri[(size_t)e][0]);
        if (ra != rb) uf[(size_t)ra] = rb;
      }
      m.eCount[(size_t)e]++;
      m.triEdge[(size_t)t][(size_t)k] = e;
    }
  }
  std::vector<int32_t> partOf((size_t)nt, -1);
  for (int32_t t = 0; t < nt; t++) {
    const int32_t r = findRoot(uf, t);
    if (partOf[(size_t)r] < 0) {
      partOf[(size_t)r] = (int32_t)m.parts.size();
      m.parts.emplace_back();
    }
    partOf[(size_t)t] = partOf[(size_t)r];
    m.parts[(size_t)partOf[(size_t)t]].tris.push_back(t);
  }

  // Consistent winding inside each part: neighbours must run along a shared edge in opposite directions.
  m.flip.assign((size_t)nt, 0);
  std::vector<char> visited((size_t)nt, 0);
  std::vector<int32_t> stack;
  for (Part &part : m.parts) {
    for (int32_t seed : part.tris) {
      if (visited[(size_t)seed]) continue;
      visited[(size_t)seed] = 1;
      stack.push_back(seed);
      while (!stack.empty()) {
        const int32_t t = stack.back();
        stack.pop_back();
        for (int k = 0; k < 3; k++) {
          const int32_t e = m.triEdge[(size_t)t][(size_t)k];
          if (m.eCount[(size_t)e] != 2) { part.closed = false; continue; }
          const int32_t u = m.eTri[(size_t)e][0] == t ? m.eTri[(size_t)e][1] : m.eTri[(size_t)e][0];
          int ku = 0;
          while (ku < 3 && m.triEdge[(size_t)u][(size_t)ku] != e) ku++;
          if (ku == 3) { part.closed = false; continue; }
          const bool dirT = m.forward(t, k) != (m.flip[(size_t)t] != 0);
          if (!visited[(size_t)u]) {
            m.flip[(size_t)u] = (m.forward(u, ku) == dirT) ? 1 : 0;
            visited[(size_t)u] = 1;
            stack.push_back(u);
          } else {
            const bool dirU = m.forward(u, ku) != (m.flip[(size_t)u] != 0);
            if (dirU == dirT) part.closed = false;  // a Möbius-like surface: no inside or outside
          }
        }
      }
    }
  }

  // Size and signed volume of each part.
  for (Part &part : m.parts) {
    part.lo = V3{1e300, 1e300, 1e300};
    part.hi = V3{-1e300, -1e300, -1e300};
    double vol = 0;
    for (int32_t t : part.tris) {
      const Tri &tr = m.tris[(size_t)t];
      for (int k = 0; k < 3; k++) {
        const V3 &p = m.pts[tr.v[k]];
        part.lo.x = std::min(part.lo.x, p.x); part.lo.y = std::min(part.lo.y, p.y); part.lo.z = std::min(part.lo.z, p.z);
        part.hi.x = std::max(part.hi.x, p.x); part.hi.y = std::max(part.hi.y, p.y); part.hi.z = std::max(part.hi.z, p.z);
      }
      // Relative to the model's corner, so far-away models don't lose precision.
      const V3 a = m.pts[tr.v[0]] - lo, b = m.pts[tr.v[1]] - lo, c = m.pts[tr.v[2]] - lo;
      const double v = dot(a, cross(b, c)) / 6.0;
      vol += m.flip[(size_t)t] ? -v : v;
    }
    part.volume = vol;
    // A closed skin around nothing (two sheets back to back) is not a body.
    if (part.closed && std::fabs(vol) <= 1e-12 * m.diag * m.diag * m.diag) part.closed = false;
  }

  // Which closed parts sit inside which: even depth = a body's outer skin, odd = a hollow space in it.
  std::vector<int> closedParts;
  for (size_t i = 0; i < m.parts.size(); i++)
    if (m.parts[i].closed) closedParts.push_back((int)i);
  if (closedParts.size() >= 2 && closedParts.size() <= 64) {
    for (int i : closedParts) {
      Part &inner = m.parts[(size_t)i];
      for (int j : closedParts) {
        if (i == j) continue;
        const Part &outer = m.parts[(size_t)j];
        if (std::fabs(outer.volume) <= std::fabs(inner.volume)) continue;
        if (!partInside(m, inner, outer)) continue;
        inner.depth++;
        if (inner.parent < 0 ||
            std::fabs(outer.volume) < std::fabs(m.parts[(size_t)inner.parent].volume))
          inner.parent = j;
      }
    }
    for (int i : closedParts) {
      Part &p = m.parts[(size_t)i];
      if (p.depth % 2 == 1 && (p.parent < 0 || m.parts[(size_t)p.parent].depth % 2 != 0)) {
        p.depth = 0;  // nesting makes no sense (parts cross each other): treat it as its own body
        p.parent = -1;
      }
    }
  }
  // Outer skins must point outwards (positive volume), hollow spaces inwards.
  for (int i : closedParts) {
    Part &p = m.parts[(size_t)i];
    const bool wantPositive = p.depth % 2 == 0;
    if ((p.volume > 0) != wantPositive) {
      for (int32_t t : p.tris) m.flip[(size_t)t] = m.flip[(size_t)t] ? 0 : 1;
      p.volume = -p.volume;
    }
  }
  return true;
}

// MARK: - Topology

/// Step 3: shared vertices and edges, one flat face per triangle.
class ShellBuilder {
 public:
  explicit ShellBuilder(const Mesh &m) : m_(m), V_(m.pts.size()), E_(m.eA.size()) {}

  TopoDS_Shell shell(const Part &part, std::vector<TopoDS_Face> *facesOut) {
    TopoDS_Shell sh;
    B_.MakeShell(sh);
    for (int32_t t : part.tris) {
      TopoDS_Face f;
      if (!face(t, f)) continue;
      B_.Add(sh, f);
      if (facesOut) facesOut->push_back(f);
    }
    if (part.closed) sh.Closed(Standard_True);
    return sh;
  }

 private:
  const TopoDS_Vertex &vertex(uint32_t i) {
    if (V_[i].IsNull()) {
      const V3 &p = m_.pts[i];
      B_.MakeVertex(V_[i], gp_Pnt(p.x, p.y, p.z), Precision::Confusion());
    }
    return V_[i];
  }

  const TopoDS_Edge &edge(int32_t e) {
    TopoDS_Edge &slot = E_[(size_t)e];
    if (slot.IsNull()) {
      BRepBuilderAPI_MakeEdge me(vertex(m_.eA[(size_t)e]), vertex(m_.eB[(size_t)e]));
      if (!me.IsDone()) Standard_Failure::Raise("could not build an edge of the mesh");
      slot = me.Edge();
    }
    return slot;
  }

  bool face(int32_t t, TopoDS_Face &out) {
    const Tri &tr = m_.tris[(size_t)t];
    const bool flipped = m_.flip[(size_t)t] != 0;
    // Corner order after the winding repair.
    const uint32_t ia = tr.v[0], ib = flipped ? tr.v[2] : tr.v[1], ic = flipped ? tr.v[1] : tr.v[2];
    const V3 &a = m_.pts[ia], &b = m_.pts[ib], &c = m_.pts[ic];
    const V3 n = cross(b - a, c - a);
    const double len = std::sqrt(dot(n, n));
    if (!(len > 0)) return false;
    Handle(Geom_Plane) plane =
        new Geom_Plane(gp_Pln(gp_Pnt(a.x, a.y, a.z), gp_Dir(n.x / len, n.y / len, n.z / len)));
    TopoDS_Face f;
    B_.MakeFace(f, plane, Precision::Confusion());
    TopoDS_Wire w;
    B_.MakeWire(w);
    // The wire runs a → b → c → a, counter-clockwise seen from outside.
    const int order[3] = {flipped ? 2 : 0, 1, flipped ? 0 : 2};
    for (int s = 0; s < 3; s++) {
      const int k = order[s];
      const int32_t e = m_.triEdge[(size_t)t][(size_t)k];
      const uint32_t from = flipped ? tr.v[(k + 1) % 3] : tr.v[k];
      const TopoDS_Edge &ed = edge(e);
      if (from == m_.eA[(size_t)e]) B_.Add(w, ed);
      else B_.Add(w, TopoDS::Edge(ed.Oriented(TopAbs_REVERSED)));
    }
    w.Closed(Standard_True);
    B_.Add(f, w);
    out = f;
    return true;
  }

  const Mesh &m_;
  BRep_Builder B_;
  std::vector<TopoDS_Vertex> V_;
  std::vector<TopoDS_Edge> E_;
};

int countOf(const TopoDS_Shape &s, TopAbs_ShapeEnum kind) {
  TopTools_IndexedMapOfShape map;
  TopExp::MapShapes(s, kind, map);
  return map.Extent();
}

int closedShellCount(const TopoDS_Shape &s) {
  TopTools_IndexedMapOfShape shells;
  TopExp::MapShapes(s, TopAbs_SHELL, shells);
  int n = 0;
  for (int i = 1; i <= shells.Extent(); i++)
    if (BRep_Tool::IsClosed(shells(i))) n++;
  return n;
}

/// Step 4: lets OCCT sew open parts. Small cracks close; real holes stay.
/// Returns false when sewing failed (the caller then keeps the plain shells).
bool sewOpenFaces(const std::vector<TopoDS_Face> &faces, double tolerance,
                  std::vector<TopoDS_Shape> &out, bool &allClosed) {
  try {
    BRepBuilderAPI_Sewing sew(tolerance);
    for (const TopoDS_Face &f : faces) sew.Add(f);
    sew.Perform();
    const TopoDS_Shape r = sew.SewedShape();
    if (r.IsNull()) return false;
    std::vector<TopoDS_Shape> found;
    bool closed = true;
    TopTools_IndexedMapOfShape shells;
    TopExp::MapShapes(r, TopAbs_SHELL, shells);
    for (int i = 1; i <= shells.Extent(); i++) {
      TopoDS_Shell sh = TopoDS::Shell(shells(i));
      bool made = false;
      if (BRep_Tool::IsClosed(sh)) {
        BRepBuilderAPI_MakeSolid ms(sh);
        if (ms.IsDone()) {
          TopoDS_Solid solid = ms.Solid();
          if (BRepLib::OrientClosedSolid(solid)) {
            found.push_back(solid);
            made = true;
          }
        }
      }
      if (!made) {
        found.push_back(sh);
        closed = false;
      }
    }
    // Faces the sewing left on their own.
    for (TopExp_Explorer ex(r, TopAbs_FACE, TopAbs_SHELL); ex.More(); ex.Next()) {
      found.push_back(ex.Current());
      closed = false;
    }
    if (found.empty()) return false;
    out.insert(out.end(), found.begin(), found.end());
    if (!closed) allClosed = false;
    return true;
  } catch (...) {
    return false;
  }
}

/// After merging, a big flat face keeps the plane of one of its (possibly tiny) triangles, so far
/// corners can sit a hair off that plane. Widen the tolerances to cover it. Returns the largest gap.
double coverPlaneGaps(const TopoDS_Shape &s) {
  BRep_Builder B;
  double worst = 0;
  for (TopExp_Explorer fx(s, TopAbs_FACE); fx.More(); fx.Next()) {
    const TopoDS_Face &f = TopoDS::Face(fx.Current());
    TopLoc_Location loc;
    Handle(Geom_Plane) plane = Handle(Geom_Plane)::DownCast(BRep_Tool::Surface(f, loc));
    if (plane.IsNull()) continue;
    const gp_Pln pln = plane->Pln().Transformed(loc.Transformation());
    for (TopExp_Explorer ex(f, TopAbs_EDGE); ex.More(); ex.Next()) {
      const TopoDS_Edge &e = TopoDS::Edge(ex.Current());
      double gap = 0;
      for (TopExp_Explorer vx(e, TopAbs_VERTEX); vx.More(); vx.Next()) {
        const TopoDS_Vertex &v = TopoDS::Vertex(vx.Current());
        const double d = pln.Distance(BRep_Tool::Pnt(v));
        if (d > Precision::Confusion()) B.UpdateVertex(v, d * 1.1);
        gap = std::max(gap, d);
      }
      if (gap > Precision::Confusion()) B.UpdateEdge(e, gap * 1.1);
      worst = std::max(worst, gap);
    }
  }
  return worst;
}

TopoDS_Shape assemble(const std::vector<TopoDS_Shape> &items) {
  if (items.empty()) return TopoDS_Shape();
  if (items.size() == 1) return items[0];
  BRep_Builder B;
  TopoDS_Compound c;
  B.MakeCompound(c);
  for (const TopoDS_Shape &s : items) B.Add(c, s);
  return c;
}

/// Open parts above this size skip the sewing attempt: it is slow and rarely closes a real hole.
const int32_t kSewTriangleLimit = 20000;
/// Above this many faces the full validity check of the merged result is skipped (too slow).
const int kCheckFaceLimit = 20000;

}  // namespace

// MARK: - C interface

char *fw_mesh_to_brep(const double *positions, int32_t vertexCount,
                      const uint32_t *indices, int32_t triangleCount,
                      int32_t maxTriangles, FWMeshSolidInfo *info, int64_t *length, FWError *err) {
  if (length) *length = 0;
  if (info) { info->triangleCount = 0; info->solidCount = 0; info->faceCount = 0; info->closed = false; }
  try {
    if (!positions || !indices || !length || vertexCount <= 0 || triangleCount <= 0) {
      setMeshError(err, "the mesh is empty");
      return nullptr;
    }
    if (maxTriangles > 0 && triangleCount > maxTriangles) {
      setMeshError(err, "the mesh has too many triangles");
      return nullptr;
    }

    Mesh m;
    const char *why = "the mesh is empty";
    if (!prepare(positions, vertexCount, indices, triangleCount, m, &why)) {
      setMeshError(err, why);
      return nullptr;
    }

    // Closed parts become solids straight away; hollow spaces are added to the body around them.
    ShellBuilder builder(m);
    std::vector<TopoDS_Shape> items;
    bool allClosed = true;
    std::vector<TopoDS_Shell> shells(m.parts.size());
    for (size_t i = 0; i < m.parts.size(); i++)
      if (m.parts[i].closed) shells[i] = builder.shell(m.parts[i], nullptr);
    for (size_t i = 0; i < m.parts.size(); i++) {
      const Part &p = m.parts[i];
      if (!p.closed || p.depth % 2 != 0) continue;
      BRepBuilderAPI_MakeSolid ms(shells[i]);
      for (size_t j = 0; j < m.parts.size(); j++) {
        const Part &q = m.parts[j];
        if (q.closed && q.depth % 2 == 1 && q.parent == (int)i) ms.Add(shells[j]);
      }
      if (ms.IsDone()) {
        items.push_back(ms.Solid());
      } else {
        items.push_back(shells[i]);
        allClosed = false;
      }
    }

    // Open parts: try sewing (closes small cracks), otherwise keep them as open shells.
    std::vector<TopoDS_Face> openFaces;
    std::vector<TopoDS_Shape> openShells;
    for (const Part &p : m.parts) {
      if (p.closed) continue;
      TopoDS_Shell sh = builder.shell(p, &openFaces);
      openShells.push_back(sh);
    }
    if (!openShells.empty()) {
      bool sewn = false;
      if ((int32_t)openFaces.size() <= kSewTriangleLimit) {
        const double sewTol = std::min(std::max(m.diag * 1e-4, 1e-3), 0.1);
        sewn = sewOpenFaces(openFaces, sewTol, items, allClosed);
      }
      if (!sewn) {
        items.insert(items.end(), openShells.begin(), openShells.end());
        allClosed = false;
      }
    }

    const TopoDS_Shape raw = assemble(items);
    if (raw.IsNull() || countOf(raw, TopAbs_FACE) == 0) {
      setMeshError(err, "the mesh could not be turned into a body");
      return nullptr;
    }

    // Step 5: merge coplanar triangles into flat faces. The tolerances allow for the rounding of
    // 32-bit STL coordinates; anything that looks wrong afterwards falls back to the unmerged body.
    TopoDS_Shape result = raw;
    try {
      const double linTol = std::min(std::max(m.diag * 2e-6, 2e-5), 2e-3);
      ShapeUpgrade_UnifySameDomain unify(raw, Standard_True, Standard_True, Standard_False);
      unify.SetLinearTolerance(linTol);
      unify.SetAngularTolerance(1e-4);
      unify.Build();
      const TopoDS_Shape merged = unify.Shape();
      bool ok = !merged.IsNull() && countOf(merged, TopAbs_FACE) > 0 &&
                countOf(merged, TopAbs_SOLID) == countOf(raw, TopAbs_SOLID) &&
                closedShellCount(merged) == closedShellCount(raw);
      if (ok) {
        const double gap = coverPlaneGaps(merged);
        if (gap > 0.02) ok = false;
      }
      if (ok && countOf(merged, TopAbs_FACE) <= kCheckFaceLimit) {
        BRepCheck_Analyzer check(merged);
        if (!check.IsValid()) ok = false;
      }
      if (ok) result = merged;
    } catch (...) {
      result = raw;
    }

    if (info) {
      info->triangleCount = (int32_t)m.tris.size();
      info->solidCount = countOf(result, TopAbs_SOLID);
      info->faceCount = countOf(result, TopAbs_FACE);
      info->closed = allClosed && info->solidCount > 0;
    }

    std::ostringstream os;
    BRepTools::Write(result, os, Standard_False, Standard_False, TopTools_FormatVersion_CURRENT);
    const std::string str = os.str();
    if (str.empty()) {
      setMeshError(err, "the body could not be saved");
      return nullptr;
    }
    char *buf = (char *)std::malloc(str.size());
    if (!buf) {
      setMeshError(err, "out of memory");
      return nullptr;
    }
    std::memcpy(buf, str.data(), str.size());
    *length = (int64_t)str.size();
    return buf;
  } catch (const Standard_Failure &e) {
    setMeshError(err, e.GetMessageString());
    return nullptr;
  } catch (const std::exception &e) {
    setMeshError(err, e.what());
    return nullptr;
  } catch (...) {
    setMeshError(err, "geometry error");
    return nullptr;
  }
}

void fw_mesh_free_buffer(char *buffer) { std::free(buffer); }
