// Infrastructure Encrypted UDP Transport Bridge for 64-128 Client Multiplayer (`KXS1` + Iris).
// Wraps real OS UDP sockets (`udp_transport`) with `net_secure_session` Encrypt-then-MAC +
// 64-packet anti-replay defense so tampered or replayed UDP datagrams are dropped fail-closed.
namespace net_secure_transport;

import std;
import engine.domain.net_secure_session;
import engine.infrastructure.udp_transport;

fn send_secure_udp(sock: const udp_transport::Socket&,
                   sess: net_secure_session::ClientSession&,
                   host: const u8[:], port: i32,
                   payload: const u8[:]) -> bool {
    var pkt: u8[>..] = [];
    if !net_secure_session::seal_packet(sess, payload, pkt) { return false; }
    return udp_transport::send(sock, pkt[..], host, port);
}

fn recv_secure_udp(sock: const udp_transport::Socket&,
                   sess: net_secure_session::ClientSession&,
                   out_payload: u8[>..]&,
                   out_port: i32&,
                   timeout_ms: i32 = 20) -> bool {
    var raw: u8[>..] = [];
    var peer_host: u8[>..] = [];
    if !udp_transport::recv(sock, raw, peer_host, out_port, timeout_ms) { return false; }
    return net_secure_session::open_packet(sess, raw[..], out_payload);
}
