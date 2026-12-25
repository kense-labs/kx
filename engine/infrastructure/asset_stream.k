// Non-Blocking Concurrent Background Asset Streamer using K's native async file I/O & `task_scope`.
namespace asset_stream;

import std;
import os;

// Concurrently stream up to 2 asset files inside a single structured `task_scope` (zero leaked I/O tasks).
fn load_pair_concurrent(path_a: const u8[:], out_a: u8[>..]&,
                        path_b: const u8[:], out_b: u8[>..]&) -> bool, bool {
    out_a.clear();
    out_b.clear();
    var pa: u8[>..] = [];
    var pb: u8[>..] = [];
    var buf_a: u8[>..] = [];
    var buf_b: u8[>..] = [];
    pa.append(path_a);
    pb.append(path_b);
    var ok_a = false;
    var ok_b = false;
    task_scope(
        read_file_async(pa[..], buf_a),
        read_file_async(pb[..], buf_b),
    ) { scope =>
        ok_a = scope.join(0);
        ok_b = scope.join(1);
    }
    if ok_a { out_a.append(buf_a[..]); }
    if ok_b { out_b.append(buf_b[..]); }
    return ok_a, ok_b;
}

// Atomic non-blocking text/world save (writes to temp file and renames atomically to prevent partial saves).
fn save_atomic_async(path: const u8[:], text: const u8[:]) -> bool {
    var p: u8[>..] = [];
    var d: u8[>..] = [];
    p.append(path);
    d.append(text);
    return write_file_atomic_async(p[..], d[..]).join();
}
