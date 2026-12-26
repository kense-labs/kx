// Non-blocking UDP Socket Transport with strict lifecycle accounting (zero socket leaks).
namespace udp_transport;

import std;
import net;
import engine.domain.net_udp;

struct Socket {
    fd:   i64 = -1,
    port: i32 = 0,
}

fn open(s: Socket&, host: const u8[:], port: i32 = 0) -> bool {
    if s.fd >= 0 { close(s); }
    if port < 0 || port > 65535 { return false; }
    let fd = net::bind_udp(host, port);
    if fd < 0 { return false; }
    let bound_port = net::local_port(fd);
    if bound_port <= 0 {
        net::close(fd);
        return false;
    }
    s.fd = fd;
    s.port = bound_port;
    return true;
}

fn close(s: Socket&) {
    if s.fd >= 0 {
        net::close(s.fd);
        s.fd = -1;
        s.port = 0;
    }
}

fn live_handles(s: const Socket&) -> i64 {
    return if s.fd >= 0 { 1 } else { 0 };
}

fn send(s: const Socket&, data: const u8[:], host: const u8[:], port: i32) -> bool {
    if s.fd < 0 || port <= 0 || port > 65535 || data.len == 0 || data.len > net_udp::MAX_PACKET { return false; }
    return net::sendto(s.fd, data, host, port) == data.len;
}

// Non-blocking receive (timeout_ms == 0) or bounded poll (timeout_ms > 0).
fn recv(s: const Socket&, out: u8[>..]&, peer_host: u8[>..]&, peer_port: i32&, timeout_ms: i32 = 0) -> bool {
    if s.fd < 0 { return false; }
    out.clear();
    peer_host.clear();
    peer_port = 0;
    let n = if timeout_ms <= 0 {
        net::recvfrom_some(s.fd, out, net_udp::MAX_PACKET, peer_host, peer_port)
    } else {
        net::recvfrom(s.fd, out, net_udp::MAX_PACKET, peer_host, peer_port, timeout_ms)
    };
    return n >= net_udp::HEADER_BYTES;
}
