// Hot-Patch Chunk Manifest, Delta Diff, Digest Verification & Atomic Fail-Closed Rollback (Wave 13 Y5).
namespace patch_manifest;

import std;

const MAX_PATCH_CHUNKS: i64 = 32;
const PHASE_IDLE:       i64 = 0;
const PHASE_STAGING:    i64 = 1;
const PHASE_COMMITTED:  i64 = 2;
const PHASE_ROLLED_BACK: i64 = 3;

fn valid_chunk_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_PATCH_CHUNKS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_patch_phase(ph: i64) -> bool
    ensures result == (ph >= PHASE_IDLE && ph <= PHASE_ROLLED_BACK)
{
    return ph >= PHASE_IDLE && ph <= PHASE_ROLLED_BACK;
}

fn can_commit_candidate(verified: i64, needed: i64, corrupt_seen: bool) -> bool
    requires verified >= 0 && needed >= 0 && needed <= MAX_PATCH_CHUNKS
    ensures result == (!corrupt_seen && needed > 0 && verified == needed)
{
    return !corrupt_seen && needed > 0 && verified == needed;
}

fn rollback_preserves_lkg(active_ver: i64, lkg_ver: i64, committed: bool) -> i64
    requires active_ver >= 0 && lkg_ver >= 0
    ensures (committed && result == active_ver) || (!committed && result == lkg_ver)
{
    if committed { return active_ver; }
    return lkg_ver;
}

fn delta_count_bounded(cnt: i64) -> i64
    ensures result >= 0 && result <= MAX_PATCH_CHUNKS
{
    if cnt < 0 { return 0; }
    if cnt > MAX_PATCH_CHUNKS { return MAX_PATCH_CHUNKS; }
    return cnt;
}

fn verify_progress_bounded(verified: i64, needed: i64) -> bool
    requires needed >= 0 && needed <= MAX_PATCH_CHUNKS
    ensures result == (verified >= 0 && verified <= needed)
{
    return verified >= 0 && verified <= needed;
}

// Per-tick background hot-patch bandwidth cap in KiB (protects live gameplay networking).
fn allow_patch_download_kb(chunk_kb: i64, budget_kb: i64) -> i64
    requires budget_kb >= 0 && budget_kb <= 65536
    ensures result >= 0 && result <= budget_kb
{
    if chunk_kb <= 0 || budget_kb <= 0 { return 0; }
    if chunk_kb <= budget_kb { return chunk_kb; }
    return budget_kb;
}

// 64-bit FNV-1a chunk integrity digest (deterministic across platforms).
fn fnv1a_64(data: const u8[:]) -> u64 {
    var h: u64 = 14695981039346656037;
    for i in data.len {
        let b: u64 = data[i];
        h = (h ^ b) * 1099511628211;
    }
    return h;
}

struct ChunkDesc {
    chunk_id:   i64 = 0,
    version:    i64 = 0,
    size_bytes: i64 = 0,
    digest_u64: u64 = 0,
}

struct Manifest {
    build_version: i64           = 1,
    chunks:        ChunkDesc[32] = [ChunkDesc { .. }; 32],
    count:         i64           = 0,
}

struct PatchSession {
    phase:          i64     = PHASE_IDLE,
    lkg_version:    i64     = 1,
    active_version: i64     = 1,
    target_version: i64     = 1,
    needed_ids:     i64[32] = [0; 32],
    verified_flags: bool[32] = [false; 32],
    needed_count:   i64     = 0,
    verified_count: i64     = 0,
    corrupt_seen:   bool    = false,
    rollbacks:      i64     = 0,
}

fn add_chunk(m: Manifest&, cid: i64, ver: i64, size_b: i64, digest: u64) -> i64 {
    if m.count >= MAX_PATCH_CHUNKS || cid <= 0 || size_b < 0 { return -1; }
    let idx = m.count;
    m.chunks[idx] = ChunkDesc { chunk_id: cid, version: ver, size_bytes: size_b, digest_u64: digest };
    m.count += 1;
    return idx;
}

fn find_chunk(m: const Manifest&, cid: i64) -> i64 {
    let n = min(m.count, MAX_PATCH_CHUNKS);
    for i in n {
        if m.chunks[i].chunk_id == cid { return i; }
    }
    return -1;
}

// Compute exact chunk ID delta between `local_m` and `remote_m` (only new or changed-digest chunks).
fn compute_delta(local_m: const Manifest&, remote_m: const Manifest&, out_ids: i64[>..]&) -> i64 {
    out_ids.clear();
    let rn = min(remote_m.count, MAX_PATCH_CHUNKS);
    for i in rn {
        if !valid_chunk_idx(i, rn) { continue; }
        let rc = remote_m.chunks[i];
        let li = find_chunk(local_m, rc.chunk_id);
        if li < 0 || local_m.chunks[li].digest_u64 != rc.digest_u64 || local_m.chunks[li].version != rc.version {
            out_ids.push(rc.chunk_id);
        }
    }
    return delta_count_bounded(out_ids.len);
}

fn begin_patch(st: PatchSession&, local_m: const Manifest&, remote_m: const Manifest&) -> i64 {
    var delta: i64[>..] = [];
    let dn = compute_delta(local_m, remote_m, delta);
    st.lkg_version = local_m.build_version;
    st.active_version = local_m.build_version;
    st.target_version = remote_m.build_version;
    st.needed_count = dn;
    st.verified_count = 0;
    st.corrupt_seen = false;
    for i in MAX_PATCH_CHUNKS {
        st.verified_flags[i] = false;
        st.needed_ids[i] = if i < dn { delta[i] } else { 0 };
    }
    st.phase = if dn > 0 { PHASE_STAGING } else { PHASE_IDLE };
    return dn;
}

fn stage_chunk_verify(st: PatchSession&, remote_m: const Manifest&, chunk_id: i64, payload: const u8[:]) -> bool {
    if st.phase != PHASE_STAGING { return false; }
    let ri = find_chunk(remote_m, chunk_id);
    if ri < 0 { st.corrupt_seen = true; return false; }
    let expected = remote_m.chunks[ri].digest_u64;
    if fnv1a_64(payload) != expected {
        st.corrupt_seen = true;
        return false;
    }
    let nc = min(st.needed_count, MAX_PATCH_CHUNKS);
    for i in nc {
        if st.needed_ids[i] == chunk_id && !st.verified_flags[i] {
            st.verified_flags[i] = true;
            st.verified_count += 1;
            return verify_progress_bounded(st.verified_count, nc);
        }
    }
    return false;
}

// Atomically activate `target_version` ONLY if every needed chunk verified cleanly; otherwise fail-closed rollback!
fn commit_or_rollback(st: PatchSession&) -> bool {
    if !valid_patch_phase(st.phase) || st.phase != PHASE_STAGING { return false; }
    let nc = min(st.needed_count, MAX_PATCH_CHUNKS);
    let ok = can_commit_candidate(st.verified_count, nc, st.corrupt_seen);
    if ok {
        st.active_version = rollback_preserves_lkg(st.target_version, st.lkg_version, true);
        st.lkg_version = st.active_version;
        st.phase = PHASE_COMMITTED;
        return true;
    }
    st.active_version = rollback_preserves_lkg(st.target_version, st.lkg_version, false);
    st.phase = PHASE_ROLLED_BACK;
    st.rollbacks += 1;
    return false;
}
