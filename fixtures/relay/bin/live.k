// Host transport for KRun implementations that buffer output until guest exit.
// The guest is authoritative. Only accepted actions enter the replay log.
import os;
import fixtures.relay.application.agent;

fn snapshot(command: const u8[:], history: const u8[:], result: u8[>..]&) {
    var argv: u8[>..] = [];
    argv.append(command);
    argv.append(history);
    argv.push(0);
    let pid = proc_spawn_ex(argv, "", "", true, "", true, false);
    assert(pid >= 0);
    // The guest emits just one bounded response (under 512 bytes).
    let status = proc_wait(pid);
    while proc_read_out(pid, result, 4096) > 0 {}
    proc_close(pid);
    assert(status == 0 && result.len > 0);
}

fn main() {
    let argv = args();
    assert(argv.len == 3);
    var command: u8[>..] = [];
    format(command, argv[1], "\0run\0--\0", argv[2], "\0snapshot\0v");
    var history: u8[>..] = [];
    var current: u8[>..] = [];
    snapshot(command, history, current);
    write_stdout(current);
    flush_stdout();
    while true {
        var line: u8[>..] = [];
        if !read_line(line) || line == "quit" { break; }
        if line == "reset" {
            history.clear();
            current.clear();
            snapshot(command, history, current);
        } else if line != "observe" {
            let action = agent::parse(line);
            if action < 0 {
                print("{\"error\":\"invalid_action\"}");
                flush_stdout();
                continue;
            }
            history.push((48 + action) as u8);
            var response: u8[>..] = [];
            snapshot(command, history, response);
            if response == "{\"error\":\"episode_done\"}\n" {
                let _ = history.pop();
                write_stdout(response);
                flush_stdout();
                continue;
            }
            current.clear();
            current.append(response);
        }
        write_stdout(current);
        flush_stdout();
    }
}
