// Pure-K, KRun-safe Engine-Level AI Native Agent Protocol (MCP JSON-RPC 2.0 + Transactional Dry-Run).
// Game-agnostic tool registry & transaction state machine reusable by any KX game, editor, or headless runner.
namespace agent_protocol;

import std;

let MAX_TOOLS: i64 = 128;

let TX_IDLE:        i32 = 0;
let TX_DRY_RUNNING: i32 = 1;
let TX_COMMITTED:   i32 = 2;
let TX_ROLLED_BACK: i32 = 3;

let TX_OP_BEGIN:    i32 = 0;
let TX_OP_COMMIT:   i32 = 1;
let TX_OP_ROLLBACK: i32 = 2;

// Formally verified transactional state transition (returns next state in [0..3], or -1 if illegal).
// Guarantees commit/rollback can only finalize an active dry-run transaction and never double-commit.
fn next_tx_state(state: i32, op: i32) -> i32
    requires state >= 0 && state <= 3
    requires op >= 0 && op <= 2
    ensures result == -1 || (result >= 0 && result <= 3)
{
    if op == TX_OP_BEGIN {
        if state == TX_IDLE || state == TX_COMMITTED || state == TX_ROLLED_BACK {
            return TX_DRY_RUNNING;
        }
        return -1;
    }
    if op == TX_OP_COMMIT {
        if state == TX_DRY_RUNNING { return TX_COMMITTED; }
        return -1;
    }
    if op == TX_OP_ROLLBACK {
        if state == TX_DRY_RUNNING { return TX_ROLLED_BACK; }
        return -1;
    }
    return -1;
}

struct ToolSpec {
    name:        u8[64]  = [0; 64],
    name_len:    i64     = 0,
    desc:        u8[160] = [0; 160],
    desc_len:    i64     = 0,
    schema:      u8[256] = [0; 256],
    schema_len:  i64     = 0,
    handler_id:  i32     = 0,
    read_only:   bool    = false,
    supports_tx: bool    = true,
}

root struct ToolRegistry {
    tools:      ToolSpec[>..] = [],
    tx_state:   i32           = TX_IDLE,
    tx_branch:  i64           = -1,
    calls_ok:   i64           = 0,
    calls_fail: i64           = 0,
}

fn copy_fixed64(src: const u8[:], dst: u8[64]&) -> i64 {
    let n = if src.len < 64 { src.len } else { 64 };
    for i in n { dst[i] = src[i]; }
    for i in n..64 { dst[i] = 0; }
    return n;
}

fn copy_fixed160(src: const u8[:], dst: u8[160]&) -> i64 {
    let n = if src.len < 160 { src.len } else { 160 };
    for i in n { dst[i] = src[i]; }
    for i in n..160 { dst[i] = 0; }
    return n;
}

fn copy_fixed256(src: const u8[:], dst: u8[256]&) -> i64 {
    let n = if src.len < 256 { src.len } else { 256 };
    for i in n { dst[i] = src[i]; }
    for i in n..256 { dst[i] = 0; }
    return n;
}

fn eq_fixed64(buf: const u8[64]&, len: i64, s: const u8[:]) -> bool {
    if len != s.len { return false; }
    for i in len { if buf[i] != s[i] { return false; } }
    return true;
}

fn find_tool(reg: const ToolRegistry&, name: const u8[:]) -> i64 {
    for i in reg.tools.len {
        if eq_fixed64(reg.tools[i].name, reg.tools[i].name_len, name) { return i; }
    }
    return -1;
}

fn register_tool(reg: ToolRegistry&, name: const u8[:], desc: const u8[:],
                 schema_json: const u8[:], handler_id: i32,
                 read_only: bool = false, supports_tx: bool = true) -> bool {
    if name.len == 0 || reg.tools.len >= MAX_TOOLS || find_tool(reg, name) >= 0 { return false; }
    var spec = ToolSpec { handler_id: handler_id, read_only: read_only, supports_tx: supports_tx, .. };
    spec.name_len = copy_fixed64(name, spec.name);
    spec.desc_len = copy_fixed160(desc, spec.desc);
    spec.schema_len = copy_fixed256(schema_json, spec.schema);
    reg.tools.push(spec);
    return true;
}

