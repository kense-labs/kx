// Optional two-process loopback room. The host orders destruction events,
// while each seat owns the XZ position of its own observer marker.
namespace udp_room;

import std;
import vec;
import engine.domain.net_sync;
import engine.domain.net_udp;
import engine.domain.net_bitstream;
import engine.domain.net_iris;
import engine.domain.net_prediction;
import engine.infrastructure.udp_transport;
import games.breach.domain.scenarios;
import games.breach.interfaces.sync_client;

let LOOPBACK = "127.0.0.1";
let BATCH: i64 = 8;
let SILENCE_NS: i64 = 3000000000;
let IRIS_MAGIC: u32 = 1230129491; // "IRIS" framed inside >=24B UDP envelope (keeps CBMC R6 KXU1 untouched!)

let IRIS_CONTROL: u32 = 0x49524331;

root struct Room {
    // A room has one pinned peer. Keep one datagram until the peer ACKs it.
    iris_offered: i64 = -1,
    iris_conn: i64 = -1,
    iris_sent_conn: i64 = -1,
    iris_pending: u8[>..] = [],
    iris_pending_count: i64 = 0,
    iris_received: u8[>..] = [],
    log:           net_sync::Log&,
    remote:        net_udp::Predictor&,
    socket:        udp_transport::Socket = udp_transport::Socket { .. },
    hosting:       bool = false,
    ready:         bool = false,
    peer_port:     i32 = 0,
    peer_id:       i64 = 0,
    peer_ack:      i64 = 0,  // Consecutive records accepted by the other seat.
    peer_seq:      i64 = 0,
    peer_digest:   u64 = 0,
    accepted:      i64 = 0,  // Guest requests committed by the host this epoch.
    requests:      net_sync::Event[>..] = [],
    heartbeat:     u32 = 0,
    received:      u32 = 0,
    last_seen_ns:  i64 = 0,
    last_move:     u32 = 0,
    sent_move:     u32 = 0,
    local_x:       i64 = 0,
    local_z:       i64 = 0,
    last_tick:     i64 = -1,
    remote_events: i64 = 0,
}

fn mirror(r: const Room&, c: sync_client::Client&) {
    c.epoch = r.log.epoch;
    c.last_seq = r.log.last_seq;
    c.digest = r.log.digest;
}

fn begin_epoch(r: Room&, c: sync_client::Client&, epoch: i64, scenario: i64) {
    r.log.epoch = epoch - 1;
    net_sync::reset_epoch(r.log, scenario);
    r.iris_offered = -1;
    r.iris_conn = -1;
    r.iris_sent_conn = -1;
    r.iris_pending.clear();
    r.iris_received.clear();
    r.iris_pending_count = 0;
    r.requests.clear();
    r.accepted = 0;
    r.peer_ack = 0;
    r.peer_seq = 0;
    r.peer_digest = 0;
    r.remote_events = 0;
    r.last_tick = -1;
    r.last_move = 0;
    r.sent_move = 0;
    r.remote.state = net_udp::EntityState { epoch: epoch as u32, .. };
    r.remote.pending.clear();
    r.remote.next_seq = 1;
    r.remote.last_ack = 0;
    r.remote.ack_bits = 0;
    r.remote.reconciles = 0;
    r.remote.replayed_cmds = 0;
    mirror(r, c);
}

fn open(r: Room&, c: sync_client::Client&, hosting: bool, port: i32, client_id: i64) -> bool {
    if port < 0 || port > 65535 || (!hosting && port == 0) || client_id < 1 || client_id > 999999999 { return false; }
    if !udp_transport::open(r.socket, LOOPBACK, if hosting { port } else { 0 }) { return false; }
    r.hosting = hosting;
    r.peer_port = if hosting { 0 } else { port };
    r.peer_id = 0;
    r.heartbeat = 0;
    r.received = 0;
    r.last_seen_ns = 0;
    r.ready = false;
    c.connected = true;
    c.client_id = client_id;
    c.seat = if hosting { 1 } else { 2 };
    begin_epoch(r, c, 1, scenarios::WATCHTOWER);
    return true;
}

fn close(r: Room&) {
    udp_transport::close(r.socket);
    r.ready = false;
}

// Keep the existing HTTP/KRun path unchanged unless an explicit UDP slot is open.
fn request_reset(r: Room&, c: sync_client::Client&, scenario: i64) -> bool {
    if r.socket.fd < 0 { return sync_client::request_reset(c, scenario); }
    if !r.hosting || scenario < 0 || scenario >= scenarios::COUNT || c.epoch >= 4294967295 { return false; }
    begin_epoch(r, c, c.epoch + 1, scenario);
    return true;
}

