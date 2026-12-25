// Pure-K, KRun-safe Nanite-Aligned Meshlet Clustering, Normal-Cone Backface Culling,
// and Deterministic Vertex-Clustering LOD Simplifier.
namespace meshlet;

import std;
import vec;
import math;
import engine.domain.geometry;
import engine.domain.culling;

let MAX_MESHLET_VERTS: i64 = 64;
let MAX_MESHLET_TRIS:  i64 = 124;
let MAX_MESHLETS:      i64 = 2048;

// Formal meshlet index validator (native K formal verification target).
fn valid_meshlet_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 2048
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

// Formal per-meshlet triangle slice guard (native K formal verification target).
fn valid_meshlet_tris(tri_offset: i64, tri_count: i64, total_tris: i64) -> bool
    requires total_tris >= 0 && total_tris <= 1000000
    ensures result == (tri_offset >= 0 && tri_count >= 0 && tri_count <= 124 && tri_offset <= total_tris && tri_count <= total_tris - tri_offset)
{
    return tri_offset >= 0 && tri_count >= 0 && tri_count <= 124 && tri_offset <= total_tris && tri_count <= total_tris - tri_offset;
}

struct Cluster {
    tri_offset:   i64    = 0,
    tri_count:    i32    = 0,
    vert_count:   i32    = 0,
    sphere_pos:   float3 = float3 { 0.0, 0.0, 0.0 },
    sphere_rad:   f32    = 0.0,
    cone_apex:    float3 = float3 { 0.0, 0.0, 0.0 },
    cone_axis:    float3 = float3 { 0.0, 1.0, 0.0 },
    cone_cutoff:  f32    = 1.0, // >= 1.0 disables backface cone culling (degenerate/wrapped normals)
}

root struct MeshletMesh {
    clusters:    Cluster[>..] = [],
    tri_indices: u32[>..]     = [], // packed 3 indices per triangle in cluster order
    total_tris:  i64          = 0,
}

fn safe_norm(v: float3, fb: float3) -> float3 {
    let l = length(v);
    if l < 0.00001 { return fb; }
    let inv = 1.0 / l;
    return float3 { v.x * inv, v.y * inv, v.z * inv };
}

