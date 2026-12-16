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

// A stateless KRun kernel returns a small snapshot. Large assets and rendering
// never enter this pipe. Pass arguments without a shell.
fn kernel(command: const u8[:], payload: const u8[:], out: u8[>..]&) -> bool {
    var argv: u8[>..] = [];
    argv.append(command);
    argv.append(payload);
    argv.push(0);
    let pid = proc_spawn_ex(argv, "", "", true, "", true, false);
    if pid < 0 { return false; }
    let start = clock_ns();
    while true {
        let state = proc_poll(pid, 10);
        if state < 0 || (state & 4) != 0 { break; }
        if clock_ns() - start > 2000000000 {
            let _ = proc_kill(pid, 9);
            break;
        }
    }
    let status = proc_wait(pid);
    while proc_read_out(pid, out, 4096) > 0 {}
    proc_close(pid);
    return status == 0 && out.len > 0;
}
