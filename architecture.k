// Check imports at build time. Keep executable composition roots outside src/.
import os;

fn starts(line: const u8[:], prefix: const u8[:]) -> bool {
    return line.len >= prefix.len && line[..prefix.len] == prefix;
}

fn allowed(path: const u8[:], target: const u8[:]) -> bool {
    if starts(target, "src.domain.") || target == "std" { return true; }
    if starts(path, "src/domain/") { return false; }
    if starts(path, "src/infrastructure/") {
        return target == "os" || target == "net" || starts(target, "src.infrastructure.");
    }
    if starts(target, "src.application.") { return true; }
    return starts(path, "src/interfaces/") && starts(target, "src.interfaces.");
}

fn check_file(path: const u8[:]) {
    var source: u8[>..] = [];
    assert(read_file(path, source));
    var start: i64 = 0;
    for i in source.len {
        if source[i] != ';' && source[i] != '\n' { continue; }
        while start < i && (source[start] == ' ' || source[start] == 9) { start += 1; }
        let statement = source[start..i];
        if starts(statement, "import ") {
            let target = statement[7..];
            if !allowed(path, target) {
                print("invalid import in ", path, " -> ", target);
                assert(false);
            }
        }
        start = i + 1;
    }
}

fn main() {
    let files = args();
    assert(files.len > 1);
    assert(!allowed("src/domain/model.k", "src.application.app"));
    assert(!allowed("src/application/usecase.k", "src.infrastructure.transport"));
    assert(!allowed("src/interfaces/engine.k", "examples.arena.domain.duel"));
    for i in 1..files.len { check_file(files[i]); }
    print("ok engine layer boundaries (", files.len - 1, " modules)");
}
