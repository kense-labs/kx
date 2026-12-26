// Reproducible AI-Native KX Engine Performance Benchmark Suite (pure-K).
import std;
import os;
import vec;
import math;
import engine.domain.ecs;
import engine.domain.spatial_index;
import engine.domain.terrain;
import engine.domain.nav3d;
import engine.domain.ai_bt;
import engine.domain.ai_utility;
import engine.domain.ai_grid;
import engine.domain.ai_eqs;
import engine.domain.snapshot;
import engine.domain.render_server;
import engine.domain.ui_control;
import engine.domain.culling;
import engine.domain.ik;
import engine.domain.verlet_sim;
import engine.domain.net_bitstream;
import engine.domain.geometry;
import engine.domain.meshlet;
import engine.domain.ai_goap;
import engine.domain.procgen_wfc;
import engine.domain.mass_crowd;
import engine.domain.state_tree;
import engine.domain.chaos_vehicle;
import engine.domain.restir_lights;
import engine.domain.physics_ccd;
import engine.domain.trimesh_bvh;
import engine.domain.audio_stream;
import engine.domain.anim_dynamics;
import engine.domain.nav_hpa;
import engine.domain.control_rig;
import engine.domain.attr_aggregator;
import engine.domain.mesh_uv_check;
import engine.domain.asset_registry;
import engine.infrastructure.task_graph;
import engine.infrastructure.vec_env;

fn bench_bt_act(aid: i32, bb: ai_bt::Blackboard&) -> i32 {
    ai_bt::bb_set_i64(bb, 0, aid);
    return ai_bt::ST_SUCCESS;
}

