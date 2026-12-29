// Real live-socket loopback UDP Client-Side Prediction & Server Reconciliation E2E test.
// Binds two real UDP sockets on 127.0.0.1:0, streams 30 ticks of 60Hz binary input packets
// with simulated packet loss, reordering & duplicate snapshots, and verifies zero-rubberband
// bit-exact state convergence, epoch-reset cleanup, and zero socket handle leaks.
import std;
import engine.domain.net_udp;
import engine.domain.net_bitstream;
import engine.domain.net_iris;
import engine.domain.net_prediction;
import engine.infrastructure.udp_transport;

fn transfer(src: const udp_transport::Socket&, dst: const udp_transport::Socket&,
            tx: const net_bitstream::BitWriter&) -> net_bitstream::BitWriter {
    var data: u8[>..] = [];
    var peer: u8[>..] = [];
    var port: i32 = 0;
    let n = net_bitstream::writer_bytes_used(tx);
    var frame: u8[>..] = [];
    net_udp::encode_header(net_udp::Header { version: 1, kind: net_udp::PKT_EVENT,
        epoch: 1, seq: 1, payload: n as u32, .. }, frame);
    for i in n { frame.push(tx.bytes[i]); }
    assert(udp_transport::send(src, frame[..], "127.0.0.1", dst.port));
    assert(udp_transport::recv(dst, data, peer, port, 100));
    let header, ok = net_udp::decode_header(data[..]);
    assert(ok && port == src.port && header.payload == n && n <= 1400);
    var packet = net_bitstream::BitWriter { .. };
    for i in n { packet.bytes[i] = data[net_udp::HEADER_BYTES + i]; }
    packet.bit_pos = n * 8;
    return packet;
}