fn submit_event(r: Room&, c: sync_client::Client&, kind: i64, x: i64, y: i64, z: i64, param: i64) -> bool {
    if r.socket.fd < 0 { return sync_client::submit_event(c, kind, x, y, z, param); }
    let seq = if r.hosting { r.log.last_seq + 1 } else { r.requests.len + 1 };
    let ev = net_sync::Event {
        seq: seq, epoch: c.epoch, client: c.client_id, kind: kind,
        x_mm: x, y_mm: y, z_mm: z, param: param,
    };
    if !net_sync::valid_event(ev) || ev.kind == net_sync::EVT_RESET || seq > net_sync::MAX_EVENTS { return false; }
    if r.hosting {
        if !net_sync::commit(r.log, ev) { return false; }
        mirror(r, c);
    } else {
        if r.log.last_seq >= net_sync::MAX_EVENTS { return false; }
        r.requests.push(ev);
    }
    return true;
}

fn send(r: const Room&, packet: const u8[:]) -> bool {
    return r.peer_port > 0 && udp_transport::send(r.socket, packet, LOOPBACK, r.peer_port);
}

// Header ACK belongs to the opposite reliable stream. Heartbeats also advertise
// the role, scene and committed log digest so late joiners can catch up.
fn broadcast(r: Room&, c: const sync_client::Client&) {
    if r.peer_port == 0 { return; }
    var pkt: u8[>..] = [];
    r.heartbeat += 1;
    let ack = (if r.hosting { r.accepted } else { r.log.last_seq }) as u32;
    net_udp::encode_header(net_udp::Header {
        version: net_udp::PROTO_VER, kind: net_udp::PKT_ACK_ONLY, epoch: c.epoch as u32,
        seq: r.heartbeat, ack: ack, payload: 24, ..
    }, pkt);
    net_udp::push_u32_le(pkt, c.client_id as u32);
    net_udp::push_u32_le(pkt, c.seat as u32);
    net_udp::push_u32_le(pkt, r.log.scenario as u32);
    net_udp::push_u32_le(pkt, r.log.last_seq as u32);
    net_udp::push_u64_le(pkt, r.log.digest);
    if !send(r, pkt) || !r.ready { return; }
    let end = min(r.peer_ack + BATCH, if r.hosting { r.log.events.len } else { r.requests.len });
    for i in r.peer_ack..end {
        let ev = if r.hosting { r.log.events[i] } else { r.requests[i] };
        pkt.clear();
        net_udp::encode_header(net_udp::Header {
            version: net_udp::PROTO_VER, kind: net_udp::PKT_EVENT, epoch: c.epoch as u32,
            seq: ev.seq as u32, ack: ack, payload: 24, ..
        }, pkt);
        net_udp::push_u32_le(pkt, ev.client as u32);
        net_udp::push_u32_le(pkt, ev.kind as u32);
        net_udp::push_u32_le(pkt, ev.x_mm as! u32);
        net_udp::push_u32_le(pkt, ev.y_mm as! u32);
        net_udp::push_u32_le(pkt, ev.z_mm as! u32);
        net_udp::push_u32_le(pkt, ev.param as u32);
        if !send(r, pkt) { break; }
    }
}

fn movement(r: Room&, pos: float3, tick: i64) {
    if !r.ready || tick == r.last_tick { return; }
    if tick < r.last_tick { r.last_tick = -1; } // e.g. a local editor rebuild.
    let x = round(clamp(pos.x, -1000.0, 1000.0) * 1000.0) as i64;
    let z = round(clamp(pos.z, -1000.0, 1000.0) * 1000.0) as i64;
    let ticks = tick - r.last_tick;
    let vx = if r.last_tick < 0 { 0 } else { clamp((x - r.local_x) * 60 / ticks, -20000, 20000) };
    let vz = if r.last_tick < 0 { 0 } else { clamp((z - r.local_z) * 60 / ticks, -20000, 20000) };
    r.local_x = x;
    r.local_z = z;
    r.last_tick = tick;
    var pkt: u8[>..] = [];
    r.sent_move += 1;
    let epoch = r.log.epoch as u32;
    let cmd = net_udp::InputCmd { seq: r.sent_move, tick: tick as u32, move_x: vx as i32, move_z: vz as i32, .. };
    net_udp::encode_input(epoch, 0, 0, cmd, pkt);
    let _ = send(r, pkt);
    // The owner periodically anchors the marker to its actual observer
    // position. Prediction never writes into the local vehicle or camera.
    if r.sent_move == 1 || r.sent_move % 4 == 0 || ticks != 1 || tick == 0 {
        let state = net_udp::EntityState {
            epoch: epoch, tick: cmd.tick, ack_seq: cmd.seq, pos_x_mm: x, pos_z_mm: z,
            vel_x_mm: vx, vel_z_mm: vz, ..
        };
        net_udp::encode_snapshot(cmd.seq, cmd.seq, 0, state, pkt);
        let _ = send(r, pkt);
    }
}

