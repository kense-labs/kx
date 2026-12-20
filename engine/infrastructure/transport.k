namespace transport;

import os;
import net;

// Small request-response transport for LAN demos. One request per connection.
// The caller supplies the routes. No filesystem paths come from the network.
fn request(fd: i64, path: u8[>..]&) -> bool {
    let _ = net::set_timeout(fd, 12, 500);
    var buf: u8[>..] = [];
    let start = clock_ns();
    while buf.len < 8192 && clock_ns() - start < 30000000 {
        if net::read(fd, buf, 2048) <= 0 { return false; }
        if buf.len < 4 || buf[buf.len - 4..] != "\r\n\r\n" { continue; }
        if buf.len < 15 || buf[..5] != "GET /" { return false; }
        for i in 5..buf.len {
            if buf[i] == ' ' {
                path.append(buf[4..i]);
                return true;
            }
            if i > 255 || buf[i] < 33 || buf[i] > 126 { return false; }
        }
        break;
    }
    return false;
}

fn send(fd: i64, bytes: const u8[:]) -> bool {
    var offset: i64 = 0;
    while offset < bytes.len {
        let wrote = net::write(fd, bytes[offset..]);
        if wrote <= 0 { return false; }
        offset += wrote;
    }
    return true;
}

fn reply(fd: i64, mime: const u8[:], body: const u8[:], cache: bool = false, found: bool = true) {
    var header: u8[>..] = [];
    if found { header.append("HTTP/1.1 200 OK\r\n"); }
    else { header.append("HTTP/1.1 404 Not Found\r\n"); }
    format(header, "Content-Type: ", mime, "\r\nContent-Length: ", body.len,
        "\r\nConnection: close\r\nCross-Origin-Resource-Policy: same-origin\r\nCache-Control: ");
    if cache { header.append("public, max-age=3600"); } else { header.append("no-store"); }
    header.append("\r\n\r\n");
    if send(fd, header) { let _ = send(fd, body); }
}

// Anti-zombie managed subprocess handle. Every KX subprocess must go through
// `Child` or `run_bounded` (statically enforced by `tools/architecture.k`).
struct Child {
    pid:       i64  = -1,
    active:    bool = false,
    exit_code: i32  = -1,
}

fn reap_child(c: Child&) {
    if !c.active || c.pid < 0 {
        c.active = false;
        c.pid = -1;
        return;
    }
    c.exit_code = proc_wait(c.pid);
    proc_close(c.pid);
    c.pid = -1;
    c.active = false;
}

// Gracefully stop a managed child (SIGTERM -> bounded grace -> SIGKILL -> wait -> close).
// Idempotent; guarantees the OS process is terminated AND reaped (zero zombies).
fn stop_child(c: Child&, grace_ms: i64 = 500) {
    if !c.active || c.pid < 0 {
        c.active = false;
        c.pid = -1;
        return;
    }
    let _ = proc_kill(c.pid, 15);
    let start = clock_ns();
    let limit_ns = (if grace_ms < 0 { 0 } else { grace_ms }) * 1000000;
    var exited = false;
    while clock_ns() - start < limit_ns {
        let state = proc_poll(c.pid, 10);
        if state < 0 || (state & 4) != 0 {
            exited = true;
            break;
        }
    }
    if !exited {
        let _ = proc_kill(c.pid, 9);
    }
    reap_child(c);
}

// Start a managed child process without a shell. Automatically stops any prior
// active child on the same handle so double-start cannot leak an orphan.
fn start_child(c: Child&, argv: const u8[:], capture_out: bool = true) -> bool {
    if c.active { stop_child(c, 100); }
    let pid = proc_spawn_ex(argv, "", "", capture_out, "", true, false);
    if pid < 0 {
        c.pid = -1;
        c.active = false;
        c.exit_code = -1;
        return false;
    }
    c.pid = pid;
    c.active = true;
    c.exit_code = -1;
    return true;
}

// Non-blocking liveness probe that automatically reaps exited children so
// finished processes can never linger as `<defunct>` zombies.
fn child_alive(c: Child&) -> bool {
    if !c.active || c.pid < 0 { return false; }
    let state = proc_poll(c.pid, 0);
    if state < 0 || (state & 4) != 0 {
        reap_child(c);
        return false;
    }
    return true;
}

fn drain_pipe(pid: i64, out: u8[>..]&, max_out: i64) {
    var sink: u8[>..] = [];
    while true {
        if out.len < max_out {
            let room = max_out - out.len;
            let chunk = if room < 4096 { room } else { 4096 };
            if proc_read_out(pid, out, chunk) <= 0 { break; }
        } else {
            sink.clear();
            if proc_read_out(pid, sink, 4096) <= 0 { break; }
        }
    }
}

// Run a bounded subprocess: drains stdout while polling (prevents OS pipe-buffer
// deadlock), enforces output cap & timeout, and guarantees reap on every exit path.
fn run_bounded(argv: const u8[:], out: u8[>..]&, timeout_ms: i64 = 2000,
               max_out: i64 = 1048576) -> i32, bool {
    var ch = Child { .. };
    if !start_child(ch, argv, true) { return -1, false; }
    defer stop_child(ch, 50);

    let start = clock_ns();
    let limit_ns = (if timeout_ms < 10 { 10 } else { timeout_ms }) * 1000000;
    var timed_out = false;
    while true {
        let state = proc_poll(ch.pid, 10);
        if state > 0 && (state & 1) != 0 {
            drain_pipe(ch.pid, out, max_out);
        }
        if state < 0 || (state & 4) != 0 { break; }
        if clock_ns() - start > limit_ns {
            timed_out = true;
            break;
        }
    }
    if timed_out {
        stop_child(ch, 50);
        return -1, false;
    }
    drain_pipe(ch.pid, out, max_out);
    reap_child(ch);
    return ch.exit_code, true;
}

// A stateless KRun kernel returns a small snapshot. Large assets and rendering
// never enter this pipe. Pass arguments without a shell.
fn kernel(command: const u8[:], payload: const u8[:], out: u8[>..]&) -> bool {
    var argv: u8[>..] = [];
    argv.append(command);
    argv.append(payload);
    argv.push(0);
    let status, ok = run_bounded(argv, out, 2000, 1048576);
    return ok && status == 0 && out.len > 0;
}