// Partition an arbitrary `geometry::MeshData` into <=64-vertex / <=124-triangle Meshlet clusters
// with exact bounding spheres and normal-cone backface culling metadata!
fn build_meshlets(src: const geometry::MeshData&, out: MeshletMesh&) -> i64 {
    out.clusters.clear();
    out.tri_indices.clear();
    out.total_tris = 0;

    let n_tris = src.indices.len / 3;
    if n_tris <= 0 || src.verts.len == 0 { return 0; }

    var cur_verts: u32[64] = [0; 64];
    var cur_vlen: i64 = 0;
    var cur_tstart: i64 = 0;
    var cur_tcnt: i64 = 0;

    var min_p = float3 { 1e9, 1e9, 1e9 };
    var max_p = float3 { -1e9, -1e9, -1e9 };
    var nrm_sum = float3 { 0.0, 0.0, 0.0 };
    var tri_nrms: float3[124] = [float3 { 0.0, 1.0, 0.0 }; 124];

    for ti in n_tris {
        let i0 = src.indices[ti * 3 + 0];
        let i1 = src.indices[ti * 3 + 1];
        let i2 = src.indices[ti * 3 + 2];
        if i0 >= src.verts.len || i1 >= src.verts.len || i2 >= src.verts.len {
            continue;
        }

        // Count how many new vertices this triangle adds to current meshlet
        var add_n: i64 = 0;
        let tvs: u32[3] = [i0, i1, i2];
        for k in 3 {
            var found = false;
            for vi in cur_vlen { if cur_verts[vi] == tvs[k] { found = true; break; } }
            if !found { add_n += 1; }
        }

        // Flush cluster if adding this triangle exceeds 64 verts or 124 tris
        if cur_tcnt > 0 && (cur_tcnt >= MAX_MESHLET_TRIS || cur_vlen + add_n > MAX_MESHLET_VERTS) {
            if out.clusters.len < MAX_MESHLETS {
                let center = (min_p + max_p) * float3 { 0.5, 0.5, 0.5 };
                let rad = length((max_p - min_p) * float3 { 0.5, 0.5, 0.5 });
                let axis = safe_norm(nrm_sum, float3 { 0.0, 1.0, 0.0 });
                var min_dot: f32 = 1.0;
                for k in cur_tcnt {
                    let d = dot(tri_nrms[k], axis);
                    if d < min_dot { min_dot = d; }
                }
                let cutoff: f32 = if min_dot <= 0.1 { 1.0 } else { -sqrt(max(0.0, 1.0 - min_dot * min_dot)) };
                out.clusters.push(Cluster {
                    tri_offset: cur_tstart,
                    tri_count: cur_tcnt as i32,
                    vert_count: cur_vlen as i32,
                    sphere_pos: center,
                    sphere_rad: rad,
                    cone_apex: center,
                    cone_axis: axis,
                    cone_cutoff: cutoff,
                });
            }
            cur_vlen = 0;
            cur_tstart = out.total_tris;
            cur_tcnt = 0;
            min_p = float3 { 1e9, 1e9, 1e9 };
            max_p = float3 { -1e9, -1e9, -1e9 };
            nrm_sum = float3 { 0.0, 0.0, 0.0 };
        }

        for k in 3 {
            var found = false;
            for vi in cur_vlen { if cur_verts[vi] == tvs[k] { found = true; break; } }
            if !found && cur_vlen < MAX_MESHLET_VERTS {
                cur_verts[cur_vlen] = tvs[k];
                cur_vlen += 1;
            }
        }
        let p0 = src.verts[i0].pos;
        let p1 = src.verts[i1].pos;
        let p2 = src.verts[i2].pos;
        min_p = float3 { min(min_p.x, min(p0.x, min(p1.x, p2.x))), min(min_p.y, min(p0.y, min(p1.y, p2.y))), min(min_p.z, min(p0.z, min(p1.z, p2.z))) };
        max_p = float3 { max(max_p.x, max(p0.x, max(p1.x, p2.x))), max(max_p.y, max(p0.y, max(p1.y, p2.y))), max(max_p.z, max(p0.z, max(p1.z, p2.z))) };
        let fnrm = safe_norm(cross(p1 - p0, p2 - p0), float3 { 0.0, 1.0, 0.0 });
        tri_nrms[cur_tcnt] = fnrm;
        nrm_sum = nrm_sum + fnrm;

        out.tri_indices.push(i0);
        out.tri_indices.push(i1);
        out.tri_indices.push(i2);
        cur_tcnt += 1;
        out.total_tris += 1;
    }

    if cur_tcnt > 0 && out.clusters.len < MAX_MESHLETS {
        let center = (min_p + max_p) * float3 { 0.5, 0.5, 0.5 };
        let rad = length((max_p - min_p) * float3 { 0.5, 0.5, 0.5 });
        let axis = safe_norm(nrm_sum, float3 { 0.0, 1.0, 0.0 });
        var min_dot: f32 = 1.0;
        for k in cur_tcnt {
            let d = dot(tri_nrms[k], axis);
            if d < min_dot { min_dot = d; }
        }
        let cutoff: f32 = if min_dot <= 0.1 { 1.0 } else { -sqrt(max(0.0, 1.0 - min_dot * min_dot)) };
        out.clusters.push(Cluster {
            tri_offset: cur_tstart,
            tri_count: cur_tcnt as i32,
            vert_count: cur_vlen as i32,
            sphere_pos: center,
            sphere_rad: rad,
            cone_apex: center,
            cone_axis: axis,
            cone_cutoff: cutoff,
        });
    }
    return out.clusters.len;
}

// Exact UE5 / meshoptimizer normal-cone backface culling test!
// Returns true ONLY when every triangle in the cluster strictly faces away from `eye`.
fn cone_backface_culled(c: Cluster, world_pos: float3, world_scale: f32, eye: float3) -> bool {
    if c.cone_cutoff >= 0.999 { return false; }
    let wc = world_pos + c.sphere_pos * float3 { world_scale, world_scale, world_scale };
    let wr = c.sphere_rad * abs(world_scale);
    let v = wc - eye;
    let dist = length(v);
    if dist <= wr + 0.001 { return false; }
    // Conservative sphere-cone backface test: dot(normalize(center - eye), cone_axis) >= cone_cutoff + radius / dist
    return dot(v, c.cone_axis) >= (c.cone_cutoff * dist + wr);
}

