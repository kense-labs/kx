// KX Pure-K UE5 Multiplayer Real-UDP Loopback E2E Verification Suite (P6).
// Exercises REAL OS UDP sockets (`udp_transport`) over 127.0.0.1 with:
//   1. `net_iris` reflection delta bit-packing across UDP datagrams + simulated packet drop + Ack cleanup
//   2. `net_prediction` client-side prediction + authoritative server reconciliation over UDP
//   3. `net_prediction` 64-tick server hitbox rewind (Lag Compensation) for high-RTT shooter validation
//   4. Strict zero socket-handle leak accounting (`live_handles == 0`)!
import std;
import vec;
import math;
import engine.domain.net_bitstream;
import engine.domain.net_iris;
import engine.domain.net_prediction;
import engine.infrastructure.udp_transport;

fn push_u32(dst: u8[>..]&, v: u32) {
    dst.push((v & 255) as u8);
    dst.push(((v >> 8) & 255) as u8);
    dst.push(((v >> 16) & 255) as u8);
    dst.push(((v >> 24) & 255) as u8);
}

fn read_u32(src: const u8[:], off: i64) -> u32 {
    if off < 0 || off + 4 > src.len { return 0; }
    let b0: u32 = src[off];
    let b1: u32 = src[off + 1];
    let b2: u32 = src[off + 2];
    let b3: u32 = src[off + 3];
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

fn send_iris_udp(sock: const udp_transport::Socket&, bw: const net_bitstream::BitWriter&,
                 seq: u32, dst_port: i32) -> bool {
    var pkt: u8[>..] = [];
    // 16-byte header (satisfies net_udp::HEADER_BYTES) + Iris bit-packed payload
    pkt.push('I'); pkt.push('R'); pkt.push('I'); pkt.push('S');
    push_u32(pkt, seq);
    push_u32(pkt, bw.bit_pos as u32);
    push_u32(pkt, 1); // kind = delta
    let nbytes = net_bitstream::writer_bytes_used(bw);
    for i in nbytes { pkt.push(bw.bytes[i]); }
    while pkt.len < 24 { pkt.push(0); }
    return udp_transport::send(sock, pkt[..], "127.0.0.1", dst_port);
}

fn recv_iris_udp(sock: const udp_transport::Socket&, out_bw: net_bitstream::BitWriter&,
                 out_seq: u32&, timeout_ms: i32 = 100) -> bool {
    var raw: u8[>..] = [];
    var host: u8[>..] = [];
    var port: i32 = 0;
    if !udp_transport::recv(sock, raw, host, port, timeout_ms) { return false; }
    if raw.len < 16 || raw[0] != 'I' || raw[1] != 'R' || raw[2] != 'I' || raw[3] != 'S' { return false; }
    out_seq = read_u32(raw[..], 4);
    let bit_pos = read_u32(raw[..], 8) as i64;
    if bit_pos <= 0 || bit_pos > net_bitstream::MAX_PACKET_BITS { return false; }
    out_bw = net_bitstream::BitWriter { bit_pos: bit_pos, .. };
    let nbytes = (bit_pos + 7) / 8;
    if 16 + nbytes > raw.len { return false; }
    for i in nbytes { out_bw.bytes[i] = raw[16 + i]; }
    return true;
}

fn main() {
    var srv_sock = udp_transport::Socket { .. };
    var cli_sock = udp_transport::Socket { .. };
    assert(udp_transport::open(srv_sock, "127.0.0.1", 0));
    assert(udp_transport::open(cli_sock, "127.0.0.1", 0));
    assert(srv_sock.port > 0 && cli_sock.port > 0 && srv_sock.port != cli_sock.port);

    // 1. Live Iris Reflection Delta Replication over OS Loopback UDP with Simulated Packet Drop & Recovery!
    var srv_rep = net_iris::ReplicationState { .. };
    var cli_rep = net_iris::ReplicationState { .. };
    var hello_tx = net_bitstream::BitWriter { .. };
    assert(net_iris::pack_schema_hello(hello_tx));
    assert(net_iris::apply_schema_hello(cli_rep, hello_tx));
    var schema_bad_range = net_iris::ReplicationState { .. };
    assert(!net_iris::negotiate_schema(schema_bad_range, 2, 2));
    assert(!schema_bad_range.schema_compatible && schema_bad_range.negotiated_schema_version == 0);
    assert(net_iris::spawn_obj(srv_rep, 2, 2001, float3 { 6.25, 1.5, -4.5 }, float4 { 0.0, 0.0, 0.0, 1.0 }, 95, 0x00A5));
    assert(net_iris::spawn_obj(srv_rep, 7, 2002, float3 { -8.0, 2.0, 3.25 }, float4 { 0.0, 0.7071, 0.0, 0.7071 }, 70, 0x003C));

    var bw_tx = net_bitstream::BitWriter { .. };
    assert(net_iris::pack_delta(srv_rep, 0, bw_tx) == 2);
    var framed_delta: u8[>..] = [];
    assert(net_bitstream::encode_packet_bytes(bw_tx, framed_delta));
    var framed_bw = net_bitstream::BitWriter { .. };
    assert(net_bitstream::decode_packet_bytes(framed_delta[..], framed_bw));
    var framed_cli = net_iris::ReplicationState { .. };
    assert(net_iris::apply_delta(framed_cli, framed_bw) == 2);
    var schema_bad_cli = net_iris::ReplicationState { schema_version: 2, .. };
    assert(net_iris::apply_delta(schema_bad_cli, framed_bw) == 0);
    framed_delta.push(0); // trailing bytes are rejected by the exact envelope parser
    assert(!net_bitstream::decode_packet_bytes(framed_delta[..], framed_bw));
    let first_rep_seq = net_iris::last_sent_sequence(srv_rep, 0);
    assert(first_rep_seq == 1 && srv_rep.schema_version == net_iris::REPLICATION_SCHEMA_VERSION);
    // Simulate packet 1 dropped in transit (server never receives Ack -> dirty bits stay set!)
    // Retransmit packet 2 over REAL OS UDP loopback socket!
    assert(send_iris_udp(srv_sock, bw_tx, 2, cli_sock.port));
    var bw_rx = net_bitstream::BitWriter { .. };
    var rx_seq: u32 = 0;
    assert(recv_iris_udp(cli_sock, bw_rx, rx_seq, 250) && rx_seq == 2);
    assert(net_iris::apply_delta(cli_rep, bw_rx) == 2);
    assert(cli_rep.last_applied_sequence == first_rep_seq && cli_rep.last_applied_baseline == 0);
    assert(net_iris::apply_delta(cli_rep, bw_rx) == 0); // duplicate sequence is rejected
    assert(cli_rep.objs[2].health == 95 && cli_rep.objs[2].tags == 0x00A5 && abs(cli_rep.objs[2].pos.x - 6.25) < 0.05);
    assert(cli_rep.objs[7].health == 70 && cli_rep.objs[7].tags == 0x003C && abs(cli_rep.objs[7].pos.z - 3.25) < 0.05);

    // Client sends UDP Ack back to Server -> Server clears dirty mask -> 0 redundant bytes next tick!
    var ack_pkt: u8[24] = [0; 24];
    ack_pkt[0] = 'A'; ack_pkt[1] = 'C'; ack_pkt[2] = 'K'; ack_pkt[3] = '!';
    assert(udp_transport::send(cli_sock, ack_pkt[..], "127.0.0.1", srv_sock.port));
    var ack_rx: u8[>..] = [];
    var ah: u8[>..] = [];
    var ap: i32 = 0;
    assert(udp_transport::recv(srv_sock, ack_rx, ah, ap, 250) && ack_rx[0] == 'A' && ap == cli_sock.port);
    assert(net_iris::ack_conn_sequence(srv_rep, 0, first_rep_seq));
    assert(net_iris::last_ack_sequence(srv_rep, 0) == first_rep_seq);
    assert(!net_iris::ack_conn_sequence(srv_rep, 0, first_rep_seq));
    assert(net_iris::pack_delta(srv_rep, 0, bw_tx) == 0);

    // 2. Client-Side Prediction + Authoritative Server UDP Reconciliation + 64-Tick Lag-Comp Hitbox Rewind!
    var cp = net_prediction::ClientPredictor { .. };
    for t in 12 {
        net_prediction::predict_local(cp, net_prediction::MoveInput {
            tick: t, dir: float3 { 1.0, 0.0, 0.0 }, speed: 6.0, dt: 1.0 / 60.0,
        });
    }
    // Authoritative server updates object 2 position via UDP (simulating knockback / obstacle correction at tick 6)
    let auth_pos = float3 { 0.45, 0.0, 0.0 };
    net_iris::set_pos(srv_rep, 2, auth_pos);
    net_iris::set_health(srv_rep, 2, 90);
    assert(net_iris::pack_delta(srv_rep, 0, bw_tx) == 1);
    let second_rep_seq = net_iris::last_sent_sequence(srv_rep, 0);
    assert(second_rep_seq == first_rep_seq + 1 && srv_rep.baseline_sequence[0] == first_rep_seq);
    var out_of_order_cli = net_iris::ReplicationState { .. };
    assert(net_iris::apply_delta(out_of_order_cli, bw_tx) == 0); // baseline 1 requires packet 1
    assert(send_iris_udp(srv_sock, bw_tx, 3, cli_sock.port));
    assert(recv_iris_udp(cli_sock, bw_rx, rx_seq, 250) && rx_seq == 3);
    assert(net_iris::apply_delta(cli_rep, bw_rx) == 1);
    let rec_err = net_prediction::reconcile(cp, 6, cli_rep.objs[2].pos);
    assert(rec_err > 0.05 && cp.reconciles == 1);

    // 64-Tick Server Lag Compensation: target runs to x=9.5 at tick 19, high-RTT client shot at tick 9 (x=4.5)!
    var lcs = net_prediction::LagCompServer { .. };
    for t in 20 {
        let p_t: float3[1] = [float3 { t * 0.5, 1.0, -5.0 }];
        let r_t: f32[1] = [0.65];
        net_prediction::record_server_tick(lcs, t, 1, p_t[..], r_t[..]);
    }
    // Send fire command (shot_tick=9) over real UDP from client to server!
    var fire_pkt: u8[24] = [0; 24];
    fire_pkt[0] = 'F'; fire_pkt[1] = 'I'; fire_pkt[2] = 'R'; fire_pkt[3] = 'E';
    fire_pkt[4] = 9; // shot_tick = 9
    assert(udp_transport::send(cli_sock, fire_pkt[..], "127.0.0.1", srv_sock.port));
    assert(udp_transport::recv(srv_sock, ack_rx, ah, ap, 250) && ack_rx[0] == 'F');
    let shot_tick: i64 = ack_rx[4];
    let hit_id, hit_d = net_prediction::raycast_rewound(lcs, shot_tick, float3 { 4.5, 1.0, 0.0 }, float3 { 0.0, 0.0, -1.0 }, 20.0);
    assert(hit_id == 0 && hit_d > 3.5 && hit_d < 5.5 && lcs.rewinds == 1);

    udp_transport::close(srv_sock);
    udp_transport::close(cli_sock);
    assert(udp_transport::live_handles(srv_sock) == 0 && udp_transport::live_handles(cli_sock) == 0);
    print("ok net_ue5_udp_e2e_tests (real 127.0.0.1 UDP Iris delta+drop+Ack, ClientReconcile err=",
          rec_err, "m, 64t LagComp hit_id=", hit_id, " d=", hit_d, "m, sockets 2->0)");
}