fn accept_hello(r: Room&, c: sync_client::Client&, h: net_udp::Header, packet: const u8[:],
                port: i32, events: net_sync::Event[>..]&, changed: bool&) {
    if h.payload != 24 || h.seq <= r.received { return; }
    let client = net_udp::read_u32_le(packet, 24);
    let seat = net_udp::read_u32_le(packet, 28);
    let scenario = net_udp::read_u32_le(packet, 32);
    let committed = net_udp::read_u32_le(packet, 36);
    if client == 0 || client > 999999999 || client == c.client_id || seat != 3 - c.seat { return; }
    if r.peer_id != 0 && r.peer_id != client { return; }
    if scenario >= scenarios::COUNT || committed > net_sync::MAX_EVENTS || h.ack > net_sync::MAX_EVENTS { return; }
    if h.epoch != c.epoch {
        if r.hosting {
            // A late guest has no knowledge of the current epoch yet.
            if h.epoch > c.epoch || r.ready { return; }
        } else {
            if h.epoch < c.epoch || h.ack != 0 { return; }
            begin_epoch(r, c, h.epoch, scenario);
            changed = true;
            events.clear();
        }
    }
    if h.epoch == c.epoch {
        if scenario != r.log.scenario { return; }
        let limit = if r.hosting { r.log.last_seq } else { r.requests.len };
        if h.ack > limit || h.ack < r.peer_ack { return; }
        r.peer_ack = h.ack;
        r.peer_seq = committed;
        r.peer_digest = net_udp::read_u64_le(packet, 40);
    }
    r.peer_port = port;
    r.peer_id = client;
    r.received = h.seq;
    r.last_seen_ns = clock_ns();
    r.ready = true;
}

fn expire(r: Room&, now_ns: i64) {
    // Retain the pinned port and event cursors while waiting for the same peer.
    if r.ready && now_ns - r.last_seen_ns >= SILENCE_NS {
        r.ready = false;
        r.last_tick = -1;
    }
}

fn ingest(r: Room&, c: sync_client::Client&, packet: const u8[:], host: const u8[:], port: i32,
          events: net_sync::Event[>..]&, changed: bool&) {
    if host != LOOPBACK || port <= 0 || (r.peer_port != 0 && port != r.peer_port) { return; }
    let h, valid = net_udp::decode_header(packet);
    if !valid { return; }
    if h.kind == net_udp::PKT_ACK_ONLY {
        accept_hello(r, c, h, packet, port, events, changed);
        return;
    }
    if !r.ready || h.epoch != c.epoch { return; }
    if h.kind == net_udp::PKT_EVENT {
        if h.payload != 24 { return; }
        var ev = net_sync::Event {
            seq: h.seq, epoch: h.epoch,
            client: net_udp::read_u32_le(packet, 24),
            kind: net_udp::read_u32_le(packet, 28),
            x_mm: net_udp::read_u32_le(packet, 32) as! i32,
            y_mm: net_udp::read_u32_le(packet, 36) as! i32,
            z_mm: net_udp::read_u32_le(packet, 40) as! i32,
            param: net_udp::read_u32_le(packet, 44),
        };
        if ev.kind == net_sync::EVT_RESET { return; }
        if r.hosting {
            if ev.client != r.peer_id || ev.seq != r.accepted + 1 { return; }
            ev.seq = r.log.last_seq + 1;
        } else if ev.client != c.client_id && ev.client != r.peer_id { return; }
        // Gaps and duplicates leave the ACK unchanged. The sender retains
        // records until a later heartbeat acknowledges a contiguous prefix.
        if !net_sync::commit(r.log, ev) { return; }
        if r.hosting { r.accepted += 1; }
        if ev.client != c.client_id {
            events.push(ev);
            r.remote_events += 1;
        }
        mirror(r, c);
    } else if h.kind == net_udp::PKT_INPUT {
        if h.seq <= r.last_move { return; }
        var hdr = net_udp::Header { .. };
        var cmd = net_udp::InputCmd { .. };
        if !net_udp::decode_input(packet, hdr, cmd) { return; }
        r.remote.next_seq = cmd.seq;
        let _ = net_udp::predict_input(r.remote, cmd.move_x, cmd.move_z, cmd.buttons);
        r.last_move = cmd.seq;
    } else if h.kind == net_udp::PKT_SNAPSHOT {
        var hdr = net_udp::Header { .. };
        var auth = net_udp::EntityState { .. };
        if !net_udp::decode_snapshot(packet, hdr, auth) || auth.ack_seq != h.seq || h.ack != h.seq { return; }
        if auth.ack_seq <= r.remote.last_ack || abs(auth.pos_x_mm) > 1000000 || abs(auth.pos_z_mm) > 1000000 { return; }
        if abs(auth.vel_x_mm) > 20000 || abs(auth.vel_z_mm) > 20000 { return; }
        if net_udp::reconcile(r.remote, auth) && h.seq > r.last_move { r.last_move = h.seq; }
    }
}