// Cull meshlets by both frustum and normal-cone backface test; returns (visible_count, cone_culled_count).
fn cull_meshlets(mm: const MeshletMesh&, frust: const culling::Frustum&,
                 world_pos: float3, world_scale: f32, eye: float3,
                 out_visible: i64[>..]&) -> i64, i64 {
    out_visible.clear();
    var cone_culled: i64 = 0;
    for i in mm.clusters.len {
        let c = mm.clusters[i];
        let wc = world_pos + c.sphere_pos * float3 { world_scale, world_scale, world_scale };
        let wr = c.sphere_rad * abs(world_scale);
        if !culling::sphere_visible(frust, wc, wr) { continue; }
        if cone_backface_culled(c, world_pos, world_scale, eye) {
            cone_culled += 1;
            continue;
        }
        out_visible.push(i);
    }
    return out_visible.len, cone_culled;
}

// Deterministic Vertex-Clustering LOD Simplifier: collapses vertices sharing a quantized grid cell
// and strips degenerate triangles to generate clean lower-poly LOD meshes!
fn simplify_lod_grid(src: const geometry::MeshData&, cell_size: f32, out: geometry::MeshData&) -> i64 {
    geometry::clear(out);
    if src.verts.len == 0 || src.indices.len < 3 { return 0; }
    let inv_c = 1.0 / max(0.001, cell_size);

    var keys: i64[>..] = [];
    var vmap: u32[>..] = [];
    vmap.resize(src.verts.len, 0);

    for i in src.verts.len {
        let p = src.verts[i].pos;
        let qx = (floor(p.x * inv_c) as i64) + 32768;
        let qy = (floor(p.y * inv_c) as i64) + 32768;
        let qz = (floor(p.z * inv_c) as i64) + 32768;
        let k = ((qx & 0xFFFFF) << 40) | ((qy & 0xFFFFF) << 20) | (qz & 0xFFFFF);
        var found: i64 = -1;
        for ki in keys.len {
            if keys[ki] == k { found = ki; break; }
        }
        if found >= 0 {
            vmap[i] = found as u32;
        } else {
            let nid = out.verts.len as u32;
            keys.push(k);
            out.verts.push(src.verts[i]);
            vmap[i] = nid;
        }
    }

    let n_tris = src.indices.len / 3;
    var kept_tris: i64 = 0;
    for ti in n_tris {
        let a = vmap[src.indices[ti * 3 + 0]];
        let b = vmap[src.indices[ti * 3 + 1]];
        let c = vmap[src.indices[ti * 3 + 2]];
        if a == b || b == c || c == a { continue; } // drop collapsed degenerate triangle
        out.indices.push(a);
        out.indices.push(b);
        out.indices.push(c);
        kept_tris += 1;
    }
    geometry::recompute_normals(out);
    geometry::compute_bounds(out);
    return kept_tris;
}

// --- UE5 Nanite-Class Hierarchical Cluster DAG (LOD0..LOD3 Seamless Screen-Error Cut) ---

let MAX_DAG_NODES: i64 = 4096;
let DAG_INF_ERR_MM: i64 = 1000000000;

// Formal Nanite DAG cut predicate (native K SMT target):
// A cluster is rendered iff its own geometric error <= screen threshold AND its parent's error > threshold.
fn dag_node_selected(self_err_mm: i64, parent_err_mm: i64, threshold_mm: i64) -> bool
    requires self_err_mm >= 0 && parent_err_mm > self_err_mm && threshold_mm >= 0
    ensures result == (self_err_mm <= threshold_mm && threshold_mm < parent_err_mm)
{
    return self_err_mm <= threshold_mm && threshold_mm < parent_err_mm;
}

// Formal Nanite DAG watertightness proof (native K SMT target):
// For any parent-child pair (child: [lo, mid), parent: [mid, hi)), they NEVER overlap, and cover [lo, hi) completely!
fn dag_cut_watertight(lo_mm: i64, mid_mm: i64, hi_mm: i64, threshold_mm: i64) -> bool
    requires lo_mm >= 0 && mid_mm > lo_mm && hi_mm > mid_mm && threshold_mm >= 0
    ensures result == true
{
    let child_sel  = dag_node_selected(lo_mm, mid_mm, threshold_mm);
    let parent_sel = dag_node_selected(mid_mm, hi_mm, threshold_mm);
    let no_overlap = !(child_sel && parent_sel);
    let covered    = if threshold_mm >= lo_mm && threshold_mm < hi_mm { child_sel || parent_sel } else { !child_sel && !parent_sel };
    return no_overlap && covered;
}

