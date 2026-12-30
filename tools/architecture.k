// Check the complete module graph supplied by the build. A new context,
// layer or runtime dependency needs an explicit rule here.
import os;

let DOMAIN:         i64 = 1;
let APPLICATION:    i64 = 2;
let INFRASTRUCTURE: i64 = 3;
let INTERFACES:     i64 = 4;
let PRESENTATION:   i64 = 5;
let ENTRY:          i64 = 6;

fn starts(s: const u8[:], prefix: const u8[:]) -> bool {
    return s.len >= prefix.len && s[..prefix.len] == prefix;
}

fn context(name: const u8[:]) -> const u8[:] {
    if starts(name, "engine.") { return "engine."; }
    if starts(name, "fixtures.relay.") { return "fixtures.relay."; }
    if starts(name, "sim.robot.") { return "sim.robot."; }
    if starts(name, "games.") {
        var i: i64 = 6;
        while i < name.len && name[i] != '.' { i += 1; }
        if i > 6 && i < name.len { return name[..i + 1]; }
    }
    return "";
}

fn layer(name: const u8[:]) -> i64 {
    if name == "engine.kx" { return INTERFACES; }
    let offset = context(name).len;
    if offset == 0 { return 0; }
    let s = name[offset..];
    if starts(s, "domain.") { return DOMAIN; }
    if starts(s, "application.") { return APPLICATION; }
    if starts(s, "infrastructure.") { return INFRASTRUCTURE; }
    if starts(s, "interfaces.") { return INTERFACES; }
    if starts(s, "presentation.") { return PRESENTATION; }
    if starts(s, "bin.") || starts(s, "tests.") { return ENTRY; }
    return 0;
}

fn allowed(source: const u8[:], target: const u8[:]) -> bool {
    let a = layer(source);
    if a == 0 { return false; }
    if target == "std" || target == "math" || target == "vec" { return true; }
    // The existing samples predate the public package. New games must pass
    // through kx.k, including bin/ and tests/ (normally privileged entries).
    if starts(source, "games.") && !starts(source, "games.breach.") && !starts(source, "games.voyager.") {
        if target == "kx" { return true; }
        if starts(target, "engine.") || starts(target, "kx.") ||
           target == "gfx" || starts(target, "gfx.") || target == "physics" || target == "ui" {
            return false;
        }
    }
    if source == "engine.kx" && target == "gfx" { return true; }
    if source == "engine.domain.gltf" && (target == "json" || target == "binary") { return true; }
    if target == "json" && (a == ENTRY || starts(source, "sim.robot.interfaces.")) { return true; }
    if target == "gfx" || target == "ui" || target == "gfx.ui" || target == "gfx.audio" || target == "physics" {
        // Pure domain layers stay strictly native-free for KRun determinism.
        if a == DOMAIN { return false; }
        if a == PRESENTATION || a == ENTRY || a == INFRASTRUCTURE { return true; }
        if source == "engine.application.wet_scene" { return target == "gfx"; }
        if source == "engine.application.render3d" || source == "engine.application.ue5_gpu" || source == "engine.application.rdg_runtime" { return target == "gfx"; }
        if source == "engine.application.ui_renderer" { return target == "ui" || target == "gfx"; }
        if source == "engine.application.physics3d" || source == "engine.application.ragdoll" || source == "engine.application.robotics" || source == "sim.robot.interfaces.protocol" { return target == "physics"; }
        if source == "engine.application.audio_mix" { return target == "gfx.audio"; }
        if source == "engine.interfaces.engine3d" || source == "engine.interfaces.world_runtime" { return target == "gfx" || target == "physics"; }
        return false;
    }
    if target == "net" || target == "os" || target == "channel" {
        return a == INFRASTRUCTURE || a == ENTRY
            || (source == "games.breach.interfaces.scene_assets" && target == "os")
            || source == "games.breach.presentation.hud"
            || source == "games.breach.interfaces.sync_client";
    }
    // The live renderer owns these runtime boundaries. Keep the native
    // adapters behind this explicit allowlist instead of allowing arbitrary
    // application-to-infrastructure imports.
    if source == "engine.application.render3d" && (target == "engine.infrastructure.task_graph"
        || target == "engine.infrastructure.asset_io"
        || target == "engine.infrastructure.pso_manifest") {
        return true;
    }
    let b = layer(target);
    if b == 0 || b == ENTRY { return false; }
    if context(source) != context(target) && !starts(target, "engine.") { return false; }
    if a == ENTRY || b == DOMAIN || a == b { return true; }
    if a == PRESENTATION { return b == APPLICATION || b == INTERFACES; }
    if source == "games.breach.interfaces.udp_room" && target == "engine.infrastructure.udp_transport" { return true; }
    if source == "engine.interfaces.world_runtime" && (target == "engine.infrastructure.ddc_store" || target == "engine.infrastructure.world_partition_io") { return true; }
    if a == INTERFACES { return b == APPLICATION || target == "engine.infrastructure.transport" || target == "engine.infrastructure.asset_io"; }
    return false;
}