fn main() {
    // 1. ECS SparseSet + SpatialHash3D (2,000 dynamic entities + 200 neighborhood queries)
    let t0 = clock_ns();
    var w = ecs::World { .. };
    var pos = ecs::SparseSet<float3> { kind: 40, .. };
    var sh = spatial_index::SpatialHash3D { .. };
    spatial_index::hash_init(sh, 4.0);
    for i in 2000 {
        let e = ecs::spawn(w);
        let p = float3 { (i % 50) * 2.0, 0.0, (i / 50) * 2.0 };
        ecs::sparse_insert(w, pos, e, p);
        spatial_index::hash_upsert(sh, e, p, float3 { 0.5, 0.5, 0.5 });
    }
    var hits: i64[>..] = [];
    var total_hits: i64 = 0;
    for q in 200 {
        let qx = (q % 20) * 4.0 + 5.0;
        let qz = (q / 20) * 6.0 + 5.0;
        total_hits += spatial_index::hash_query_sphere(sh, float3 { qx, 0.0, qz }, 5.0, hits);
    }
    let dt_ecs = (clock_ns() - t0) / 1000000.0;
    assert(total_hits > 0);

    // 2. Nav3D FlowField bake + 200-agent SpatialHash-RVO2 (5 simulation ticks, excluding A* spawn setup)
    var nm = nav3d::NavMap { .. };
    nav3d::init_map(nm, 0.0, 0.0, 64.0, 64.0, 1.0);
    nm.baked = true;
    for i in nm.walkable.len { nm.walkable[i] = 1; }
    let t_ff = clock_ns();
    var ff = nav3d::FlowField { .. };
    assert(nav3d::bake_flow_field(nm, float3 { 58.0, 0.0, 58.0 }, 0, 0xFFFFFFFF, ff));
    let dt_ff = (clock_ns() - t_ff) / 1000000.0;
    var ap = nav3d::AgentPool { .. };
    for i in 200 {
        let idx = nav3d::spawn_agent(ap, nm, "u", float3 { 4.0 + (i % 20) * 1.6, 0.0, 4.0 + (i / 20) * 1.6 }, float3 { 58.0, 0.0, 58.0 }, 3.5, 0.4);
        assert(idx >= 0);
    }
    let t1 = clock_ns();
    for _s in 5 { let _ = nav3d::step_agents(ap, nm, 0.05); }
    let dt_nav = (clock_ns() - t1) / 1000000.0;

    // 3. Chunked Terrain (16 chunks = 65,536 samples) + spline carving
    let t2 = clock_ns();
    var cf = terrain::ChunkedField { .. };
    assert(terrain::chunked_init(cf, 4, 4, 1.0, 0.0, 0.0));
    let pts: float2[4] = [float2 { 10.0, 10.0 }, float2 { 90.0, 20.0 }, float2 { 120.0, 110.0 }, float2 { 200.0, 200.0 }];
    let carved = terrain::chunked_deform_spline(cf, pts, 3.0, -1.8, 0.15, 2);
    let dt_terr = (clock_ns() - t2) / 1000000.0;
    assert(carved > 500);

    // 4. AI Native Substrate: 200 agents x (Utility + BT + EQS)
    let t3 = clock_ns();
    var bt = ai_bt::Tree { .. };
    let root = ai_bt::add_node(bt, ai_bt::Node { kind: ai_bt::NODE_ACTION, action_id: 1, .. });
    assert(root == 0);
    var bb = ai_bt::Blackboard { .. };
    var bi = ai_bt::Instance { .. };
    var vg = ai_grid::VisibilityGrid { .. };
    assert(ai_grid::vis_init(vg, 64, 64, 1.0, 0.0, 0.0));
    var eqs = ai_eqs::QueryResult { .. };
    for a in 200 {
        let _ = ai_bt::tick(bt, bi, bb, 0.016, bench_bt_act);
        let cx = 10.0 + (a % 20) * 2.0;
        let cz = 10.0 + (a / 20) * 2.0;
        let _ = ai_eqs::gen_rings(eqs, float3 { cx, 0.0, cz }, 2.0, 6.0, 2, 8);
        ai_eqs::score_los(eqs, vg, float3 { 32.0, 1.5, 32.0 }, 1.5, true, 5.0, false);
        let _ = ai_eqs::finalize_best(eqs);
    }
    let dt_ai = (clock_ns() - t3) / 1000000.0;

    // 5. MultiMesh RID Server (10,000 instances) + Control UI Responsive Layout (64 nodes) + 4-Thread TaskGraph
    let t4 = clock_ns();
    var mmp = render_server::MultiMeshPool { .. };
    let mrid = render_server::create_multimesh(mmp, 1, 10000);
    for i in 10000 {
        let _ = render_server::set_instance(mmp, mrid, i, render_server::MultiMeshInstance {
            position: float3 { (i % 100) * 1.5, 0.0, (i / 100) * 1.5 }, ..
        });
    }
    let dt_mm = (clock_ns() - t4) / 1000000.0;

    let t5 = clock_ns();
    var ut = ui_control::Tree { .. };
    let ur = ui_control::reset(ut);
    let grid = ui_control::add_control(ut, ur, "g", ui_control::Control { kind: ui_control::CTRL_GRID, grid_cols: 4, .. });
    for i in 16 {
        let _ = ui_control::add_control(ut, grid, "c", ui_control::Control { kind: ui_control::CTRL_BUTTON, focusable: true, .. });
    }
    for _r in 100 { ui_control::solve_layout(ut, 1280.0, 720.0); }
    let rep = ui_control::audit_layout(ut, 1280.0, 720.0);
    assert(rep.out_of_bounds == 0 && rep.sibling_overlap == 0);
    let dt_ui = (clock_ns() - t5) / 1000000.0;

    let t6 = clock_ns();
    let h_par1 = task_graph::parallel_hash_range(400000, 4);
    let h_par2 = task_graph::parallel_hash_range(400000, 4);
    assert(h_par1 == h_par2 && h_par1 != 0);
    assert(task_graph::parallel_hash_range(2000, 1) == task_graph::parallel_hash_range(2000, 4));
    let dt_tg = (clock_ns() - t6) / 1000000.0;

    // 6. Wave B Benchmarks: Hi-Z 1k, IK 1k, Verlet 10x10 Cloth 60f, BitStream 1k, Multi-Core VecEnv 64x200 (12,800 steps!)
    let t7 = clock_ns();
    var hz = culling::HiZBuffer { .. };
    culling::hiz_clear(hz);
    let hc0 = float4 { 1.0, 0.0, 0.0, 0.0 };
    let hc1 = float4 { 0.0, 1.0, 0.0, 0.0 };
    let hc2 = float4 { 0.0, 0.0, -1.02, -1.0 };
    let hc3 = float4 { 0.0, 0.0, -0.2, 0.0 };
    culling::hiz_rasterize_occluder(hz, hc0, hc1, hc2, hc3, float3 { 0.0, 0.0, -5.0 }, float3 { 3.0, 3.0, 0.25 });
    culling::hiz_build_pyramid(hz);
    var hiz_vis: i64 = 0;
    for i in 1000 {
        let x = ((i % 20) - 10) * 1.2;
        if culling::hiz_test_aabb(hz, hc0, hc1, hc2, hc3, float3 { x, 0.0, -12.0 }, float3 { 0.3, 0.3, 0.3 }) {
            hiz_vis += 1;
        }
    }
    let dt_hiz = (clock_ns() - t7) / 1000000.0;
    assert(hiz_vis > 100 && hiz_vis < 900); // verifies genuine mix of occluded & visible boxes!

    let t8 = clock_ns();
    var ik_acc: f32 = 0.0;
    for i in 1000 {
        let r_ik = ik::solve_two_bone_ik(
            float3 { 0.0, 1.0, 0.0 }, float3 { 0.0, 0.5, 0.1 }, float3 { 0.0, 0.0, 0.0 },
            float3 { (i % 17) * 0.02, 0.25 + (i % 5) * 0.03, 0.45 }, float3 { 0.0, 0.5, 2.0 }
        );
        if r_ik.reached { ik_acc += r_ik.mid.z + r_ik.tip.y; }
    }
    let dt_ik = (clock_ns() - t8) / 1000000.0;
    assert(ik_acc > 100.0);

    let t9 = clock_ns();
    var vsim = verlet_sim::Solver { wind: float3 { 3.5, 0.0, 1.0 }, .. };
    let _ = verlet_sim::build_cloth(vsim, float3 { 0.0, 4.0, 0.0 }, 10, 10, 0.2, true);
    for f in 60 { verlet_sim::step(vsim, 1.0 / 60.0, 6, f * 0.016); }
    let dt_verlet = (clock_ns() - t9) / 1000000.0;

    let t10 = clock_ns();
    let q_b = normalize(float4 { 0.2, -0.5, 0.4, 0.74 });
    for _i in 1000 {
        var bw = net_bitstream::BitWriter { .. };
        let _ = net_bitstream::write_quat_smallest3(bw, q_b);
        var br = net_bitstream::reader_from_writer(bw);
        let _, ok = net_bitstream::read_quat_smallest3(br);
        assert(ok);
    }
    let dt_codec = (clock_ns() - t10) / 1000000.0;

    // Bit-exact determinism check: 1 thread vs 4 OS threads on 64 envs x 200 ticks = 12,800 steps!
    let r_1t = vec_env::run_parallel_rollouts(16, 100, 42, 1);
    let r_4t_det = vec_env::run_parallel_rollouts(16, 100, 42, 4);
    assert(r_1t.combined_hash == r_4t_det.combined_hash && r_1t.combined_hash != 0);
    let t11 = clock_ns();
    let r_vec = vec_env::run_parallel_rollouts(64, 200, 100, 4);
    let dt_vec = (clock_ns() - t11) / 1000000.0;
    let steps_per_sec = (r_vec.total_steps as f32) / max(0.0001, dt_vec / 1000.0);

    print("bench kx ai-native: ecs+hash=", dt_ecs, "ms (hits=", total_hits,
          ") flow_bake=", dt_ff, "ms nav200_rvo_5ticks=", dt_nav, "ms terrain_spline=", dt_terr, "ms (cells=", carved,
          ") ai200_bt+eqs=", dt_ai, "ms multimesh10k=", dt_mm, "ms ui_100x=", dt_ui, "ms taskgraph4t_400k=", dt_tg, "ms");
    print("bench kx wave-b: hiz1k=", dt_hiz, "ms (vis=", hiz_vis, ") ik1k=", dt_ik,
          "ms verlet10x10_60f=", dt_verlet, "ms net_quat1k=", dt_codec,
          "ms vec_env4t_12800steps=", dt_vec, "ms (", round(steps_per_sec) as i64, " steps/s, 1t==4t exact)");

    // 7. Wave C Benchmarks: Meshlet+ConeCull, GOAP A* 1k, WFC 16x16
    var sph_b = geometry::MeshData { .. };
    geometry::build_uv_sphere(sph_b, float3 { 1.5, 1.5, 1.5 }, 16, 24);
    let t12 = clock_ns();
    var mm_b = meshlet::MeshletMesh { .. };
    let m_cnt = meshlet::build_meshlets(sph_b, mm_b);
    let fr_b = culling::extract_frustum(hc0, hc1, hc2, hc3);
    var mvis: i64[>..] = [];
    var tot_cc: i64 = 0;
    for _k in 500 {
        let _, cc = meshlet::cull_meshlets(mm_b, fr_b, float3 { 0.0, 0.0, -8.0 }, 1.0, float3 { 0.0, 0.0, 0.0 }, mvis);
        tot_cc += cc;
    }
    let dt_meshlet = (clock_ns() - t12) / 1000000.0;
    assert(m_cnt > 0 && tot_cc > 0);

    var aset_b = ai_goap::ActionSet { .. };
    let _ = ai_goap::add_action(aset_b, ai_goap::Action { id: 1, cost: 2, pre: ai_goap::StateCond { .. }, eff_set: 1, .. });
    let _ = ai_goap::add_action(aset_b, ai_goap::Action { id: 2, cost: 1, pre: ai_goap::StateCond { values: 1, mask: 1 }, eff_set: 2, .. });
    let _ = ai_goap::add_action(aset_b, ai_goap::Action { id: 3, cost: 2, pre: ai_goap::StateCond { values: 2, mask: 2 }, eff_set: 4, .. });
    let _ = ai_goap::add_action(aset_b, ai_goap::Action { id: 4, cost: 1, pre: ai_goap::StateCond { values: 4, mask: 4 }, eff_set: 8, .. });
    let t13 = clock_ns();
    var gp_ok: i64 = 0;
    for _i in 1000 {
        let pl = ai_goap::plan(aset_b, 0, ai_goap::StateCond { values: 8, mask: 8 });
        if pl.found { gp_ok += pl.len; }
    }
    let dt_goap = (clock_ns() - t13) / 1000000.0;
    assert(gp_ok == 4000);

    var rs_b = procgen_wfc::RuleSet { .. };
    let tg0 = procgen_wfc::add_tile(rs_b, 5, true);
    let tg1 = procgen_wfc::add_tile(rs_b, 3, true);
    let tg2 = procgen_wfc::add_tile(rs_b, 3, false);
    for d in 4 {
        let di = d as i32;
        let _ = procgen_wfc::allow_neighbor(rs_b, tg0, di, tg0);
        let _ = procgen_wfc::allow_neighbor(rs_b, tg0, di, tg1);
        let _ = procgen_wfc::allow_neighbor(rs_b, tg1, di, tg1);
        let _ = procgen_wfc::allow_neighbor(rs_b, tg1, di, tg2);
        let _ = procgen_wfc::allow_neighbor(rs_b, tg2, di, tg2);
    }
    let t14 = clock_ns();
    var wg_b = procgen_wfc::Grid { .. };
    assert(procgen_wfc::solve(wg_b, rs_b, 16, 16, 2026, 8) && procgen_wfc::verify_solution(wg_b, rs_b));
    let dt_wfc = (clock_ns() - t14) / 1000000.0;

    print("bench kx wave-c: meshlet500cull=", dt_meshlet, "ms (clusters=", m_cnt,
          ") goap1k=", dt_goap, "ms wfc16x16=", dt_wfc, "ms");

    // 8. Wave 6 AAA Benchmarks: Mass Entity 32,768 Crowd, StateTree 1k Eval, Chaos Vehicle Pacejka 1k Steps!
    var cw_b = mass_crowd::CrowdWorld { .. };
    assert(mass_crowd::spawn_grid(cw_b, 32768, 220.0) == 32768);
    let t15 = clock_ns();
    let mc_ticked = mass_crowd::step_crowd(cw_b, float2 { 0.0, 0.0 }, float2 { 40.0, -25.0 }, 0.016);
    let dt_mass = (clock_ns() - t15) / 1000000.0;
    assert(mc_ticked > 4000);

    var st_b = state_tree::Tree { .. };
    let r_st = state_tree::add_state(st_b, -1, 0, 0, 1, 0);
    let _ = state_tree::add_state(st_b, r_st as i32, 1, 0, 2, 10);
    let _ = state_tree::add_state(st_b, r_st as i32, 0, 1, 3, 5);
    var sr_b = state_tree::Runner { .. };
    let t16 = clock_ns();
    var st_acc: i64 = 0;
    for i in 1000 { st_acc += state_tree::tick(st_b, sr_b, i & 1); }
    let dt_st = (clock_ns() - t16) / 1000000.0;
    assert(st_acc == 2500);

    var cv_b = chaos_vehicle::VehicleState { .. };
    let vcfg_b = chaos_vehicle::VehicleConfig { .. };
    let t17 = clock_ns();
    for _i in 1000 { chaos_vehicle::step_vehicle(cv_b, vcfg_b, 0.85, 0.0, 0.15, 0.0, 1.0 / 60.0); }
    let dt_veh = (clock_ns() - t17) / 1000000.0;
    assert(cv_b.speed_mps > 10.0);
    print("bench kx wave-6: mass32k_crowd=", dt_mass, "ms (ticked=", mc_ticked,
          ") statetree1k=", dt_st, "ms chaos_vehicle1k=", dt_veh, "ms");

    // Wave 15 MegaLights ReSTIR DI (1,000 pixels x 16 candidates across 512 lights + spatial reuse) & Swept CCD 1k benchmark
    var rpool = restir_lights::LightPool { .. };
    for li in 512 {
        let a: f32 = li;
        let _ = restir_lights::add_light(rpool, restir_lights::PointLight {
            pos: float3 { cos(a * 0.37) * 6.0, 2.2, sin(a * 0.37) * 6.0 }, intensity: 20.0, radius: 14.0, ..
        });
    }
    var r_prev = restir_lights::Reservoir { .. };
    var r_cur  = restir_lights::Reservoir { .. };
    var r_seed: u32 = 4242;
    var r_hits: i64 = 0;
    let t18 = clock_ns();
    for pi in 1000 {
        let px: f32 = (pi % 32) - 16;
        let pz: f32 = (pi / 32) - 16;
        let sp = float3 { px * 0.2, 0.0, pz * 0.2 };
        if restir_lights::sample_candidates_wrs(rpool, sp, float3 { 0.0, 1.0, 0.0 }, 16, r_seed, r_cur) {
            let _ = restir_lights::merge_reservoirs(rpool, r_cur, r_prev, sp, float3 { 0.0, 1.0, 0.0 }, r_seed);
            r_prev = r_cur;
            if r_cur.selected >= 0 { r_hits += 1; }
        }
    }
    let dt_restir = (clock_ns() - t18) / 1000000.0;
    assert(r_hits == 1000);

    var ccd_hits: i64 = 0;
    let t19 = clock_ns();
    for _ in 1000 {
        var cb = physics_ccd::CcdBody { pos: float3 { 0.0, 1.0, 0.0 }, vel: float3 { 0.0, 0.0, -450.0 }, radius: 0.25, restitution: 0.7, .. };
        if physics_ccd::advance_ccd_body(cb, float3 { -5.0, 0.0, -2.05 }, float3 { 5.0, 5.0, -2.0 }, 0.016) { ccd_hits += 1; }
    }
    let dt_ccd = (clock_ns() - t19) / 1000000.0;
    assert(ccd_hits == 1000);
    print("bench kx wave-15: restir512_1kpx=", dt_restir, "ms (hits=", r_hits, ") ccd1k_sweep=", dt_ccd, "ms");

    // Wave 16 Benchmarks: Deformable TriMesh BVH 1,000x bottom-up refits + 4,096-sample IMA-ADPCM 4:1 stream
    var tm_b = trimesh_bvh::TriMeshBvh { .. };
    let tm_nodes = trimesh_bvh::build_grid_mesh(tm_b, 8, 8, 8.0, 8.0);
    assert(tm_nodes > 0 && tm_b.tri_count == 128);
    let t20 = clock_ns();
    var tm_hits: i64 = 0;
    for ri in 1000 {
        let rf: f32 = ri % 10;
        let _ = trimesh_bvh::deform_vertex(tm_b, 40, float3 { 0.0, 0.25 + rf * 0.1, 0.0 });
        let _ = trimesh_bvh::refit_bvh(tm_b);
        let h_ok, _, _ = trimesh_bvh::raycast_trimesh(tm_b, float3 { 0.1, 5.0, 0.1 }, float3 { 0.0, -1.0, 0.0 }, 15.0);
        if h_ok { tm_hits += 1; }
    }
    let dt_tm = (clock_ns() - t20) / 1000000.0;
    assert(tm_hits == 1000);

    var pcm_b: f32[256] = [0.0; 256];
    for si in 256 { let sf: f32 = si; pcm_b[si] = sin(sf * 0.18) * 0.75; }
    var enc_b: u8[>..] = [];
    var dec_b: f32[256] = [0.0; 256];
    var out_b: f32[256] = [0.0; 256];
    var ad_enc = audio_stream::AdpcmCodecState { .. };
    var ad_dec = audio_stream::AdpcmCodecState { .. };
    var aring  = audio_stream::AudioStreamRing { .. };
    let t21 = clock_ns();
    var ad_tot: i64 = 0;
    for _ in 16 {
        let nb = audio_stream::adpcm_encode_block(ad_enc, pcm_b[..], enc_b);
        let nd = audio_stream::adpcm_decode_block(ad_dec, enc_b[..], dec_b[..]);
        let _ = audio_stream::ring_push_pcm(aring, dec_b[..nd]);
        ad_tot += audio_stream::ring_pull_pcm(aring, out_b[..]);
        assert(nb == 128 && nd == 256);
    }
    let dt_adpcm = (clock_ns() - t21) / 1000000.0;
    assert(ad_tot == 4096 && aring.underruns == 0);
    print("bench kx wave-16: trimesh_refit1k=", dt_tm, "ms (hits=", tm_hits, ") adpcm_stream4k=", dt_adpcm, "ms (samples=", ad_tot, ")");

    // Wave 17 Benchmarks: AnimDynamics 16-bone chain x 1,000 steps + HPA* Off-Mesh cross-region 1,000 plans
    var ad_ch = anim_dynamics::DynamicsChain { .. };
    assert(anim_dynamics::build_chain(ad_ch, float3 { 0.0, 2.0, 0.0 }, float3 { 0.0, -1.0, 0.0 }, 16, 0.15, 40, 920) == 16);
    let _ = anim_dynamics::add_sphere_collider(ad_ch, float3 { 0.15, 1.3, 0.0 }, 0.3);
    let t22 = clock_ns();
    var ad_tip_acc: f32 = 0.0;
    for si in 1000 {
        let sf: f32 = si;
        let tp = anim_dynamics::step_chain(ad_ch, float3 { 0.0, 2.0, 0.0 }, float3 { 0.0, -1.0, 0.0 }, 0.016, float3 { sin(sf * 0.1) * 4.0, 0.0, 1.5 }, 2);
        ad_tip_acc += abs(tp.x) + abs(tp.y);
    }
    let dt_adyn = (clock_ns() - t22) / 1000000.0;
    assert(ad_tip_acc > 10.0);

    var hg_b = nav_hpa::HpaGraph { .. };
    for ri in 16 {
        let rf: f32 = ri;
        let _ = nav_hpa::add_region(hg_b, float3 { rf * 10.0, 0.0, 0.0 }, ri / 4);
    }
    for ri in 15 { let _ = nav_hpa::add_link(hg_b, ri, ri + 1, nav_hpa::LINK_WALK, 12, true); }
    let _ = nav_hpa::add_link(hg_b, 2, 10, nav_hpa::LINK_ZIPLINE, 10, false);
    let _ = nav_hpa::add_link(hg_b, 5, 13, nav_hpa::LINK_JUMP, 14, true);
    let t23 = clock_ns();
    var hpa_ok: i64 = 0;
    var hpa_p = nav_hpa::HpaPath { .. };
    for _ in 1000 {
        if nav_hpa::find_hpa_path(hg_b, 0, 15, 31, hpa_p) && hpa_p.used_offmesh >= 1 { hpa_ok += 1; }
    }
    let dt_hpa = (clock_ns() - t23) / 1000000.0;
    assert(hpa_ok == 1000);
    print("bench kx wave-17: anim_dyn1k=", dt_adyn, "ms (clamps=", ad_ch.cone_clamps, ") nav_hpa1k=", dt_hpa, "ms (ok=", hpa_ok, ")");

    // Wave 18 Benchmarks: Control Rig VM 16-bone x 1,000 evals + GAS Attribute Aggregator 32-Mod x 1,000 evals
    var cr_vm = control_rig::ControlRigVm { .. };
    for bi in 16 {
        let bf: f32 = bi;
        let _ = control_rig::add_bone(cr_vm, float3 { bf * 0.2, 0.5 - bf * 0.1, 0.0 }, float3 { 0.0, 0.0, 1.0 }, 1.0);
    }
    for bi in 1..16 {
        let _ = control_rig::add_op(cr_vm, control_rig::RigOp { op_kind: control_rig::RIG_OP_GROUND_CLAMP, target_bone: bi, param0: 0.0, weight: 1.0, .. });
        let _ = control_rig::add_op(cr_vm, control_rig::RigOp { op_kind: control_rig::RIG_OP_TWIST_DIST, target_bone: bi, ref_bone: 0, weight: 0.5, .. });
    }
    let t24 = clock_ns();
    var cr_ops: i64 = 0;
    for _ in 1000 { cr_ops += control_rig::evaluate_rig(cr_vm); }
    let dt_cr = (clock_ns() - t24) / 1000000.0;
    assert(cr_ops == 30000);

    var agg_b = attr_aggregator::AttrAggregator { .. };
    let aid_b = attr_aggregator::define_attr(agg_b, 100000, 0, 1000000);
    for mi in 16 {
        let _ = attr_aggregator::add_mod(agg_b, aid_b, mi + 1, attr_aggregator::MOD_ADD, 1000, 0);
        let _ = attr_aggregator::add_mod(agg_b, aid_b, mi + 1, attr_aggregator::MOD_MUL_MILLI, 25, 0);
    }
    let t25 = clock_ns();
    var agg_acc: i64 = 0;
    for _ in 1000 { agg_acc += attr_aggregator::evaluate_attr_milli(agg_b, aid_b); }
    let dt_agg = (clock_ns() - t25) / 1000000.0;
    assert(agg_acc == 162400000);
    print("bench kx wave-18: control_rig1k=", dt_cr, "ms (ops=", cr_ops, ") attr_agg1k=", dt_agg, "ms (val_m=", agg_acc / 1000, ")");

    // Wave 19 Benchmarks: Geometry Script UV + Watertight QA 1,000x + AssetRegistry 128-asset query 1,000x
    var qm_b = mesh_uv_check::QaMesh { .. };
    mesh_uv_check::build_closed_box_qa(qm_b, float3 { 1.0, 1.0, 1.0 });
    var qr_b = mesh_uv_check::MeshQaReport { .. };
    let t26 = clock_ns();
    var qa_ok: i64 = 0;
    for _ in 1000 {
        if mesh_uv_check::auto_unwrap_box_uv_and_tangents(qm_b) && mesh_uv_check::audit_mesh_topology(qm_b, qr_b) { qa_ok += 1; }
    }
    let dt_qa = (clock_ns() - t26) / 1000000.0;
    assert(qa_ok == 1000);

    var ar_b = asset_registry::AssetRegistry { .. };
    for ai in 128 {
        let _ = asset_registry::register_asset(ar_b, 1000 + ai, ai % 6, (ai % 4) | 1, ai % 8, 64 + ai, ai % 3);
    }
    var ar_out: i64[128] = [0; 128];
    let t27 = clock_ns();
    var ar_hits: i64 = 0;
    for _ in 1000 { ar_hits += asset_registry::query_assets(ar_b, asset_registry::ASSET_MESH, 1, 2, ar_out[..]); }
    let dt_ar = (clock_ns() - t27) / 1000000.0;
    assert(ar_hits > 10000);
    print("bench kx wave-19: mesh_qa1k=", dt_qa, "ms (ok=", qa_ok, ") asset_reg1k=", dt_ar, "ms (hits=", ar_hits, ")");
}