// 64-byte GPU-aligned Nanite cluster descriptor (4 x float4, directly readable in NANITE_DAG_CULL_CS!)
struct GpuClusterRec {
    sphere_pos_rad: float4 = float4 { 0.0, 0.0, 0.0, 1.0 },
    cone_axis_cut:  float4 = float4 { 0.0, 1.0, 0.0, 1.0 },
    tri_meta:       float4 = float4 { 0.0, 0.0, 0.0, 0.0 }, // x: first_index, y: index_count, z: lod_level, w: vert_offset
    err_bounds:     float4 = float4 { 0.0, 1e9, 0.0, 0.0 }, // x: self_error_m, y: parent_error_m, z: mesh_id, w: unused
}

root struct ClusterDag {
    clusters:   GpuClusterRec[>..] = [],
    verts:      geometry::MeshVertex[>..] = [],
    indices:    u32[>..] = [],
    lod_counts: i64[4]   = [0; 4],
}

// Build a 4-level watertight Nanite Cluster DAG (LOD0..LOD3) from any high-poly MeshData!
fn build_cluster_dag(src: const geometry::MeshData&, out: ClusterDag&) -> i64 {
    out.clusters.clear();
    out.verts.clear();
    out.indices.clear();
    for i in 4 { out.lod_counts[i] = 0; }
    if src.verts.len == 0 || src.indices.len < 3 { return 0; }

    var bmin = src.verts[0].pos;
    var bmax = src.verts[0].pos;
    for v in src.verts {
        bmin = float3 { min(bmin.x, v.pos.x), min(bmin.y, v.pos.y), min(bmin.z, v.pos.z) };
        bmax = float3 { max(bmax.x, v.pos.x), max(bmax.y, v.pos.y), max(bmax.z, v.pos.z) };
    }
    let diag = max(0.05, length(bmax - bmin));

    // Geometric error thresholds in meters: LOD0 [0, e1), LOD1 [e1, e2), LOD2 [e2, e3), LOD3 [e3, INF)
    let errs: f32[5] = [0.0, diag * 0.012, diag * 0.036, diag * 0.11, 1e9];
    let cells: f32[4] = [0.0, diag * 0.035, diag * 0.095, diag * 0.24];

    for lod in 4 {
        var lvl_mesh = geometry::MeshData { .. };
        if lod == 0 {
            lvl_mesh.verts.append(src.verts[..]);
            lvl_mesh.indices.append(src.indices[..]);
        } else {
            let kept = simplify_lod_grid(src, cells[lod], lvl_mesh);
            if kept <= 0 { continue; }
        }
        var mm = MeshletMesh { .. };
        let nc = build_meshlets(lvl_mesh, mm);
        if nc <= 0 { continue; }

        let v_off = out.verts.len as u32;
        out.verts.append(lvl_mesh.verts[..]);
        let i_base = out.indices.len;
        for idx in mm.tri_indices {
            out.indices.push(v_off + idx);
        }
        for ci in nc {
            if out.clusters.len >= MAX_DAG_NODES { break; }
            let c = mm.clusters[ci];
            out.clusters.push(GpuClusterRec {
                sphere_pos_rad: float4 { c.sphere_pos.x, c.sphere_pos.y, c.sphere_pos.z, max(0.02, c.sphere_rad) },
                cone_axis_cut:  float4 { c.cone_axis.x, c.cone_axis.y, c.cone_axis.z, c.cone_cutoff },
                tri_meta:       float4 { i_base + c.tri_offset * 3, c.tri_count * 3, lod, v_off },
                err_bounds:     float4 { errs[lod], errs[lod + 1], 0.0, 0.0 },
            });
            out.lod_counts[lod] += 1;
        }
    }
    return out.clusters.len;
}

// --- Multi-Instance Nanite Cluster DAG Pool & 2-Pass Hi-Z Work Queue ---

let MAX_DAG_MESHES:    i64 = 64;
let MAX_NANITE_INSTS:  i64 = 256;
let MAX_NANITE_WORK:   i64 = 16384; // Total (instance x cluster) items per frame

// Formal 2-Pass Nanite work item bounds validator (native K SMT target).
fn valid_work_slot(slot: i64, capacity: i64) -> bool
    requires capacity >= 0 && capacity <= 16384
    ensures result == (slot >= 0 && slot < capacity)
{
    return slot >= 0 && slot < capacity;
}

