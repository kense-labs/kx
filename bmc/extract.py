"""Extract the unmodified K-generated C functions and checked runtime ops for CBMC."""
import re
import subprocess
from pathlib import Path

ROOT = Path(".bmc").resolve()
ROOT.mkdir(exist_ok=True)
PROBE = ROOT / "probe.c"

subprocess.run(
    ["k", "--stdlib", str(Path.cwd()), "-O0", "--no-bce", "-o", str(PROBE),
     "engine/tests/engine_tests.k"],
    check=True,
)
code = PROBE.read_text()


def unique(pattern: str):
    matches = list(re.finditer(pattern, code, re.M))
    if len({m.group(0) for m in matches}) != 1:
        raise SystemExit(f"Expected unique match for pattern: {pattern} (got {len(matches)})")
    return matches[0]


fn_terrain = unique(r"^static k_i64 (terrain_cell_index_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
fn_obj = unique(r"^static k_i64 (mesh_obj_parse_face_index_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
fn_net = unique(r"^static k_i64 (net_sync_parse_i64_field_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
ty_event = unique(r"^typedef struct (net_sync_Event_\w+) \1;\nstruct \1 \{\n(?:[^\n]*\n)*?^\};")
fn_valid = unique(r"^static uint8_t (net_sync_valid_event_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
fn_gltf = unique(r"^static k_i64 (gltf_parse_u32_token_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
ty_udp_hdr = unique(r"^typedef struct (net_udp_Header_\w+) \1;\nstruct \1 \{\n(?:[^\n]*\n)*?^\};")
fn_udp_read32 = unique(r"^static k_u32 (net_udp_read_u32_le_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
fn_udp_hdr = unique(r"^static net_udp_Header_\w+ (net_udp_decode_header_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
ty_glb_hdr = unique(r"^typedef struct (gltf_GlbHeader_\w+) \1;\nstruct \1 \{\n(?:[^\n]*\n)*?^\};")
fn_glb_read32 = unique(r"^static k_u32 (gltf_read_u32_le_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
fn_glb_hdr = unique(r"^static gltf_GlbHeader_\w+ (gltf_parse_glb_header_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
fn_select_lod = unique(r"^static k_i64 (culling_select_lod_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
fn_scene_slot = unique(r"^static uint8_t (scene_tree_validate_slot_gen_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
fn_nav_cell = unique(r"^static k_i64 (nav3d_layer_cell_index_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
fn_nav_mask = unique(r"^static uint8_t (nav3d_layer_mask_allows_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
fn_audio_route = unique(r"^static uint8_t (audio_bus_can_route_bus_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
fn_undo_step = unique(r"^static k_i64 (undo_redo_step_cursor_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
fn_proc_mode = unique(r"^static k_i64 (world_ir_parse_process_mode_code_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
fn_solid_flip = unique(r"^static k_u64 (solid_model_flip_directed_edge_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
fn_solid_closed = unique(r"^static uint8_t (solid_model_check_closed_manifold_edges_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
ty_glb_layout = unique(r"^typedef struct (solid_model_GlbLayout_\w+) \1;\nstruct \1 \{\n(?:[^\n]*\n)*?^\};")
fn_glb_layout = unique(r"^static solid_model_GlbLayout_\w+ (solid_model_validate_glb_layout_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")

if fn_obj.group(0).count("K_IDX(") < 2:
    raise SystemExit("Expected checked slice reads in mesh_obj_parse_face_index")
if fn_net.group(0).count("K_IDX(") < 4:
    raise SystemExit("Expected checked slice reads in net_sync_parse_i64_field")
if fn_gltf.group(0).count("K_IDX(") < 4:
    raise SystemExit("Expected checked slice reads in gltf_parse_u32_token")
if fn_udp_read32.group(0).count("K_IDX(") < 4:
    raise SystemExit("Expected checked slice reads in net_udp_read_u32_le")
if fn_glb_read32.group(0).count("K_IDX(") < 4:
    raise SystemExit("Expected checked slice reads in gltf_read_u32_le")
if fn_audio_route.group(0).count("K_IDX(") < 1:
    raise SystemExit("Expected checked slice reads in audio_bus_can_route_bus")
if fn_proc_mode.group(0).count("K_IDX(") < 40:
    raise SystemExit("Expected checked slice reads in world_ir_parse_process_mode_code")
if fn_solid_closed.group(0).count("K_IDX(") < 4:
    raise SystemExit("Expected checked slice reads in solid_model_check_closed_manifold_edges")

k_idx = unique(r"^#define K_IDX\(i, n, f, l\) \\\n.*\\\n.*").group(0)
k_add = unique(r"^static int64_t k_add_i64\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}").group(0)
k_sub = unique(r"^static int64_t k_sub_i64\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}").group(0)
k_mul = unique(r"^static int64_t k_mul_i64\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}").group(0)
k_neg = unique(r"^static int64_t k_neg_i64\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}").group(0)
k_div = unique(r"^#define k_div_i64\(a, b, f, l\) \\\n.*\\\n.*\\\n.*").group(0)
k_sub_u8 = unique(r"^#define k_sub_u8\(a, b\).*").group(0)
k_shl_u32 = unique(r"^#define k_shl_u32\(a, n\).*").group(0)
k_shr_u32 = unique(r"^#define k_shr_u32\(a, n\).*").group(0)
k_shl_u64 = unique(r"^#define k_shl_u64\(a, n\).*").group(0)
k_shr_u64 = unique(r"^#define k_shr_u64\(a, n\).*").group(0)

parts = [
    "/* Auto-extracted unmodified K-generated C for CBMC bounded model checking. */",
    "typedef int64_t k_i64;",
    "typedef uint32_t k_u32;",
    "typedef uint64_t k_u64;",
    "typedef k_i64 *r_i64;",
    "typedef struct { uint8_t *data; int64_t len; } sl_u8;",
    "typedef struct { k_i64 *data; int64_t len; } sl_i64;",
    "typedef struct { k_u64 *data; int64_t len; } sl_u64;",
    "typedef struct { const char *file; int line; } k_loc;",
    "#ifndef K_RANGE\n#define K_RANGE(v, lo, hi, t, f, l) (v)\n#endif",
    k_idx,
    k_sub_u8,
    k_shl_u32,
    k_shr_u32,
    k_shl_u64,
    k_shr_u64,
    k_div,
    k_add,
    k_sub,
    k_mul,
    k_neg,
    fn_terrain.group(0),
    fn_obj.group(0),
    fn_net.group(0),
    ty_event.group(0),
    fn_valid.group(0),
    fn_gltf.group(0),
    ty_udp_hdr.group(0),
    fn_udp_read32.group(0),
    fn_udp_hdr.group(0),
    ty_glb_hdr.group(0),
    fn_glb_read32.group(0),
    fn_glb_hdr.group(0),
    fn_select_lod.group(0),
    fn_scene_slot.group(0),
    fn_nav_cell.group(0),
    fn_nav_mask.group(0),
    fn_audio_route.group(0),
    fn_undo_step.group(0),
    fn_proc_mode.group(0),
    fn_solid_flip.group(0),
    fn_solid_closed.group(0),
    ty_glb_layout.group(0),
    fn_glb_layout.group(0),
    "#define k_terrain_cell_index " + fn_terrain.group(1),
    "#define k_obj_parse_face_index " + fn_obj.group(1),
    "#define k_net_parse_i64_field " + fn_net.group(1),
    "#define k_net_event_t " + ty_event.group(1),
    "#define k_net_valid_event " + fn_valid.group(1),
    "#define k_gltf_parse_u32_token " + fn_gltf.group(1),
    "#define k_udp_header_t " + ty_udp_hdr.group(1),
    "#define k_udp_decode_header " + fn_udp_hdr.group(1),
    "#define k_glb_header_t " + ty_glb_hdr.group(1),
    "#define k_gltf_parse_glb_header " + fn_glb_hdr.group(1),
    "#define k_culling_select_lod " + fn_select_lod.group(1),
    "#define k_scene_validate_slot_gen " + fn_scene_slot.group(1),
    "#define k_nav3d_layer_cell_index " + fn_nav_cell.group(1),
    "#define k_nav3d_layer_mask_allows " + fn_nav_mask.group(1),
    "#define k_audio_can_route_bus " + fn_audio_route.group(1),
    "#define k_undo_step_cursor " + fn_undo_step.group(1),
    "#define k_world_ir_parse_process_mode " + fn_proc_mode.group(1),
    "#define k_solid_check_closed " + fn_solid_closed.group(1),
    "#define k_glb_layout_t " + ty_glb_layout.group(1),
    "#define k_solid_validate_glb_layout " + fn_glb_layout.group(1),
]
(ROOT / "extracted.h").write_text("\n\n".join(parts) + "\n")
print("extracted:", fn_terrain.group(1), fn_obj.group(1), fn_net.group(1),
      fn_valid.group(1), fn_gltf.group(1), fn_udp_hdr.group(1),
      fn_glb_hdr.group(1), fn_select_lod.group(1), fn_scene_slot.group(1),
      fn_nav_cell.group(1), fn_nav_mask.group(1), fn_audio_route.group(1),
      fn_undo_step.group(1), fn_proc_mode.group(1), fn_solid_closed.group(1),
      fn_glb_layout.group(1))
