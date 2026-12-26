// Atomic Disk Crash Diagnostic Writer backed by `crash_report` + `asset_stream::save_atomic_async`.
namespace crash_guard;

import std;
import engine.domain.crash_report;
import engine.infrastructure.asset_io;
import engine.infrastructure.asset_stream;

fn write_diagnostic_bundle(dir_path: const u8[:], file_path: const u8[:],
                           rep: const crash_report::Report&, reason: const u8[:]) -> bool {
    if dir_path.len > 0 {
        let _ = asset_io::ensure_dir(dir_path);
    }
    var js: u8[>..] = [];
    crash_report::export_json(rep, reason, js);
    return asset_stream::save_atomic_async(file_path, js[..]);
}