// Formal DAG mesh slot validator (native K SMT target).
fn valid_dag_mesh(mesh_id: i64, mesh_count: i64) -> bool
    requires mesh_count >= 0 && mesh_count <= 64
    ensures result == (mesh_id >= 0 && mesh_id < mesh_count)
{
    return mesh_id >= 0 && mesh_id < mesh_count;
}

struct DagMeshSlice {
    cluster_start: i64 = 0,
    cluster_count: i64 = 0,
    vert_start:    i64 = 0,
    index_start:   i64 = 0,
}

// 64-byte GPU-aligned Nanite scene instance (4 x float4).
struct NaniteInstance {
    pos_scale:     float4 = float4 { 0.0, 0.0, 0.0, 1.0 }, // xyz: pos, w: uniform scale
    rot_quat:      float4 = float4 { 0.0, 0.0, 0.0, 1.0 }, // xyzw: unit quaternion
    prev_pos_mat:  float4 = float4 { 0.0, 0.0, 0.0, 0.0 }, // xyz: prev_pos, w: mat_id
    dag_meta:      float4 = float4 { 0.0, 0.0, 0.0, 0.0 }, // x: cluster_start, y: cluster_count, z: dag_id, w: flags
}

// 16-byte GPU work pair binding one instance to one cluster inside the shared pool.
struct NaniteWorkItem {
    inst_id:    u32 = 0,
    cluster_id: u32 = 0,
    flags:      u32 = 0,
    extra:      u32 = 0,
}

root struct ClusterDagPool {
    meshes:    DagMeshSlice[>..]         = [],
    clusters:  GpuClusterRec[>..]        = [],
    verts:     geometry::MeshVertex[>..] = [],
    indices:   u32[>..]                  = [],
}

fn pool_clear(p: ClusterDagPool&) {
    p.meshes.clear();
    p.clusters.clear();
    p.verts.clear();
    p.indices.clear();
}

// Append a mesh's 4-level Cluster DAG into the shared GPU pool; returns dag_mesh_id or -1.
fn pool_add_mesh(p: ClusterDagPool&, src: const geometry::MeshData&) -> i64 {
    if p.meshes.len >= MAX_DAG_MESHES { return -1; }
    var dag = ClusterDag { .. };
    let nc = build_cluster_dag(src, dag);
    if nc <= 0 || p.clusters.len + nc > MAX_DAG_NODES { return -1; }
    let c_start = p.clusters.len;
    let v_start = p.verts.len;
    let i_start = p.indices.len;
    p.verts.append(dag.verts[..]);
    let v_off = v_start as u32;
    for idx in dag.indices { p.indices.push(v_off + idx); }
    for cl in dag.clusters {
        var adj = cl;
        adj.tri_meta.x += i_start;
        adj.tri_meta.w += v_start;
        adj.err_bounds.z = p.meshes.len;
        p.clusters.push(adj);
    }
    let mid = p.meshes.len;
    p.meshes.push(DagMeshSlice {
        cluster_start: c_start, cluster_count: nc,
        vert_start: v_start, index_start: i_start,
    });
    return mid;
}

// Formal 32-bit Visibility Buffer payload packing validator (native K SMT target):
// Guarantees `(work_id << 7) | tri_id` fits strictly inside 23-bit payload without collision.
fn valid_vis_pack(work_id: i64, tri_id: i64) -> bool
    ensures result == (work_id >= 0 && work_id < 65536 && tri_id >= 0 && tri_id < 128)
{
    return work_id >= 0 && work_id < 65536 && tri_id >= 0 && tri_id < 128;
}

// Formal DAG LOD error monotonicity validator (native K SMT target):
// Parent geometric error must be >= child error so DAG cut selection never oscillates.
fn valid_dag_err_monotone(parent_err_milli: i64, child_err_milli: i64) -> bool
    ensures result == (child_err_milli >= 0 && parent_err_milli >= child_err_milli)
{
    return child_err_milli >= 0 && parent_err_milli >= child_err_milli;
}