fn main() {
    var srv_sock = udp_transport::Socket { .. };
    var cli_sock = udp_transport::Socket { .. };
    assert(udp_transport::open(srv_sock, "127.0.0.1", 0));
    defer udp_transport::close(srv_sock);
    assert(udp_transport::open(cli_sock, "127.0.0.1", 0));
    defer udp_transport::close(cli_sock);
    assert(srv_sock.port > 0 && cli_sock.port > 0);
    assert(udp_transport::live_handles(srv_sock) == 1);
    assert(udp_transport::live_handles(cli_sock) == 1);

    var pred = net_udp::Predictor { .. };
    var srv_state = net_udp::EntityState { epoch: 1, .. };
    var pkt: u8[>..] = [];
    var rx: u8[>..] = [];
    var peer: u8[>..] = [];
    var peer_port: i32 = 0;
    var stale_snap: u8[>..] = [];
    var srv_snap_seq: u32 = 1;
    var dropped_inputs: i64 = 0;
    var delivered_inputs: i64 = 0;

    // 1. Run 30 ticks of 60Hz client prediction over live loopback UDP
    //    Simulate 10% packet loss (ticks 6, 14, 22) + duplicate/reordered stale snapshot delivery!
    for t in 1..31 {
        let mx = (if t < 18 { 8500 } else { -4200 }) as i32;
        let mz = ((t % 5) * 1400 - 2800) as i32;
        let btn = (if t % 7 == 0 { 1 } else { 0 }) as u32;
        let cmd = net_udp::predict_input(pred, mx, mz, btn);

        // Simulate dropped input packets on ticks 6, 14, 22 (client predicted them, server never got them)
        if t == 6 || t == 14 || t == 22 {
            dropped_inputs += 1;
        } else {
            net_udp::encode_input(pred.state.epoch, pred.last_ack, pred.ack_bits, cmd, pkt);
            assert(udp_transport::send(cli_sock, pkt, "127.0.0.1", srv_sock.port));
        }

        // Server drains incoming UDP datagrams and steps authoritative entity
        let srv_wait: i32 = if t == 6 || t == 14 || t == 22 { 0 } else { 20 };
        var poll_ms = srv_wait;
        while udp_transport::recv(srv_sock, rx, peer, peer_port, poll_ms) {
            poll_ms = 0;
            var h = net_udp::Header { .. };
            var ic = net_udp::InputCmd { .. };
            if net_udp::decode_input(rx, h, ic) && h.epoch == srv_state.epoch && ic.seq > srv_state.ack_seq {
                net_udp::step_entity(srv_state, ic);
                srv_state.ack_seq = ic.seq;
                delivered_inputs += 1;
            }
        }

        // Server broadcasts snapshot every 5 ticks (and saves an early snapshot to replay out-of-order!)
        var sent_snap = false;
        if t % 5 == 0 {
            net_udp::encode_snapshot(srv_snap_seq, srv_state.ack_seq, 0, srv_state, pkt);
            srv_snap_seq += 1;
            if t == 10 { stale_snap.clear(); stale_snap.append(pkt); }
            assert(udp_transport::send(srv_sock, pkt, "127.0.0.1", cli_sock.port));
            sent_snap = true;
        }

        // Inject stale out-of-order snapshot at tick 21 (must be ignored by MonotonicAck!)
        if t == 21 && stale_snap.len > 0 {
            assert(udp_transport::send(srv_sock, stale_snap, "127.0.0.1", cli_sock.port));
            sent_snap = true;
        }

        // Client receives snapshots & reconciles
        var cli_wait: i32 = if sent_snap { 20 } else { 0 };
        while udp_transport::recv(cli_sock, rx, peer, peer_port, cli_wait) {
            cli_wait = 0;
            var h = net_udp::Header { .. };
            var auth = net_udp::EntityState { .. };
            if net_udp::decode_snapshot(rx, h, auth) {
                let prev_ack = pred.last_ack;
                let _ = net_udp::reconcile(pred, auth);
                assert(pred.last_ack >= prev_ack);
                assert(pred.pending.len <= net_udp::MAX_PENDING);
            }
        }
    }

    // Drain any final in-flight snapshot with short bounded poll
    if udp_transport::recv(cli_sock, rx, peer, peer_port, 50) {
        var h = net_udp::Header { .. };
        var auth = net_udp::EntityState { .. };
        if net_udp::decode_snapshot(rx, h, auth) {
            let _ = net_udp::reconcile(pred, auth);
        }
    }

    // After tick 30 snapshot (seq 30 acked), all pending inputs are acked & client matches server bit-for-bit!
    assert(dropped_inputs == 3);
    assert(delivered_inputs == 27);
    assert(pred.pending.len == 0);
    assert(pred.state.pos_x_mm == srv_state.pos_x_mm);
    assert(pred.state.pos_z_mm == srv_state.pos_z_mm);
    assert(pred.state.vel_x_mm == srv_state.vel_x_mm);
    assert(pred.state.vel_z_mm == srv_state.vel_z_mm);
    assert(pred.state.digest == srv_state.digest && srv_state.digest != 0);
    assert(pred.reconciles >= 5);
    let ep1_digest = srv_state.digest;

    // 2. Test unacked prediction + authoritative divergence + Epoch Reset clearing stale pending inputs!
    let _ = net_udp::predict_input(pred, 9000, 0, 1);
    let _ = net_udp::predict_input(pred, 9000, 0, 0);
    assert(pred.pending.len == 2);

    // Server advances to Epoch 2 (scenario reset) and sends fresh authoritative snapshot over UDP
    srv_state = net_udp::EntityState { epoch: 2, tick: 0, ack_seq: 0, .. };
    net_udp::encode_snapshot(srv_snap_seq, 0, 0, srv_state, pkt);
    assert(udp_transport::send(srv_sock, pkt, "127.0.0.1", cli_sock.port));
    assert(udp_transport::recv(cli_sock, rx, peer, peer_port, 100));
    var rh = net_udp::Header { .. };
    var rst = net_udp::EntityState { .. };
    assert(net_udp::decode_snapshot(rx, rh, rst));
    pred.ack_bits = 15;
    assert(net_udp::reconcile(pred, rst));
    assert(pred.state.epoch == 2);
    assert(pred.pending.len == 0);
    assert(pred.state.pos_x_mm == 0 && pred.state.pos_z_mm == 0);

    // Sequence numbers are local to the epoch. Verify the very next
    // command on the wire, including a join after a non-zero authority ACK.
    assert(pred.next_seq == 1 && pred.last_ack == 0 && pred.ack_bits == 0);
    let first = net_udp::predict_input(pred, -1400, 30, 0);
    assert(first.seq == 1 && first.tick == 1);
    net_udp::encode_input(pred.state.epoch, pred.last_ack, pred.ack_bits, first, pkt);
    assert(udp_transport::send(cli_sock, pkt, "127.0.0.1", srv_sock.port));
    assert(udp_transport::recv(srv_sock, rx, peer, peer_port, 100));
    var restarted = net_udp::InputCmd { .. };
    assert(net_udp::decode_input(rx, rh, restarted));
    assert(rh.epoch == 2 && restarted.seq == 1 && restarted.move_x == -1400);
    let joined = net_udp::EntityState { epoch: 3, tick: 150, ack_seq: 27, .. };
    assert(net_udp::reconcile(pred, joined));
    assert(pred.pending.len == 0 && pred.last_ack == 27 && pred.next_seq == 28);
    let after_join = net_udp::predict_input(pred, -300, 200, 0);
    assert(after_join.seq == 28 && after_join.tick == 151);
    assert(!net_udp::reconcile(pred, rst));
    assert(net_udp::reconcile(pred, joined));
    assert(pred.pending.len == 1 && pred.next_seq == 29 && pred.state.tick == 151);

    // A wire sequence of zero is invalid. Exhaustion must leave prediction
    // and the last pending input intact until a newer epoch arrives.
    var last = net_udp::EntityState { epoch: 4, tick: 11, ack_seq: 4294967294, .. };
    assert(net_udp::reconcile(pred, last));
    let final_cmd = net_udp::predict_input(pred, 0, -200, 0);
    assert(final_cmd.seq == 4294967295 && pred.next_seq == 0);
    let exhausted = net_udp::predict_input(pred, 1, 2, 3);
    assert(exhausted.seq == 0 && pred.pending.len == 1 && pred.state.tick == 12);
    last.epoch = 5;
    last.ack_seq = 4294967295;
    assert(net_udp::reconcile(pred, last));
    assert(pred.next_seq == 0 && pred.pending.len == 0);
    last.epoch = 6;
    last.ack_seq = 0;
    assert(net_udp::reconcile(pred, last));
    assert(pred.next_seq == 1);
    print("ok epoch sequence restart, late join, stale snapshots and sequence exhaustion");

    // UE5 Iris Bit-Packed Delta Replication + Client Prediction + Server 64-Tick Lag-Comp Rewind over Real UDP!
    var srv_iris = net_iris::ReplicationState { .. };
    var cli_iris = net_iris::ReplicationState { .. };
    assert(net_iris::spawn_obj(srv_iris, 0, 1001, float3 { 12.5, 1.0, -4.25 }, float4 { 0.0, 0.0, 0.0, 1.0 }, 100, 7));
    assert(net_iris::spawn_obj(srv_iris, 1, 1002, float3 { -3.0, 2.0, 8.0 }, float4 { 0.0, 0.0, 0.0, 1.0 }, 85, 3));
    var ibw = net_bitstream::BitWriter { .. };
    let n_packed = net_iris::pack_delta(srv_iris, 0, ibw);
    let ibytes = net_bitstream::writer_bytes_used(ibw);
    assert(n_packed == 2 && ibytes > 0 && ibytes < 64);
    assert(udp_transport::send(srv_sock, ibw.bytes[..ibytes], "127.0.0.1", cli_sock.port));
    assert(udp_transport::recv(cli_sock, rx, peer, peer_port, 100));
    var cli_bw = net_bitstream::BitWriter { .. };
    for bi in min(rx.len, 1400) { cli_bw.bytes[bi] = rx[bi]; }
    cli_bw.bit_pos = rx.len * 8;
    assert(net_iris::apply_delta(cli_iris, cli_bw) == 2);
    assert(abs(cli_iris.objs[0].pos.x - 12.5) < 0.05 && cli_iris.objs[1].health == 85);
    var ack_frame: u8[>..] = [];
    net_udp::encode_header(net_udp::Header { version: 1, kind: net_udp::PKT_ACK_ONLY,
        epoch: 1, seq: 1, ack: cli_iris.last_applied_sequence, .. }, ack_frame);
    assert(udp_transport::send(cli_sock, ack_frame[..], "127.0.0.1", srv_sock.port));
    assert(udp_transport::recv(srv_sock, rx, peer, peer_port, 100));
    let ack_header, ack_ok = net_udp::decode_header(rx[..]);
    assert(ack_ok && peer_port == cli_sock.port && ack_header.kind == net_udp::PKT_ACK_ONLY);
    assert(net_iris::ack_conn_sequence(srv_iris, 0, ack_header.ack));
    // Exchange the optional extension only after establishing a v1 baseline.
    var offer = net_bitstream::BitWriter { .. };
    assert(net_iris::pack_compact_hello(offer));
    var malformed = offer;
    malformed.bytes[6] = 2;
    assert(!net_iris::accept_compact_hello(srv_iris, 0, transfer(cli_sock, srv_sock, malformed)));
    let peer_offer = transfer(cli_sock, srv_sock, offer);
    assert(net_iris::accept_compact_hello(srv_iris, 0, peer_offer));
    // Single-field health mutation packs in <= 4 bytes; wrap in standard net_udp header envelope over live UDP!
    net_iris::set_health(srv_iris, 0, 42);
    assert(net_iris::pack_delta(srv_iris, 0, ibw) == 1);
    let dbytes = net_bitstream::writer_bytes_used(ibw);
    assert(dbytes <= 4);
    var framed: u8[>..] = [];
    net_udp::encode_header(net_udp::Header { version: 1, kind: net_udp::PKT_EVENT,
        epoch: 1, seq: 2, payload: dbytes as u32, .. }, framed);
    framed.resize(net_udp::HEADER_BYTES + dbytes, 0);
    for bi in dbytes { framed[net_udp::HEADER_BYTES + bi] = ibw.bytes[bi]; }
    assert(udp_transport::send(srv_sock, framed[..], "127.0.0.1", cli_sock.port));
    assert(udp_transport::recv(cli_sock, rx, peer, peer_port, 100));
    assert(rx.len == net_udp::HEADER_BYTES + dbytes);
    cli_bw = net_bitstream::BitWriter { .. };
    for bi in dbytes { cli_bw.bytes[bi] = rx[net_udp::HEADER_BYTES + bi]; }
    cli_bw.bit_pos = dbytes * 8;
    assert(net_iris::apply_delta(cli_iris, cli_bw) == 0); // no local negotiation yet
    let server_offer = transfer(srv_sock, cli_sock, offer);
    assert(net_iris::accept_compact_hello(cli_iris, 0, server_offer));
    var bad = ibw;
    bad.bit_pos -= 8;
    assert(net_iris::apply_delta(cli_iris, transfer(srv_sock, cli_sock, bad)) == 0);
    bad = ibw;
    bad.bytes[0] = 131; // sequence 3 requires baseline 2
    assert(net_iris::apply_delta(cli_iris, transfer(srv_sock, cli_sock, bad)) == 0);
    bad = ibw;
    bad.bytes[2] = 0; // zero field mask
    assert(net_iris::apply_delta(cli_iris, transfer(srv_sock, cli_sock, bad)) == 0);
    // A second invalid record must not commit the valid first record.
    bad = ibw;
    bad.bit_pos -= 1;
    assert(net_bitstream::write_bits(bad, 1, 1));
    assert(net_bitstream::write_bits(bad, 1, 8));
    assert(net_bitstream::write_bits(bad, 0, 4));
    assert(net_bitstream::write_bits(bad, 0, 1));
    assert(net_iris::apply_delta(cli_iris, transfer(srv_sock, cli_sock, bad)) == 0);
    assert(cli_iris.last_applied_sequence == 1 && cli_iris.objs[0].health == 100);
    assert(net_iris::apply_delta(cli_iris, cli_bw) == 1 && cli_iris.objs[0].health == 42);

    assert(net_iris::apply_delta(cli_iris, transfer(srv_sock, cli_sock, ibw)) == 0);
    net_iris::set_health(srv_iris, 0, 43); // changed again before ACK
    assert(net_iris::ack_conn_sequence(srv_iris, 0, 2));
    assert(!net_iris::ack_conn_sequence(srv_iris, 0, 2));
    assert(net_iris::pack_delta(srv_iris, 0, ibw) == 1);
    let lost = ibw;
    assert(net_iris::pack_delta(srv_iris, 0, ibw) == 1);
    assert(net_bitstream::writer_bytes_used(ibw) == 12); // gap uses legacy header
    bad = ibw;
    bad.bytes[5] = 1;
    assert(net_iris::apply_delta(cli_iris, transfer(srv_sock, cli_sock, bad)) == 0);
    assert(net_iris::apply_delta(cli_iris, transfer(srv_sock, cli_sock, ibw)) == 1);
    assert(cli_iris.objs[0].health == 43 && cli_iris.last_applied_sequence == 4);
    assert(net_iris::apply_delta(cli_iris, transfer(srv_sock, cli_sock, lost)) == 0);
    assert(!net_iris::ack_conn_sequence(srv_iris, 0, 3));
    assert(net_iris::ack_conn_sequence(srv_iris, 0, 4));
    for c in 1..64 {
        assert(!srv_iris.compact_v1[c] && net_iris::pack_delta(srv_iris, c, ibw) == 2);
        assert(net_iris::ack_conn_sequence(srv_iris, c, 1));
        assert(net_iris::dirty_object_count(srv_iris, c) == 0);
    }
    net_iris::set_health(srv_iris, 0, 44);
    assert(net_iris::pack_delta(srv_iris, 63, ibw) == 1);
    assert(net_bitstream::writer_bytes_used(ibw) == 12);
    assert(net_iris::apply_delta_for(cli_iris, 63, ibw) == 0);
    assert(!net_iris::accept_compact_hello(srv_iris, 64, offer));
    srv_iris.next_sequence[63] = 4294967295;
    assert(net_iris::pack_delta(srv_iris, 63, ibw) == 1);
    assert(net_iris::pack_delta(srv_iris, 63, ibw) == 0 && ibw.bit_pos == 0);
    assert(net_iris::last_sent_sequence(srv_iris, 0) == 4);
    // Exhaust the absolute compact range. No modulo alias with an old datagram.
    for seq in 5..129 {
        net_iris::set_health(srv_iris, 0, seq as i32);
        assert(net_iris::pack_delta(srv_iris, 0, ibw) == 1);
        let expected_bytes: i64 = if seq <= 127 { 4 } else { 12 };
        assert(net_bitstream::writer_bytes_used(ibw) == expected_bytes);
        assert(net_iris::apply_delta(cli_iris, ibw) == 1);
        assert(net_iris::ack_conn_sequence(srv_iris, 0, seq as u32));
    }
    assert(net_iris::apply_delta(cli_iris, cli_bw) == 0);
    assert(cli_iris.last_applied_sequence == 128 && cli_iris.objs[0].health == 128);
    // Oversized packets are never partially published or acknowledged.
    for slot in 2..100 {
        assert(net_iris::spawn_obj(srv_iris, slot, slot as u32, float3 { 0.0, 0.0, 0.0 },
            float4 { 0.0, 0.0, 0.0, 1.0 }, 100, 0));
    }
    let sent_fields = srv_iris.fields_sent;
    assert(net_iris::pack_delta(srv_iris, 0, ibw) == 0 && ibw.bit_pos == 0);
    assert(srv_iris.fields_sent == sent_fields && srv_iris.next_sequence[0] == 129);
    assert(!net_iris::ack_conn_sequence(srv_iris, 0, 129));

    // Server Lag-Compensation 64-Tick Rewind + Client Prediction Reconciliation over live session
    var cpred = net_prediction::ClientPredictor { .. };
    var lag_srv = net_prediction::LagCompServer { .. };
    for t in 1..25 {
        net_prediction::predict_local(cpred, net_prediction::MoveInput {
            tick: t, dir: float3 { 1.0, 0.0, 0.0 }, speed: 6.0, dt: 1.0 / 60.0,
        });
        let tpos: float3[1] = [float3 { t * 0.2, 1.0, -5.0 }];
        let trad: f32[1] = [0.65];
        net_prediction::record_server_tick(lag_srv, t, 1, tpos[..], trad[..]);
    }
    let rec_err = net_prediction::reconcile(cpred, 20, float3 { 1.5, 0.0, 0.0 });
    assert(rec_err > 0.1 && cpred.reconciles == 1);
    // Shooter with 10-tick RTT shoots where target WAS at tick 14 (x = 2.8, z = -5.0): rewound raycast MUST hit!
    let hit_id, hit_d = net_prediction::raycast_rewound(lag_srv, 14, float3 { 2.8, 1.0, 0.0 }, float3 { 0.0, 0.0, -1.0 }, 20.0);
    assert(hit_id == 0 && hit_d > 3.5 && hit_d < 5.5 && lag_srv.rewinds == 1);
    print("ok UDP Iris delta (", ibytes, "B full / ", dbytes, "B hp-delta) + ClientPrediction + ServerLagComp Rewind");

    // Explicit close check (defer is idempotent)
    udp_transport::close(cli_sock);
    udp_transport::close(srv_sock);
    assert(udp_transport::live_handles(cli_sock) == 0);
    assert(udp_transport::live_handles(srv_sock) == 0);

    print("ok udp_sync_e2e: 30 ticks (3 dropped, stale rejected) converged digest=",
          ep1_digest, " reconciles=", pred.reconciles, " epoch2 reset clean, 0 socket leaks");
}
