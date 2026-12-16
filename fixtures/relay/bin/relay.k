import os;
import engine.application.app;
import engine.domain.ecs;
import fixtures.relay.application.agent;
import fixtures.relay.application.relay;
import fixtures.relay.interfaces.observation;

fn report(w: const ecs::World&, r: const ecs::World&) {
    var out: u8[>..] = [];
    observation::observe(w, r, out);
    print(out);
    flush_stdout();
}

fn main() {
    var a = app::App { .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    relay::configure(a);
    let argv = args();
    let demo = argv.len == 2 && argv[1] == "demo";
    relay::reset(a, w, r);
    if argv.len == 3 && argv[1] == "snapshot" {
        let log = argv[2];
        if log.len == 0 || log[0] != 'v' { print("{\"error\":\"invalid_log\"}"); return; }
        for byte in log[1..] {
            if byte < '0' || byte > '5' { print("{\"error\":\"invalid_log\"}"); return; }
            if !relay::step(a, w, r, (byte as i64) - 48) {
                print("{\"error\":\"episode_done\"}");
                return;
            }
        }
        report(w, r);
        return;
    }
    if demo {
        observation::present(r);
        while !relay::done(w) {
            print("Tick ", w.tick + 1);
            assert(relay::step(a, w, r, agent::AUTO));
            observation::present(r);
        }
        report(w, r);
        return;
    }
    report(w, r);
    var line: u8[>..] = [];
    while read_line(line) {
        if line == "quit" { break; }
        if line == "reset" {
            relay::reset(a, w, r);
        } else if line != "observe" {
            let action = agent::parse(line);
            if !relay::step(a, w, r, action) {
                if action < 0 { print("{\"error\":\"invalid_action\"}"); }
                else { print("{\"error\":\"episode_done\"}"); }
                flush_stdout();
                line.clear();
                continue;
            }
        }
        report(w, r);
        line.clear();
    }
}
