// Pure-K, KRun-safe Cross-Platform ExportPreset & Content-Hashed `.kxpak` Manifest Validator.
namespace export_preset;

import std;

let PLATFORM_MACOS_ARM64:   i32 = 1;
let PLATFORM_LINUX_X86_64:  i32 = 2;
let PLATFORM_WINDOWS_X86_64: i32 = 3;

let MAX_MANIFEST_ENTRIES: i64 = 512;

// Bounds-checked platform enum validator (native K formal verification target).
fn valid_platform(p: i32) -> bool
    ensures result == (p >= 1 && p <= 3)
{
    return p >= 1 && p <= 3;
}

// Overflow-safe manifest slice validator (native K formal verification target).
fn valid_pak_slice(offset: i64, size: i64, total_bytes: i64) -> bool
    requires total_bytes >= 0 && total_bytes <= 1073741824
    ensures result == (offset >= 0 && offset <= total_bytes && size >= 0 && size <= total_bytes - offset)
{
    return offset >= 0 && offset <= total_bytes && size >= 0 && size <= total_bytes - offset;
}

struct Preset {
    platform:         i32    = PLATFORM_MACOS_ARM64,
    app_name:         u8[48] = [0; 48],
    app_name_len:     i64    = 0,
    version:          u8[16] = [0; 16],
    version_len:      i64    = 0,
    strip_debug:      bool   = true,
    include_krun:     bool   = true,
    bundle_shaders:   bool   = true,
}

struct PakEntry {
    path:        u8[96] = [0; 96],
    path_len:    i64    = 0,
    offset:      i64    = 0,
    size_bytes:  i64    = 0,
    fnv64:       u64    = 0,
}

root struct Manifest {
    preset:      Preset        = Preset { .. },
    entries:     PakEntry[>..] = [],
    total_bytes: i64           = 0,
}

fn fnv1a_bytes(data: const u8[:]) -> u64 {
    var h: u64 = 14695981039346656037;
    for b in data { h = (h ^ b) * 1099511628211; }
    return h;
}

fn copy96(src: const u8[:], dst: u8[96]&) -> i64 {
    let n = if src.len < 96 { src.len } else { 96 };
    for i in n { dst[i] = src[i]; }
    for i in n..96 { dst[i] = 0; }
    return n;
}

fn add_asset(m: Manifest&, path: const u8[:], payload: const u8[:]) -> bool {
    if path.len == 0 || m.entries.len >= MAX_MANIFEST_ENTRIES { return false; }
    if m.total_bytes + payload.len > 1073741824 { return false; }
    var e = PakEntry {
        offset: m.total_bytes,
        size_bytes: payload.len,
        fnv64: fnv1a_bytes(payload), ..
    };
    e.path_len = copy96(path, e.path);
    m.entries.push(e);
    m.total_bytes += payload.len;
    return true;
}

fn verify_manifest(m: const Manifest&) -> bool {
    if !valid_platform(m.preset.platform) { return false; }
    var expected_off: i64 = 0;
    for e in m.entries {
        if !valid_pak_slice(e.offset, e.size_bytes, m.total_bytes) { return false; }
        if e.offset != expected_off { return false; }
        expected_off += e.size_bytes;
    }
    return expected_off == m.total_bytes;
}