fn letter(c: u8) -> bool {
    return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_';
}

fn word(c: u8) -> bool {
    return letter(c) || (c >= '0' && c <= '9');
}

fn module_name(path: const u8[:]) -> u8[>..] {
    var result: u8[>..] = [];
    if path.len < 3 || path[path.len - 2..] != ".k" { return result; }
    var i: i64 = 0;
    while starts(path[i..], "./") { i += 2; }
    var initial = true;
    for c in path[i..path.len - 2] {
        if (initial && !letter(c)) || (!word(c) && c != '/') {
            result.clear();
            return result;
        }
        initial = c == '/';
        if initial { result.push('.'); } else { result.push(c); }
    }
    if initial { result.clear(); }
    return result;
}

// Return a token's start, leaving i just after the token. Ignore comments,
// and consume literals whole so their contents cannot create or hide imports.
fn token(s: const u8[:], i: i64&) -> i64 {
    while i < s.len {
        let c = s[i];
        if c <= 32 { i += 1; continue; }
        if starts(s[i..], "//") {
            while i < s.len && s[i] != 10 && s[i] != 13 { i += 1; }
            continue;
        }
        if starts(s[i..], "/*") {
            i += 2;
            var depth: i64 = 1;
            while i < s.len && depth > 0 {
                if starts(s[i..], "/*") { depth += 1; i += 2; }
                else if starts(s[i..], "*/") { depth -= 1; i += 2; }
                else { i += 1; }
            }
            if depth != 0 { return -1; }
            continue;
        }
        let begin = i;
        if starts(s[i..], "\"\"\"") {
            i += 3;
            while i < s.len && !starts(s[i..], "\"\"\"") { i += 1; }
            if i == s.len { return -1; }
            i += 3;
        } else if c == 34 || c == 39 {
            i += 1;
            while i < s.len && s[i] != c {
                if s[i] == 92 { i += 1; }
                i += 1;
            }
            if i >= s.len { return -1; }
            i += 1;
        } else {
            i += 1;
            if letter(c) { while i < s.len && word(s[i]) { i += 1; } }
        }
        return begin;
    }
    return s.len;
}

// Return 1 for an import, 0 at EOF, -1 for malformed or external-source imports.
fn next_import(s: const u8[:], i: i64&, source: const u8[:], target: u8[>..]&) -> i64 {
    while i < s.len {
        let begin = token(s, i);
        if begin < 0 { return -1; }
        if s[begin..i] != "import" { continue; }
        target.clear();
        var part = token(s, i);
        if part >= 0 && s[part..i] == "." {
            var end = source.len;
            while end > 0 && source[end - 1] != '.' { end -= 1; }
            target.append(source[..end]);
            part = token(s, i);
        }
        while part >= 0 && part < s.len && letter(s[part]) {
            target.append(s[part..i]);
            let sep = token(s, i);
            if sep < 0 { return -1; }
            if s[sep..i] == ";" { return 1; }
            if s[sep..i] != "." { return -1; }
            target.push('.');
            part = token(s, i);
        }
        return -1;
    }
    return 0;
}