fn register_core_engine_tools(reg: ToolRegistry&) {
    let _ = register_tool(reg, "engine.inspect_metrics",
        "Return rolling CPU/GPU frame timings, percentiles, and upload/cull telemetry",
        "{\"type\":\"object\",\"properties\":{}}", 1, true, false);
    let _ = register_tool(reg, "engine.step_sim",
        "Advance deterministic world simulation by N fixed ticks",
        "{\"type\":\"object\",\"properties\":{\"ticks\":{\"type\":\"integer\",\"default\":1}}}", 2, false, true);
    let _ = register_tool(reg, "engine.state_hash",
        "Compute deterministic 64-bit world state hash for replay/lockstep verification",
        "{\"type\":\"object\",\"properties\":{}}", 3, true, false);
    let _ = register_tool(reg, "engine.tx_begin",
        "Fork an incremental snapshot branch for transactional dry-run authoring",
        "{\"type\":\"object\",\"properties\":{}}", 4, false, false);
    let _ = register_tool(reg, "engine.tx_commit",
        "Commit the active dry-run transaction after invariant & budget checks pass",
        "{\"type\":\"object\",\"properties\":{}}", 5, false, false);
    let _ = register_tool(reg, "engine.tx_rollback",
        "Rollback the active dry-run transaction to the forked snapshot state",
        "{\"type\":\"object\",\"properties\":{}}", 6, false, false);
    let _ = register_tool(reg, "engine.eqs_query",
        "Run a generic spatial EQS query and return ranked candidate coordinates",
        "{\"type\":\"object\",\"properties\":{\"center\":{\"type\":\"array\"},\"radius\":{\"type\":\"number\"}}}", 7, true, false);
    let _ = register_tool(reg, "engine.list_types",
        "List all compile-time reflected structs registered in KX ClassDB TypeRegistry",
        "{\"type\":\"object\",\"properties\":{}}", 8, true, false);
    let _ = register_tool(reg, "engine.type_schema",
        "Emit JSON Schema for a reflected engine or game struct by type name",
        "{\"type\":\"object\",\"properties\":{\"type\":{\"type\":\"string\"}},\"required\":[\"type\"]}", 9, true, false);
    let _ = register_tool(reg, "engine.audit_ui",
        "Audit declarative Control UI tree for out-of-bounds, clipped, or overlapping controls",
        "{\"type\":\"object\",\"properties\":{\"width\":{\"type\":\"number\"},\"height\":{\"type\":\"number\"}}}", 10, true, false);
    let _ = register_tool(reg, "engine.compile_surface_shader",
        "Validate and compile a sandboxed Godot-style GLSL surface shader snippet",
        "{\"type\":\"object\",\"properties\":{\"snippet\":{\"type\":\"string\"}},\"required\":[\"snippet\"]}", 11, true, false);
}