fn poll(r: Room&, c: sync_client::Client&, events: net_sync::Event[>..]&, changed: bool&) -> bool {
    if r.socket.fd < 0 { return sync_client::poll(c, events, changed); }
    changed = false;
    events.clear();
    var packet: u8[>..] = [];
    var host: u8[>..] = [];
    var port: i32 = 0;
    for i in 64 {
        if !udp_transport::recv(r.socket, packet, host, port) { break; }
        ingest(r, c, packet, host, port, events, changed);
    }
    expire(r, clock_ns());
    broadcast(r, c);
    return true;
}

fn converged(r: const Room&) -> bool {
    return r.ready && r.peer_seq == r.log.last_seq && r.peer_digest == r.log.digest &&
           r.peer_ack == (if r.hosting { r.log.last_seq } else { r.requests.len });
}

// --- Production UE5 Iris Delta Replication + 64-Tick Server Lag-Comp Rewind on Live UDP Room ---

// Control packets never overlap the legacy delta magic. Sequence zero is
// an offer, positive sequences acknowledge a successfully applied delta.
fn send_iris_control(r: Room&, conn: i64, sequence: u32) -> bool {
    if !r.ready || !net_iris::valid_conn_id(conn) { return false; }
    if sequence == 0 && (r.iris_pending.len > 0 || (r.iris_conn >= 0 && r.iris_conn != conn)) { return false; }
    var offer = net_bitstream::BitWriter { .. };
    if !net_iris::pack_compact_hello(offer) { return false; }
    var pkt: u8[>..] = [];
    net_udp::push_u32_le(pkt, IRIS_CONTROL);
    net_udp::push_u32_le(pkt, r.log.epoch as u32);
    net_udp::push_u32_le(pkt, conn as u32);
    net_udp::push_u32_le(pkt, sequence);
    for i in 7 { pkt.push(offer.bytes[i]); }
    pkt.push(0);
    if !send(r, pkt[..]) { return false; }
    if sequence == 0 { r.iris_offered = conn; }
    return true;
}

fn accept_iris_control(r: Room&, iris: net_iris::ReplicationState&, pkt: const u8[:]) {
    if pkt.len != 24 || pkt[23] != 0 || net_udp::read_u32_le(pkt, 4) != r.log.epoch { return; }
    let conn = net_udp::read_u32_le(pkt, 8) as i64;
    let seq = net_udp::read_u32_le(pkt, 12);
    if !net_iris::valid_conn_id(conn) || (r.iris_conn >= 0 && conn != r.iris_conn) { return; }
    var offer = net_bitstream::BitWriter { .. };
    if !net_iris::pack_compact_hello(offer) { return; }
    for i in 7 { if offer.bytes[i] != pkt[16 + i] { return; } }
    if seq == 0 {
        if r.iris_offered == conn && net_iris::accept_compact_hello(iris, conn, offer) {
            r.iris_conn = conn;
        }
    } else if r.iris_sent_conn == conn &&
              net_iris::ack_conn_sequence(iris, conn, seq) {
        r.iris_sent_conn = -1;
        r.iris_pending.clear();
        r.iris_pending_count = 0;
    }
}