struct Edge { source: i64, target: i64, }

fn find_file(files: const u8[:][:], name: const u8[:]) -> i64 {
    for i in files.len { if module_name(files[i]) == name { return i; } }
    return -1;
}

// Return true if code calls raw `proc_spawn*` outside engine.infrastructure.transport.
// This statically guarantees every KX game uses managed, anti-zombie subprocess APIs.
fn has_forbidden_spawn(s: const u8[:], name: const u8[:]) -> bool {
    if name == "engine.infrastructure.transport" { return false; }
    var i: i64 = 0;
    while i < s.len {
        let begin = token(s, i);
        if begin < 0 { return true; }
        let tok = s[begin..i];
        if tok == "proc_spawn" || tok == "proc_spawn_ex" || tok == "proc_spawn_ex_raw" {
            return true;
        }
    }
    return false;
}

fn check_file(files: const u8[:][:], index: i64, edges: Edge[>..]&) -> bool {
    let path = files[index];
    let name = module_name(path);
    if layer(name) == 0 || find_file(files, name) != index {
        print("unknown or duplicate module: ", path);
        return false;
    }
    var s: u8[>..] = [];
    if !read_file(path, s) { print("cannot read ", path); return false; }
    if has_forbidden_spawn(s, name) {
        print("forbidden raw process spawn (use engine.infrastructure.transport): ", path);
        return false;
    }
    var target: u8[>..] = [];
    var i:      i64     = 0;
    while i < s.len {
        let status = next_import(s, i, name, target);
        if status == 0 { break; }
        if status < 0 { print("invalid import or token in ", path, " at byte ", i); return false; }
        if !allowed(name, target) { print("forbidden import: ", path, " -> ", target); return false; }
        if target == "kx" { target.clear(); target.append("engine.kx"); }
        if context(target).len == 0 { continue; }
        let dest = find_file(files, target);
        if dest < 0 { print("missing module: ", path, " -> ", target); return false; }
        edges.push(Edge { source: index, target: dest });
    }
    return true;
}

recursive fn visit(index: i64, edges: const Edge[:], state: i64[:]) -> i64 {
    if state[index] == 1 { return index; }
    if state[index] == 2 { return -1; }
    state[index] = 1;
    for edge in edges {
        if edge.source != index { continue; }
        let cycle = visit(edge.target, edges, state);
        if cycle >= 0 { return cycle; }
    }
    state[index] = 2;
    return -1;
}