// Wave 14 Z4: Register 14 first-class UE5 / AI-Native MCP tools (handler_id 12..25 -> 25 total MCP tools!).
fn register_ue5_ai_tools(reg: ToolRegistry&) {
    let _ = register_tool(reg, "engine.inspect_capabilities",
        "Describe KX engine version, total MCP tools, ClassDB reflected schemas, and AI-Native IR v2 support",
        "{\"type\":\"object\",\"properties\":{}}", 12, true, false);
    let _ = register_tool(reg, "engine.load_world_ir",
        "Parse and load a declarative .kxworld IR v2 JSON document into the live AI session world",
        "{\"type\":\"object\",\"properties\":{\"world_json\":{\"type\":\"string\"}},\"required\":[\"world_json\"]}", 13, false, true);
    let _ = register_tool(reg, "engine.audit_world",
        "Run full static & gameplay self-diagnostics (quest DAG cycles, craft loops, GAS balance, cameras)",
        "{\"type\":\"object\",\"properties\":{}}", 14, true, false);
    let _ = register_tool(reg, "engine.run_playtest",
        "Run deterministic headless AI playtest over live World IR v2 gameplay blocks and return balance JSON",
        "{\"type\":\"object\",\"properties\":{\"ticks\":{\"type\":\"integer\",\"default\":64}}}", 15, true, false);
    let _ = register_tool(reg, "engine.set_time_of_day",
        "Evaluate 24h solar ephemeris, sun direction, color temperature, and cloud shadow state",
        "{\"type\":\"object\",\"properties\":{\"time_sec\":{\"type\":\"integer\"},\"cloud_cover\":{\"type\":\"number\"}}}", 16, false, true);
    let _ = register_tool(reg, "engine.set_post_grade",
        "Blend a spatial PostProcessVolume filmic color grade (temperature, contrast, saturation) at cam_pos",
        "{\"type\":\"object\",\"properties\":{\"temperature\":{\"type\":\"number\"},\"contrast\":{\"type\":\"number\"},\"saturation\":{\"type\":\"number\"}}}", 17, false, true);
    let _ = register_tool(reg, "engine.slice_mesh_preview",
        "Slice a 3D procedural box mesh by an arbitrary plane and return watertight pos/neg/cap triangle counts",
        "{\"type\":\"object\",\"properties\":{\"plane_y\":{\"type\":\"number\",\"default\":0.0}}}", 18, true, false);
    let _ = register_tool(reg, "engine.simulate_ballistics",
        "Simulate RK2 ballistic flight and resolve surface impact (ricochet, penetrate, or stop)",
        "{\"type\":\"object\",\"properties\":{\"speed\":{\"type\":\"number\"},\"grazing_deg\":{\"type\":\"number\"},\"thickness\":{\"type\":\"number\"}}}", 19, true, false);
    let _ = register_tool(reg, "engine.eval_narrative",
        "Evaluate prerequisite-gated quest objective progression and terminal monotonicity",
        "{\"type\":\"object\",\"properties\":{\"steps\":{\"type\":\"integer\",\"default\":2}}}", 20, true, false);
    let _ = register_tool(reg, "engine.eval_crafting",
        "Validate two-phase atomic multi-ingredient crafting with zero-deduction rollback on shortage",
        "{\"type\":\"object\",\"properties\":{\"iron\":{\"type\":\"integer\"},\"wood\":{\"type\":\"integer\"}}}", 21, true, false);
    let _ = register_tool(reg, "engine.eval_gas_ability",
        "Activate a GAS ability with resource cost, cooldown, and periodic DOT simulation",
        "{\"type\":\"object\",\"properties\":{\"resource\":{\"type\":\"integer\"},\"cost\":{\"type\":\"integer\"}}}", 22, true, false);
    let _ = register_tool(reg, "engine.eval_squad_tactics",
        "Compute AI tactical squad formation slots and flanking orders against a threat coordinate",
        "{\"type\":\"object\",\"properties\":{\"members\":{\"type\":\"integer\"},\"threat\":{\"type\":\"array\"}}}", 23, true, false);
    let _ = register_tool(reg, "engine.compile_node_graph",
        "Validate acyclicity and compile a declarative 2D material node graph into GPU Material VM bytecode",
        "{\"type\":\"object\",\"properties\":{\"r\":{\"type\":\"number\"},\"g\":{\"type\":\"number\"},\"b\":{\"type\":\"number\"}}}", 24, true, false);
    let _ = register_tool(reg, "engine.export_usd",
        "Export the active session world into OpenUSD #usda 1.0 ASCII format with round-trip verification",
        "{\"type\":\"object\",\"properties\":{}}", 25, true, false);
    // Wave 15 AA6: 5 more first-class UE5.5 / AI-Native MCP tools (handler_id 26..30 -> 30 total MCP tools!)
    let _ = register_tool(reg, "engine.set_het_volume",
        "Configure heterogeneous smoke/fire voxel volume and evaluate Beer-Lambert transmittance + blackbody glow",
        "{\"type\":\"object\",\"properties\":{\"density\":{\"type\":\"number\"},\"temp_k\":{\"type\":\"number\"}}}", 26, false, true);
    let _ = register_tool(reg, "engine.eval_restir_lights",
        "Run UE5.5 MegaLights ReSTIR DI reservoir importance sampling over N dynamic point lights",
        "{\"type\":\"object\",\"properties\":{\"lights\":{\"type\":\"integer\",\"default\":128},\"candidates\":{\"type\":\"integer\",\"default\":16}}}", 27, true, false);
    let _ = register_tool(reg, "engine.eval_facial_lipsync",
        "Evaluate 52-channel FACS emotion preset and real-time audio-to-viseme lip-sync weights",
        "{\"type\":\"object\",\"properties\":{\"emotion\":{\"type\":\"integer\",\"default\":1},\"rms\":{\"type\":\"number\",\"default\":0.25}}}", 28, true, false);
    let _ = register_tool(reg, "engine.diff_world_ir",
        "Compute semantic scene diff against baseline world with destructive-drop safety warnings",
        "{\"type\":\"object\",\"properties\":{}}", 29, true, false);
    let _ = register_tool(reg, "engine.serialize_world_ir",
        "Serialize active .kxworld IR v2 to portable JSON and verify lossless parse round-trip",
        "{\"type\":\"object\",\"properties\":{}}", 30, true, false);
    // Wave 16 AB6: 5 more UE5.5 + AI-Native MCP tools (handler_id 31..35 -> 35 total MCP tools!)
    let _ = register_tool(reg, "engine.eval_surface_cards",
        "Bake 6-face orthogonal Lumen Mesh Surface Cards and sample cached indirect diffuse radiance",
        "{\"type\":\"object\",\"properties\":{\"sun_y\":{\"type\":\"number\",\"default\":0.85}}}", 31, true, false);
    let _ = register_tool(reg, "engine.step_asset_streamer",
        "Step async Nanite/texture residency streamer with strict VRAM/IO budgets and pinned-safe LRU eviction",
        "{\"type\":\"object\",\"properties\":{\"vram_kb\":{\"type\":\"integer\",\"default\":512},\"io_kb\":{\"type\":\"integer\",\"default\":512}}}", 32, true, false);
    let _ = register_tool(reg, "engine.raycast_deformable_mesh",
        "Deform a TriMesh vertex, execute zero-alloc bottom-up BVH refit, and run exact Moller-Trumbore raycast",
        "{\"type\":\"object\",\"properties\":{\"lift_y\":{\"type\":\"number\",\"default\":1.5}}}", 33, true, false);
    let _ = register_tool(reg, "engine.stream_audio_adpcm",
        "Encode/decode 4:1 IMA-ADPCM audio block and stream through zero-underflow ring buffer",
        "{\"type\":\"object\",\"properties\":{\"samples\":{\"type\":\"integer\",\"default\":64}}}", 34, true, false);
    let _ = register_tool(reg, "engine.run_ai_director",
        "Step L4D-style dynamic pacing director and run monotone coordinate-search exposure/LOD auto-tuner",
        "{\"type\":\"object\",\"properties\":{\"hp_pct\":{\"type\":\"integer\",\"default\":45},\"luma_pct\":{\"type\":\"integer\",\"default\":18}}}", 35, true, false);
    // Wave 17 AC6: 5 more UE5.5 + AI-Native MCP tools (handler_id 36..40 -> 40 total MCP tools!)
    let _ = register_tool(reg, "engine.eval_substrate_slab",
        "Evaluate UE5.5 Substrate vertical 2-slab layering, Airy thin-film iridescence RGB & anisotropic roughness",
        "{\"type\":\"object\",\"properties\":{\"film_nm\":{\"type\":\"integer\",\"default\":420},\"ndotv\":{\"type\":\"number\",\"default\":0.65}}}", 36, true, false);
    let _ = register_tool(reg, "engine.step_anim_dynamics",
        "Step AnimDynamics/RBAN secondary bone chain with distance constraints, angular cone limits & sphere push-out",
        "{\"type\":\"object\",\"properties\":{\"bones\":{\"type\":\"integer\",\"default\":8},\"wind_x\":{\"type\":\"number\",\"default\":4.0}}}", 37, true, false);
    let _ = register_tool(reg, "engine.dispatch_gameplay_cue",
        "Route Burst-throttled & ref-counted WhileActive GameplayCue events with zero orphan effect leaks",
        "{\"type\":\"object\",\"properties\":{\"tag\":{\"type\":\"integer\",\"default\":101},\"dist\":{\"type\":\"number\",\"default\":10.0}}}", 38, true, false);
    let _ = register_tool(reg, "engine.plan_nav_hpa",
        "Plan hierarchical HPA* cross-region path with dynamic Off-Mesh Jump/Zipline traversal links",
        "{\"type\":\"object\",\"properties\":{\"use_zipline\":{\"type\":\"integer\",\"default\":1}}}", 39, true, false);
    let _ = register_tool(reg, "engine.step_movie_queue",
        "Enqueue and step deterministic Movie Render Queue (MRQ) warm-up gated multi-AOV offline capture",
        "{\"type\":\"object\",\"properties\":{\"frames\":{\"type\":\"integer\",\"default\":2},\"warmup\":{\"type\":\"integer\",\"default\":2}}}", 40, true, false);
    // Wave 18 AD6: 5 more UE5.5 + AI-Native MCP tools (handler_id 41..45 -> 45 total MCP tools!)
    let _ = register_tool(reg, "engine.eval_accessibility",
        "Evaluate WCAG 2.1 contrast ratio audit and Vienot/Machado CVD colorblind transform RGB",
        "{\"type\":\"object\",\"properties\":{\"cvd_mode\":{\"type\":\"integer\",\"default\":1},\"strength\":{\"type\":\"number\",\"default\":1.0}}}", 41, true, false);
    let _ = register_tool(reg, "engine.eval_control_rig",
        "Evaluate declarative Control Rig VM bytecode (Aim, SpaceSwitch, GroundClamp, TwistDist) on bone poses",
        "{\"type\":\"object\",\"properties\":{\"ground_y\":{\"type\":\"number\",\"default\":0.0},\"twist\":{\"type\":\"number\",\"default\":1.2}}}", 42, true, false);
    let _ = register_tool(reg, "engine.step_debris_pool",
        "Step Chaos Debris Sleep & Recycling budget pool with hysteresis sleeping and blast-radius waking",
        "{\"type\":\"object\",\"properties\":{\"budget\":{\"type\":\"integer\",\"default\":4},\"spawn\":{\"type\":\"integer\",\"default\":6}}}", 43, true, false);
    let _ = register_tool(reg, "engine.eval_attr_aggregator",
        "Evaluate GAS multi-layer attribute aggregator (Base/Add/Mul/Override/Clamp) and zero-drift source dispel",
        "{\"type\":\"object\",\"properties\":{\"base\":{\"type\":\"integer\",\"default\":100000},\"add\":{\"type\":\"integer\",\"default\":20000}}}", 44, true, false);
    let _ = register_tool(reg, "engine.gather_rep_graph",
        "Run UE5 Replication Graph Always/SpatialGrid2D/Dormant actor gathering under per-connection tick budget",
        "{\"type\":\"object\",\"properties\":{\"budget\":{\"type\":\"integer\",\"default\":4},\"radius\":{\"type\":\"integer\",\"default\":1}}}", 45, true, false);
    // Wave 19 AE6: 5 more UE5.5 + AI-Native MCP tools (handler_id 46..50 -> 50 total MCP tools milestone!)
    let _ = register_tool(reg, "engine.eval_celestial_sky",
        "Evaluate nocturnal celestial sky state (lunar phase irradiance, geomagnetic Kp aurora & starfield visibility)",
        "{\"type\":\"object\",\"properties\":{\"sun_elev\":{\"type\":\"number\",\"default\":-15.0},\"kp\":{\"type\":\"integer\",\"default\":7}}}", 46, true, false);
    let _ = register_tool(reg, "engine.audit_mesh_uv",
        "Run Geometry Script auto box-projection UV unwrap, Gram-Schmidt tangents & watertight manifold mesh QA audit",
        "{\"type\":\"object\",\"properties\":{\"open_hole\":{\"type\":\"integer\",\"default\":0}}}", 47, true, false);
    let _ = register_tool(reg, "engine.step_audio_ducking",
        "Step SoundMix sidechain dialogue ducking envelope and priority-based concurrency voice stealing pool",
        "{\"type\":\"object\",\"properties\":{\"max_voices\":{\"type\":\"integer\",\"default\":2},\"dialogue\":{\"type\":\"integer\",\"default\":1}}}", 48, true, false);
    let _ = register_tool(reg, "engine.query_asset_registry",
        "Query AssetRegistry metadata index by asset kind, required/excluded tag bitmasks & bundle KB totals",
        "{\"type\":\"object\",\"properties\":{\"req_tags\":{\"type\":\"integer\",\"default\":1},\"excl_tags\":{\"type\":\"integer\",\"default\":4}}}", 49, true, false);
    let _ = register_tool(reg, "engine.eval_stream_sources",
        "Evaluate multi-observer World Partition StreamingSource union cell LOD states (FULL/HLOD/UNLOADED)",
        "{\"type\":\"object\",\"properties\":{\"drone_on\":{\"type\":\"integer\",\"default\":1}}}", 50, true, false);
    // KX v3.0 (Wave K): 15 AI-Native MCP v3.0 tools covering every KX v2.0 + v3.0 subsystem (handler_id 51..65 -> 65 total MCP tools!)
    let _ = register_tool(reg, "engine.rdg_inspect",
        "Compile Pure-K RDG graph, report dead-pass culling, transient VRAM aliasing savings %, and Graphics<->AsyncCompute fences",
        "{\"type\":\"object\",\"properties\":{\"profile\":{\"type\":\"string\",\"default\":\"desktop\"},\"w\":{\"type\":\"integer\",\"default\":1280},\"h\":{\"type\":\"integer\",\"default\":720}}}", 51, true, false);
    let _ = register_tool(reg, "engine.rdg_set_profile",
        "Switch active RDG quality profile between desktop (Ultra) and mobile (pruned pass graph)",
        "{\"type\":\"object\",\"properties\":{\"profile\":{\"type\":\"string\",\"default\":\"mobile\"}}}", 52, false, true);
    let _ = register_tool(reg, "engine.nanite_stream_stats",
        "Run out-of-core Streaming Nanite page fault + LRU eviction with guaranteed root-page fallback",
        "{\"type\":\"object\",\"properties\":{\"slots\":{\"type\":\"integer\",\"default\":2}}}", 53, true, false);
    let _ = register_tool(reg, "engine.bake_mesh_sdf",
        "Bake 8x8x8 3D Mesh Distance Field (MDF) brick for arbitrary geometry and query interior/exterior distances",
        "{\"type\":\"object\",\"properties\":{\"half_extent\":{\"type\":\"number\",\"default\":2.0}}}", 54, true, false);
    let _ = register_tool(reg, "engine.compile_material_glsl",
        "Compile declarative Material Graph DAG into native GLSL 450 source code and 64-bit variant signature hash",
        "{\"type\":\"object\",\"properties\":{\"r\":{\"type\":\"number\",\"default\":0.2},\"g\":{\"type\":\"number\",\"default\":0.8},\"b\":{\"type\":\"number\",\"default\":0.9}}}", 55, true, false);
    let _ = register_tool(reg, "engine.ddc_stats",
        "Query content-addressed Derived Data Cache (DDC) hit/miss stats, byte budget, and LRU eviction count",
        "{\"type\":\"object\",\"properties\":{\"budget_kb\":{\"type\":\"integer\",\"default\":256}}}", 56, true, false);
    let _ = register_tool(reg, "engine.usd_compose_stage",
        "Compose multi-layer OpenUSD Stage opinions using LIVRPS strongest-opinion wins semantics",
        "{\"type\":\"object\",\"properties\":{\"override_x\":{\"type\":\"number\",\"default\":9.0}}}", 57, true, false);
    let _ = register_tool(reg, "engine.ofpa_stream_radius",
        "Evaluate World Partition OFPA actor spatial streaming radius vs far HLOD proxy count",
        "{\"type\":\"object\",\"properties\":{\"radius\":{\"type\":\"number\",\"default\":50.0}}}", 58, true, false);
    let _ = register_tool(reg, "engine.sculpt_terrain",
        "Apply smoothstep terrain heightfield sculpt brush at (x, z, radius, delta) and report touched cells",
        "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\",\"default\":0.0},\"z\":{\"type\":\"number\",\"default\":0.0},\"radius\":{\"type\":\"number\",\"default\":4.0},\"delta\":{\"type\":\"number\",\"default\":1.5}}}", 59, false, true);
    let _ = register_tool(reg, "engine.motion_match_query",
        "Run AABB-accelerated PoseSearch Motion Matching query and report winning frame and pruned frame count",
        "{\"type\":\"object\",\"properties\":{\"target_x\":{\"type\":\"number\",\"default\":15.0}}}", 60, true, false);
    let _ = register_tool(reg, "engine.fabrik_solve",
        "Solve 4-joint pole-vector constrained FABRIK IK chain and report end-effector error in millimeters",
        "{\"type\":\"object\",\"properties\":{\"tx\":{\"type\":\"number\",\"default\":0.8},\"ty\":{\"type\":\"number\",\"default\":0.9}}}", 61, true, false);
    let _ = register_tool(reg, "engine.net_secure_status",
        "Exercise 64-client encrypted dedicated server session, replay-window rejection, and seamless travel epoch rotation",
        "{\"type\":\"object\",\"properties\":{\"clients\":{\"type\":\"integer\",\"default\":64}}}", 62, true, false);
    let _ = register_tool(reg, "engine.sky_lut_eval",
        "Evaluate UE5 Hillaire 2020 physical atmosphere optical transmittance RGB and dual-lobe cloud scattering phase",
        "{\"type\":\"object\",\"properties\":{\"alt_km\":{\"type\":\"number\",\"default\":0.5},\"cos_z\":{\"type\":\"number\",\"default\":0.5}}}", 63, true, false);
    let _ = register_tool(reg, "engine.crash_diag_export",
        "Record structured engine breadcrumbs and export fail-closed crash diagnostic JSON snapshot",
        "{\"type\":\"object\",\"properties\":{\"reason\":{\"type\":\"string\",\"default\":\"audit\"}}}", 64, true, false);
    let _ = register_tool(reg, "engine.cook_project",
        "Run BFS asset reachability tree-shaking, KXLZ block compression, and atomic PatchManifest verification",
        "{\"type\":\"object\",\"properties\":{\"payload_bytes\":{\"type\":\"integer\",\"default\":1024}}}", 65, true, false);
}