fn send_iris_delta(r: Room&, iris: net_iris::ReplicationState&, conn_id: i64) -> i64 {
    if !r.ready || r.peer_port <= 0 || !net_iris::valid_conn_id(conn_id) ||
       (r.iris_conn >= 0 && conn_id != r.iris_conn) { return 0; }
    if r.iris_pending.len > 0 {
        return if send(r, r.iris_pending[..]) { r.iris_pending_count } else { 0 };
    }
    if r.iris_conn < 0 { iris.compact_v1[conn_id] = false; }
    var bw = net_bitstream::BitWriter { .. };
    let n_obj = net_iris::pack_delta(iris, conn_id, bw, 1100);
    if n_obj <= 0 { return 0; }
    let dbytes = net_bitstream::writer_bytes_used(bw);
    if dbytes <= 0 || dbytes > 1100 { return 0; }
    var pkt: u8[>..] = [];
    net_udp::push_u32_le(pkt, IRIS_MAGIC);
    net_udp::push_u32_le(pkt, dbytes as u32);
    if r.iris_conn >= 0 {
        net_udp::push_u32_le(pkt, r.log.epoch as u32);
        net_udp::push_u32_le(pkt, conn_id as u32);
    }
    while pkt.len < net_udp::HEADER_BYTES { pkt.push(0); }
    for bi in dbytes { pkt.push(bw.bytes[bi]); }
    r.iris_sent_conn = conn_id;
    if r.iris_conn >= 0 {
        r.iris_pending.append(pkt[..]);
        r.iris_pending_count = n_obj;
    }
    return if send(r, pkt[..]) { n_obj } else { 0 };
}

fn valid_iris_frame(size: i64, payload: i64) -> bool
    ensures result == (payload > 0 && payload <= 1100 && size == payload + 24)
{
    return payload > 0 && payload <= 1100 && size == net_udp::HEADER_BYTES + payload;
}

fn receive_iris_delta(r: Room&, iris: net_iris::ReplicationState&, pkt: const u8[:]) -> i64 {
    if pkt.len < net_udp::HEADER_BYTES { return 0; }
    let n = net_udp::read_u32_le(pkt, 4) as i64;
    if !valid_iris_frame(pkt.len, n) { return 0; }
    let conn = if r.iris_conn >= 0 { r.iris_conn } else { 0 };
    if r.iris_conn >= 0 {
        if net_udp::read_u32_le(pkt, 8) != r.log.epoch || net_udp::read_u32_le(pkt, 12) != conn { return 0; }
        if r.iris_received[..] == pkt {
            // A lost ACK may trigger an exact retry. Never apply it twice.
            let _ = send_iris_control(r, conn, iris.last_applied_sequence);
            return 0;
        }
    } else if net_udp::read_u64_le(pkt, 8) != 0 || pkt[24] != net_iris::REPLICATION_SCHEMA_VERSION {
        return 0;
    }
    if net_udp::read_u64_le(pkt, 16) != 0 { return 0; }
    var bw = net_bitstream::BitWriter { .. };
    for i in n { bw.bytes[i] = pkt[net_udp::HEADER_BYTES + i]; }
    bw.bit_pos = n * 8;
    let count = net_iris::apply_delta_for(iris, conn, bw);
    if count > 0 {
        if r.iris_conn >= 0 {
            r.iris_received.clear();
            r.iris_received.append(pkt);
        }
        let _ = send_iris_control(r, conn, iris.last_applied_sequence);
    }
    return count;
}

// Poll UDP socket demuxing BOTH standard KXU1 lockstep/epoch packets AND `IRIS_MAGIC` bit-packed deltas!
fn poll_with_iris(r: Room&, c: sync_client::Client&, iris: net_iris::ReplicationState&,
                  events: net_sync::Event[>..]&, changed: bool&) -> i64 {
    if r.socket.fd < 0 { return 0; }
    changed = false;
    events.clear();
    var iris_applied: i64 = 0;
    var packet: u8[>..] = [];
    var host: u8[>..] = [];
    var port: i32 = 0;
    for _i in 64 {
        if !udp_transport::recv(r.socket, packet, host, port) { break; }
        let magic = net_udp::read_u32_le(packet[..], 0);
        if magic == IRIS_MAGIC || magic == IRIS_CONTROL {
            if !r.ready || host[..] != LOOPBACK || port != r.peer_port { continue; }
            if magic == IRIS_CONTROL { accept_iris_control(r, iris, packet[..]); }
            else { iris_applied += receive_iris_delta(r, iris, packet[..]); }
        } else {
            ingest(r, c, packet, host, port, events, changed);
        }
    }
    expire(r, clock_ns());
    broadcast(r, c);
    return iris_applied;
}

// Authoritative server 64-tick lag-compensated hitscan validation!
fn validate_rewound_hit(lag: net_prediction::LagCompServer&, fire_tick: i64,
                        origin: float3, dir: float3, max_dist: f32) -> i64, f32 {
    return net_prediction::raycast_rewound(lag, fire_tick, origin, dir, max_dist);
}