fn self_test() {
    assert(allowed("games.flagship.bin.flagship", "kx"));
    assert(!allowed("games.flagship.bin.flagship", "engine.application.render3d"));
    assert(!allowed("games.other.tests.frame", "kx.application.render3d"));
    assert(!allowed("games.other.bin.start", "gfx"));
    assert(!allowed("engine.kx", "games.flagship.domain.slate"));
    assert(!allowed("games.flagship.bin.flagship", "games.other.domain.slate"));
    assert(layer(module_name("./engine/tests/engine_tests.k")) == ENTRY);
    assert(layer(module_name("fixtures/relay/unknown/name.k")) == 0);
    assert(layer(module_name("engine/domain/../bin/a.k")) == 0);
    assert(!allowed("fixtures.relay.unknown.actor", "std"));
    assert(!allowed("engine.domain.ecs", "engine.unknown.helper"));
    assert(!allowed("engine.domain.ecs", "engine.application.app"));
    assert(!allowed("engine.tests.t", "fixtures.relay.domain.grid"));
    assert(!allowed("fixtures.relay.application.agent", "engine.infrastructure.transport"));
    assert(!allowed("fixtures.relay.domain.grid", "os"));
    assert(!allowed("engine.domain.destruction", "physics"));
    assert(!allowed("engine.domain.particles", "gfx"));
    assert(!allowed("games.breach.domain.scenarios", "gfx"));
    assert(!allowed("games.breach.bin.breach", "fixtures.relay.domain.grid"));
    assert(allowed("engine.application.render3d", "gfx"));
    assert(allowed("engine.application.render3d", "engine.infrastructure.task_graph"));
    assert(allowed("engine.application.render3d", "engine.infrastructure.asset_io"));
    assert(allowed("engine.application.render3d", "engine.infrastructure.pso_manifest"));
    assert(!allowed("engine.application.scenery", "engine.infrastructure.task_graph"));
    assert(allowed("engine.application.physics3d", "physics"));
    assert(allowed("engine.application.robotics", "physics"));
    assert(allowed("sim.robot.interfaces.model", "json"));
    assert(!allowed("engine.domain.machine", "physics"));
    assert(!allowed("sim.robot.interfaces.model", "games.breach.domain.scenarios"));
    assert(allowed("engine.application.audio_mix", "gfx.audio"));
    assert(allowed("games.breach.presentation.hud", "ui"));
    assert(allowed("games.breach.interfaces.sync_client", "net"));
    assert(allowed("games.breach.interfaces.scene_assets", "os"));
    assert(!allowed("games.breach.interfaces.scene_assets", "net"));
    assert(allowed("games.breach.interfaces.sync_client", "engine.domain.net_sync"));
    assert(allowed("games.breach.interfaces.udp_room", "engine.infrastructure.udp_transport"));
    assert(!allowed("games.breach.domain.scenarios", "engine.infrastructure.udp_transport"));
    assert(!allowed("fixtures.relay.application.relay", "fixtures.relay.bin.relay"));
    assert(allowed("fixtures.relay.application.relay", "engine.application.app"));
    assert(allowed("fixtures.relay.interfaces.observation", "engine.infrastructure.transport"));
    assert(allowed("engine.infrastructure.transport", "net"));
    let text = "// import os;\n/* /* */ import ui; */\"import gfx;\" 'x' \"\"\"import net;\"\"\" import\nengine /*c*/ . domain. ecs; import .grid;";
    var target: u8[>..] = [];
    var i:      i64     = 0;
    let name = "fixtures.relay.domain.mission";
    assert(next_import(text, i, name, target) == 1 && target == "engine.domain.ecs");
    assert(next_import(text, i, name, target) == 1 && target == "fixtures.relay.domain.grid");
    assert(next_import(text, i, name, target) == 0);
    i = 0;
    assert(next_import("import x from \"y\";", i, name, target) == -1);
    let edges: Edge[2] = [Edge { source: 0, target: 1 }, Edge { source: 1, target: 0 }];
    var state: i64[2] = [0, 0];
    assert(visit(0, edges, state) == 0);
    assert(has_forbidden_spawn("fn main() { let p = proc_spawn_ex(a); }", "games.breach.bin.breach"));
    assert(!has_forbidden_spawn("fn main() { let p = proc_spawn_ex(a); }", "engine.infrastructure.transport"));
    assert(!has_forbidden_spawn("// proc_spawn_ex\n\"proc_spawn\"", "games.breach.bin.breach"));
}

fn main() {
    self_test();
    let argv = args();
    assert(argv.len > 1);
    let files = argv[1..];
    var edges: Edge[>..] = [];
    var state: i64[>..]  = [];
    for i in files.len {
        assert(check_file(files, i, edges));
        state.push(0);
    }
    for i in files.len {
        let cycle = visit(i, edges, state);
        if cycle >= 0 { print("import cycle through ", files[cycle]); assert(false); }
    }
    print("ok architecture (", files.len, " modules, ", edges.len, " local imports)");
}
