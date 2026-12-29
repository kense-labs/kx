import std;
import os;
import vec;
import engine.domain.net_sync;
import engine.domain.net_udp;
import engine.domain.net_iris;
import engine.domain.net_prediction;
import engine.infrastructure.udp_transport;
import games.breach.interfaces.sync_client;
import games.breach.interfaces.udp_room;

fn main() {
    var hc = sync_client::Client { .. };
    var gc = sync_client::Client { .. };
    var hl = net_sync::Log { .. };
    var gl = net_sync::Log { .. };
    var hp = net_udp::Predictor { .. };
    var gp = net_udp::Predictor { .. };
    var host = udp_room::Room { log: hl, remote: hp, .. };
    var guest = udp_room::Room { log: gl, remote: gp, .. };
    assert(!udp_room::open(guest, gc, false, 0, 202));
    assert(udp_room::open(host, hc, true, 0, 101));
    defer udp_room::close(host);
    assert(udp_room::open(guest, gc, false, host.socket.port, 202));
    defer udp_room::close(guest);
    var events: net_sync::Event[>..] = [];
    var changed = false;
    for t in 12 {
        assert(udp_room::poll(guest, gc, events, changed));
        assert(udp_room::poll(host, hc, events, changed));
        if udp_room::converged(host) && udp_room::converged(guest) { break; }
        sleep_ms(1);
    }
    assert(host.ready && guest.ready && host.peer_id == 202 && guest.peer_id == 101);
    assert(udp_room::submit_event(host, hc, net_sync::EVT_RIFLE, 0, -42, 1, 12));
    assert(udp_room::submit_event(guest, gc, net_sync::EVT_DETONATE, -3000, 1000, 560, 120));
    assert(udp_room::submit_event(guest, gc, net_sync::EVT_CRATER, -2200, 1000, 450, 12));
    // Drop request 1 and deliver request 2 ahead of it. A later retransmission
    // must fill the gap and duplicate deliveries must never repeat game actions.
    udp_room::broadcast(guest, gc);
    var packet: u8[>..] = [];
    var addr: u8[>..] = [];
    var port: i32 = 0;
    var seen_gap = false;
    for t in 12 {
        assert(udp_transport::recv(host.socket, packet, addr, port, 50));
        let header, valid = net_udp::decode_header(packet);
        assert(valid);
        if header.kind == net_udp::PKT_EVENT {
            if header.seq == 1 {
                udp_room::ingest(host, hc, packet, "192.0.2.1", port, events, changed);
                udp_room::ingest(host, hc, packet, addr, port - 1, events, changed);
                udp_room::ingest(host, hc, packet[..47], addr, port, events, changed);
            } else {
                seen_gap = header.seq == 2;
                udp_room::ingest(host, hc, packet, addr, port, events, changed);
                break;
            }
        }
    }
    assert(seen_gap && host.accepted == 0 && hc.last_seq == 1 && events.len == 0);
    udp_room::broadcast(guest, gc);
    udp_room::broadcast(guest, gc);
    udp_room::movement(guest, float3 { -3.0, 0.0, 2.5 }, 10);
    udp_room::movement(host, float3 { 1.5, 0.0, -0.5 }, 12);
    var h_events: i64 = 0;
    var g_events: i64 = 0;
    for t in 20 {
        assert(udp_room::poll(host, hc, events, changed));
        h_events += events.len;
        assert(udp_room::poll(guest, gc, events, changed));
        g_events += events.len;
        if udp_room::converged(host) && udp_room::converged(guest) && host.accepted == 2 { break; }
        sleep_ms(1);
    }
    assert(udp_room::converged(host) && udp_room::converged(guest));
    assert(hc.digest == gc.digest && gc.last_seq == 3 && h_events == 2 && g_events == 1);
    assert(host.log.events[1].x_mm == -3000 && guest.log.events[0].y_mm == -42);
    assert(host.remote.state.pos_x_mm == -3000 && guest.remote.state.pos_z_mm == -500);
    assert(host.remote.reconciles == 1 && guest.remote.reconciles == 1);
    let digest = gc.digest;
    assert(!udp_room::request_reset(guest, gc, 1));
    assert(udp_room::request_reset(host, hc, 1));
    var resets: i64 = 0;
    for t in 12 {
        assert(udp_room::poll(host, hc, events, changed));
        assert(udp_room::poll(guest, gc, events, changed));
        if changed { resets += 1; }
        if udp_room::converged(host) && udp_room::converged(guest) { break; }
        sleep_ms(1);
    }
    udp_room::ingest(host, hc, packet, addr, port, events, changed);
    assert(resets == 1 && host.log.epoch == 2 && guest.log.epoch == 2);
    assert(guest.log.scenario == 1 && guest.requests.len == 0 && guest.remote.reconciles == 0);
    assert(guest.log.events.len == 0 && host.log.events.len == 0 && host.remote_events == 0);
    assert(udp_room::converged(host) && udp_room::converged(guest));
    udp_room::expire(host, host.last_seen_ns + udp_room::SILENCE_NS);
    assert(!host.ready && host.peer_id == 202 && host.peer_port == guest.socket.port);
    for t in 12 {
        assert(udp_room::poll(guest, gc, events, changed));
        assert(udp_room::poll(host, hc, events, changed));
        if udp_room::converged(host) { break; }
        sleep_ms(1);
    }
    assert(udp_room::converged(host) && host.peer_id == 202);
    // Live UE5 Iris Bit-Packed Delta + 64-Tick Server Lag-Comp Rewind inside Production `udp_room`!
    var h_iris = net_iris::ReplicationState { .. };
    var g_iris = net_iris::ReplicationState { .. };
    assert(udp_room::send_iris_control(host, 0, 0));
    assert(udp_room::send_iris_control(guest, 0, 0));
    for _t in 8 {
        let _ = udp_room::poll_with_iris(host, hc, h_iris, events, changed);
        let _ = udp_room::poll_with_iris(guest, gc, g_iris, events, changed);
        if host.iris_conn == 0 && guest.iris_conn == 0 { break; }
        sleep_ms(1);
    }
    assert(h_iris.compact_v1[0] && g_iris.compact_v1[0]);
    // Fits the general bitstream but exceeds this room's 1100-byte payload.
    // Reject before reserving a sequence or changing delivery accounting.
    var oversized = net_iris::ReplicationState { .. };
    for i in 66 {
        assert(net_iris::spawn_obj(oversized, i, (i+1) as u32, float3 { 0,0,0 },
                                   float4 { 0,0,0,1 }, 1, 0));
    }
    assert(udp_room::send_iris_delta(host, oversized, 0) == 0);
    assert(oversized.next_sequence[0] == 1 && oversized.last_sent_sequence[0] == 0 &&
           oversized.last_ack_sequence[0] == 0 && oversized.bytes_sent == 0 && oversized.fields_sent == 0);
    assert(net_iris::dirty_object_count(oversized,0) == 66 && host.iris_pending.len == 0 &&
           host.iris_pending_count == 0 && host.iris_sent_conn == -1);

    assert(net_iris::spawn_obj(h_iris, 0, 777, float3 { 6.5, 1.0, -3.25 }, float4 { 0.0, 0.0, 0.0, 1.0 }, 100, 1));
    assert(udp_room::send_iris_delta(host, h_iris, 0) == 1);
    var iris_rx: i64 = 0;
    for _t in 8 {
        iris_rx += udp_room::poll_with_iris(guest, gc, g_iris, events, changed);
        if iris_rx >= 1 { break; }
        sleep_ms(1);
    }
    assert(iris_rx == 1 && abs(g_iris.objs[0].pos.x - 6.5) < 0.05 && g_iris.objs[0].health == 100);
    assert(net_iris::last_ack_sequence(h_iris, 0) == 0);
    assert(net_iris::dirty_object_count(h_iris, 0) == 1);
    // A normal room poll drops the first Iris ACK. Retry the identical packet.
    assert(udp_room::poll(host, hc, events, changed));
    assert(net_iris::last_ack_sequence(h_iris, 0) == 0);
    net_iris::set_health(h_iris, 0, 33);
    assert(udp_room::send_iris_delta(host, h_iris, 0) == 1);
    assert(net_iris::last_sent_sequence(h_iris, 0) == 1);
    for _t in 8 {
        assert(udp_room::poll_with_iris(guest, gc, g_iris, events, changed) == 0);
        let _ = udp_room::poll_with_iris(host, hc, h_iris, events, changed);
        if net_iris::last_ack_sequence(h_iris, 0) == 1 { break; }
        sleep_ms(1);
    }
    assert(net_iris::last_ack_sequence(h_iris, 0) == 1 && g_iris.objs[0].health == 100);
    let before_delta = h_iris.bytes_sent;
    assert(udp_room::send_iris_delta(host, h_iris, 0) == 1);
    for _t in 8 {
        if udp_room::poll_with_iris(guest, gc, g_iris, events, changed) >= 1 { break; }
        sleep_ms(1);
    }
    assert(g_iris.objs[0].health == 33);
    assert(h_iris.bytes_sent - before_delta == 4);
    assert(udp_room::send_iris_delta(host, h_iris, 1) == 0);
    for _t in 8 {
        let _ = udp_room::poll_with_iris(host, hc, h_iris, events, changed);
        if net_iris::last_ack_sequence(h_iris, 0) == 2 { break; }
        sleep_ms(1);
    }
    assert(net_iris::last_ack_sequence(h_iris, 0) == 2 && host.iris_pending.len == 0);
    var lag_srv = net_prediction::LagCompServer { .. };
    for tk in 1..20 {
        let ps: float3[1] = [float3 { tk * 0.25, 1.0, -6.0 }];
        let rs: f32[1] = [0.65];
        net_prediction::record_server_tick(lag_srv, tk, 1, ps[..], rs[..]);
    }
    let hid, hd = udp_room::validate_rewound_hit(lag_srv, 10, float3 { 2.5, 1.0, 0.0 }, float3 { 0.0, 0.0, -1.0 }, 20.0);
    assert(hid == 0 && hd > 4.5 && hd < 6.5 && lag_srv.rewinds == 1);

    udp_room::close(guest);
    udp_room::close(host);
    assert(guest.socket.fd < 0 && host.socket.fd < 0);
    print("ok udp_room: 3 ordered events digest=", digest, " + Iris delta + 64-tick LagComp Rewind, loopback, retry, duplicates, positions and reset");
}