fn tx_begin(reg: ToolRegistry&, branch_id: i64) -> bool {
    let next_s = next_tx_state(reg.tx_state, TX_OP_BEGIN);
    if next_s < 0 { return false; }
    reg.tx_state = next_s;
    reg.tx_branch = branch_id;
    return true;
}

fn tx_commit(reg: ToolRegistry&) -> bool {
    let next_s = next_tx_state(reg.tx_state, TX_OP_COMMIT);
    if next_s < 0 { return false; }
    reg.tx_state = next_s;
    reg.tx_branch = -1;
    return true;
}

fn tx_rollback(reg: ToolRegistry&) -> i64, bool {
    let next_s = next_tx_state(reg.tx_state, TX_OP_ROLLBACK);
    if next_s < 0 { return -1, false; }
    let bid = reg.tx_branch;
    reg.tx_state = next_s;
    reg.tx_branch = -1;
    return bid, true;
}

// Render MCP `tools/list` JSON array directly from registered ToolSpecs.
fn render_tools_list_json(reg: const ToolRegistry&, out: u8[>..]&) {
    out.clear();
    out.push('[');
    for i in reg.tools.len {
        if i > 0 { out.push(','); }
        let t = reg.tools[i];
        out.append("{\"name\":\"");
        out.append(t.name[..t.name_len]);
        out.append("\",\"description\":\"");
        out.append(t.desc[..t.desc_len]);
        out.append("\",\"inputSchema\":");
        if t.schema_len > 0 { out.append(t.schema[..t.schema_len]); }
        else { out.append("{\"type\":\"object\",\"properties\":{}}"); }
        out.push('}');
    }
    out.push(']');
}

fn format_jsonrpc_result(id_raw: const u8[:], result_json: const u8[:], out: u8[>..]&) {
    out.clear();
    out.append("{\"jsonrpc\":\"2.0\",\"id\":");
    out.append(if id_raw.len > 0 { id_raw } else { "null" });
    out.append(",\"result\":");
    out.append(result_json);
    out.push('}');
}

fn format_jsonrpc_error(id_raw: const u8[:], code: i64, msg: const u8[:], out: u8[>..]&) {
    out.clear();
    out.append("{\"jsonrpc\":\"2.0\",\"id\":");
    out.append(if id_raw.len > 0 { id_raw } else { "null" });
    out.append(",\"error\":{\"code\":");
    format(out, code);
    out.append(",\"message\":\"");
    out.append(msg);
    out.append("\"}}");
}