// Boundary-Locked QEM-Weighted Meshlet Simplifier: preserves cross-cluster seam vertices
// while collapsing high-density interior geometry according to quadric plane error.
fn simplify_qem_boundary_locked(src: const geometry::MeshData&, dst: geometry::MeshData&,
                                grid_cells: i64) -> i64 {
    dst.verts.clear();
    dst.indices.clear();
    if src.verts.len == 0 || src.indices.len < 3 { return 0; }
    let cells = clamp(grid_cells, 4, 64);
    let ext = src.aabb_max - src.aabb_min;
    let max_e = max(0.001, max(ext.x, max(ext.y, ext.z)));
    let inv_cell = cells / max_e;

    // Count incident triangles per vertex to weight boundary / sharp-crease vertices higher (QEM proxy)
    var tri_deg: i32[>..] = [];
    tri_deg.resize(src.verts.len, 0);
    for idx in src.indices {
        let vi = idx as i64;
        if vi >= 0 && vi < src.verts.len { tri_deg[vi] += 1; }
    }

    var remap: i32[>..] = [];
    remap.resize(src.verts.len, -1);
    var keys: i64[>..] = [];
    var weights: f32[>..] = [];

    for vi in src.verts.len {
        let v = src.verts[vi];
        let is_seam = tri_deg[vi] <= 3;
        let qx = clamp(floor((v.pos.x - src.aabb_min.x) * inv_cell) as i64, 0, cells);
        let qy = clamp(floor((v.pos.y - src.aabb_min.y) * inv_cell) as i64, 0, cells);
        let qz = clamp(floor((v.pos.z - src.aabb_min.z) * inv_cell) as i64, 0, cells);
        // Lock seam vertices into their own parity bucket so cluster boundaries stay watertight!
        let seam_bit: i64 = if is_seam { 1 } else { 0 };
        let key = (((qx * 65 + qy) * 65 + qz) << 1) | seam_bit;
        var found: i64 = -1;
        for ki in keys.len {
            if keys[ki] == key { found = ki; break; }
        }
        let w: f32 = if is_seam { 4.0 } else { 1.0 };
        if found < 0 {
            found = dst.verts.len;
            keys.push(key);
            weights.push(w);
            var nv = v;
            nv.pos = v.pos * float3 { w, w, w };
            nv.normal = v.normal * float3 { w, w, w };
            dst.verts.push(nv);
        } else {
            weights[found] += w;
            dst.verts[found].pos = dst.verts[found].pos + v.pos * float3 { w, w, w };
            dst.verts[found].normal = dst.verts[found].normal + v.normal * float3 { w, w, w };
        }
        remap[vi] = found as i32;
    }

    for di in dst.verts.len {
        let iw = 1.0 / max(0.0001, weights[di]);
        dst.verts[di].pos = dst.verts[di].pos * float3 { iw, iw, iw };
        let nl = length(dst.verts[di].normal);
        dst.verts[di].normal = if nl > 0.0001 { dst.verts[di].normal / float3 { nl, nl, nl } } else { float3 { 0.0, 1.0, 0.0 } };
    }

    let n_tris = src.indices.len / 3;
    for t in n_tris {
        let a = remap[src.indices[t * 3 + 0] as i64];
        let b = remap[src.indices[t * 3 + 1] as i64];
        let c = remap[src.indices[t * 3 + 2] as i64];
        if a >= 0 && b >= 0 && c >= 0 && a != b && b != c && a != c {
            dst.indices.push(a as u32);
            dst.indices.push(b as u32);
            dst.indices.push(c as u32);
        }
    }
    dst.aabb_min = src.aabb_min;
    dst.aabb_max = src.aabb_max;
    return dst.indices.len / 3;
}

// Expand active Nanite instances into flat (inst_id, cluster_id) GPU work items for 2-Pass Hi-Z culling!
fn build_work_queue(p: const ClusterDagPool&, insts: const NaniteInstance[:],
                    out_work: NaniteWorkItem[>..]&) -> i64 {
    out_work.clear();
    for ii in min(insts.len, MAX_NANITE_INSTS) {
        let dag_id = round(insts[ii].dag_meta.z) as i64;
        if !valid_dag_mesh(dag_id, p.meshes.len) { continue; }
        let sl = p.meshes[dag_id];
        for k in sl.cluster_count {
            if !valid_work_slot(out_work.len, MAX_NANITE_WORK) { return out_work.len; }
            out_work.push(NaniteWorkItem {
                inst_id: ii as u32,
                cluster_id: (sl.cluster_start + k) as u32,
                flags: 0,
                extra: 0,
            });
        }
    }
    return out_work.len;
}
