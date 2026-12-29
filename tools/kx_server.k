// Standalone Game-Agnostic 64-Player Authoritative Encrypted UDP Dedicated Server (`kx_server`).
// Supports `--self-test` live OS loopback soak verifying 64 sessions, encrypted send/recv, replay & tamper
// rejection, spatial-relevancy bandwidth budgeting, seamless travel epoch rotation, and 0 socket leaks!
import std;
import vec;
import os;
import net;
import engine.domain.net_secure_session;
import engine.domain.dedicated_server;
import engine.domain.net_udp;
import engine.domain.net_bitstream;
import engine.domain.net_iris;
import engine.infrastructure.udp_transport;
import engine.infrastructure.net_secure_transport;
import engine.infrastructure.iris_transport;
import tools.kx_reconnect;
import engine.infrastructure.asset_io;

// Send two authenticated packets in reverse sequence order. The receiver must
// accept the newer packet first and then accept the older packet through its
// replay window, which exercises real wire reordering instead of a logical
// queue-only test.
fn send_reordered_pair(sock: const udp_transport::Socket&,
                       sess:  net_secure_session::ClientSession&,
                       first: const u8[:], second: const u8[:],
                       dst_port: i32, drop_first: bool, drop_second: bool) -> i64 {
    var pkt_first:  u8[>..] = [];
    var pkt_second: u8[>..] = [];
    assert(net_secure_session::seal_packet(sess, first, pkt_first));
    assert(net_secure_session::seal_packet(sess, second, pkt_second));
    var sent: i64 = 0;
    // Deliberately send seq(second) before seq(first).
    if !drop_second {
        if udp_transport::send(sock, pkt_second[..], "127.0.0.1", dst_port) { sent += 1; }
    }
    if !drop_first {
        if udp_transport::send(sock, pkt_first[..], "127.0.0.1", dst_port) { sent += 1; }
    }
    return sent;
}

fn send_duplicate(sock: const udp_transport::Socket&,
                  sess: net_secure_session::ClientSession&,
                  payload: const u8[:], dst_port: i32) -> i64 {
    var pkt: u8[>..] = [];
    assert(net_secure_session::seal_packet(sess, payload, pkt));
    var sent: i64 = 0;
    if udp_transport::send(sock, pkt[..], "127.0.0.1", dst_port) { sent += 1; }
    if udp_transport::send(sock, pkt[..], "127.0.0.1", dst_port) { sent += 1; }
    return sent;
}


// The two directions have separate transport state. No ACK or schema
// negotiation is inferred from the sender's in-memory copy.
let SOAK_TICKS: i64 = 600;
let DELTA_BUDGET: i64 = net_udp::MAX_PACKET - net_secure_session::HEADER_BYTES - 4;
let LOOPBACK = "127.0.0.1";

struct Measurements {
    packets: i64 = 0,
    acks: i64 = 0,
    fields: i64 = 0,
    bytes: i64 = 0,
    retries: i64 = 0,
    reacks: i64 = 0,
    dropped_data: i64 = 0,
    dropped_ack: i64 = 0,
    duplicates: i64 = 0,
    late: i64 = 0,
    compact: i64 = 0,
    negotiated: i64 = 0,
    soak_epoch: i64 = 0,
    soak_ticks: i64 = 0,
    schema_rejects: i64 = 0,
    snapshot_bytes: i64 = 0,
    rtt_max_ns: i64 = 0,
    rtt_sum_ns: i64 = 0,
    jitter_ns: i64 = 0,
    tick_lag: i64 = 0,
    elapsed_ns: i64 = 0,
}

fn send_bits(sock: const udp_transport::Socket&, session: net_secure_session::ClientSession&,
             port: i32, bw: const net_bitstream::BitWriter&) {
    assert(iris_transport::send_frame(sock,session,LOOPBACK,port,bw));
}

fn receive_bits(sock: const udp_transport::Socket&, session: net_secure_session::ClientSession&,
                port: i32) -> net_bitstream::BitWriter {
    var bw = net_bitstream::BitWriter { .. };
    assert(iris_transport::receive_frame(sock,session,port,bw,100));
    return bw;
}

fn negotiate_link(authority: net_iris::ReplicationState&, shadow: net_iris::ClientShadow&,
                  server: const udp_transport::Socket&, client: const udp_transport::Socket&,
                  down: net_secure_session::ClientSession&, up: net_secure_session::ClientSession&,
                  cid: i64, m: Measurements&) {
    var hello = net_bitstream::BitWriter { .. };
    assert(net_iris::pack_schema_hello(hello));
    hello.bytes[2] ^= 1;
    send_bits(client, up, server.port, hello);
    let incompatible = receive_bits(server, down, client.port);
    assert(!net_iris::apply_schema_hello_for(authority, cid, incompatible));
    assert(!net_iris::delivery_ready(authority, cid));
    if cid > 0 { assert(net_iris::delivery_ready(authority, 0) && authority.compact_v1[0]); }
    m.schema_rejects += 1;
    assert(net_iris::pack_schema_hello(hello));
    send_bits(client, up, server.port, hello);
    let request = receive_bits(server, down, client.port);
    assert(net_iris::apply_schema_hello_for(authority, cid, request));
    send_bits(server, down, client.port, hello);
    let response = receive_bits(client, up, server.port);
    assert(net_iris::apply_schema_hello_for(shadow, cid, response));
    if cid % 2 == 0 {
        assert(net_iris::pack_compact_hello(hello));
        send_bits(client, up, server.port, hello);
        let offer = receive_bits(server, down, client.port);
        assert(net_iris::accept_compact_hello(authority, cid, offer));
        send_bits(server, down, client.port, hello);
        let answer = receive_bits(client, up, server.port);
        assert(net_iris::accept_compact_hello(shadow, cid, answer));
    }
    assert(authority.compact_v1[cid] == (cid % 2 == 0));
    assert(shadow.compact_v1[cid] == authority.compact_v1[cid]);
    assert(net_iris::delivery_ready(authority, cid) && net_iris::delivery_ready(shadow, cid));
    m.negotiated += 1;
}

// Rotate impairment lanes independently of connection parity. Leave a
// drain interval before travel and before shutdown, without skipping ticks.
fn impairment(tick: i64, cid: i64) -> i64 {
    if tick < 4 || tick > SOAK_TICKS-2 || (tick >= 299 && tick <= 302) { return -1; }
    return (tick + cid) % 32;
}

fn run_replication(sw: dedicated_server::ServerWorld&, sessions: net_secure_session::ServerSessions&,
                   peers: net_secure_session::ServerSessions&, server: const udp_transport::Socket&,
                   sockets: udp_transport::Socket[64]&, trace: u8[>..]&, fragments: u8[>..]&,
                   reconnect: u8[>..]&) -> Measurements {
    var m = Measurements { .. };
    var authority = net_iris::ReplicationState { .. };
    var shadows: net_iris::ClientShadow[>..] = [];
    var pending: net_iris::Delivery[>..] = [];
    var last: net_bitstream::BitWriter[64] = [net_bitstream::BitWriter { .. }; 64];
    var started: i64[64] = [0; 64];
    var rtt: i64[64] = [0; 64];
    var bad = net_iris::ReplicationState { .. };
    assert(!net_iris::negotiate_schema(bad, 2, 2) && !bad.schema_compatible && bad.negotiated_schema_version == 0);
    for cid in 64 {
        shadows.push(net_iris::ClientShadow { .. });
        pending.push(net_iris::Delivery { .. });
        negotiate_link(authority, shadows[cid], server, sockets[cid], sessions.clients[cid], peers.clients[cid], cid, m);
    }
    for i in 2 {
        assert(net_iris::spawn_obj(authority, i, sw.actors[i].net_id as u32, sw.actors[i].pos,
                                   float4 { 0,0,0,1 }, 1, (i+1) as u32));
    }
    assert(sw.tick == 1 && sw.tick_hz == 60);
    let start = clock_ns();
    for tick in 1..SOAK_TICKS+1 {
        // Fixed-rate loop, one authoritative update per tick even on overrun.
        let remain = start + ((tick-1)*1000000000)/sw.tick_hz - clock_ns();
        if remain > 0 { sleep_ms(((remain + 999999)/1000000) as i32); }
        if tick > 1 { dedicated_server::step_tick(sw, 1.0/60.0); }
        assert(sw.tick == tick);
        if tick == 301 {
            assert(net_iris::travel_ready(authority));
            assert(net_secure_session::begin_seamless_travel(sessions) == 2);
            assert(net_secure_session::begin_seamless_travel(peers) == 2);
            for cid in 64 {
                assert(pending[cid].sequence == 0 && shadows[cid].objs[0].health == 300);
                assert(net_secure_session::complete_seamless_travel(sessions, cid));
                assert(net_secure_session::complete_seamless_travel(peers, cid));
                assert(authority.last_ack_sequence[cid] == shadows[cid].last_applied_sequence);
            }
        }
        let tick_time = clock_ns()-start;
        if tick != 1 { trace.push(','); }
        format(trace, "[", tick_time, ",", sessions.world_epoch);
        if tick == 2 { net_iris::set_pos(authority, 0, sw.actors[0].pos + float3 { 1,0,0 }); }
        // Health carries the source tick. A mutation during loss must
        // survive acknowledgement of the preceding, immutable packet.
        net_iris::set_health(authority, 0, tick as i32);
        for cid in 64 {
            let retry = pending[cid].sequence != 0;
            assert(net_iris::prepare_delivery(authority, cid, pending[cid], DELTA_BUDGET));
            assert(pending[cid].retries == (if retry { 1 } else { 0 }));
            if retry { m.retries += 1; } else { m.packets += 1; }
            started[cid] = clock_ns();
            if impairment(tick, cid) == 0 { m.dropped_data += 1; continue; }
            send_bits(server, sessions.clients[cid], sockets[cid].port, pending[cid].packet);
        }
        // All downlink sends precede the first read. Each independent
        // receiving shadow can advance only on its own socket.
        for cid in 64 {
            let lane = impairment(tick, cid);
            let seq = pending[cid].sequence;
            let base = authority.last_ack_sequence[cid];
            var applied: i64 = 0;
            var ns: i64 = 0;
            var octets: i64 = 0;
            if lane != 0 {
                let packet = receive_bits(sockets[cid], peers.clients[cid], server.port);
                octets = net_bitstream::writer_bytes_used(packet);
                m.snapshot_bytes += octets;
                var ack = net_bitstream::BitWriter { .. };
                applied = net_iris::receive_delivery(shadows[cid], cid, packet, ack);
                assert(ack.bit_pos == 72 && shadows[cid].last_applied_sequence == seq &&
                       shadows[cid].last_applied_baseline == base);
                if applied == 0 {
                    assert(pending[cid].retries == 1 && impairment(tick-1, cid) == 16);
                    m.reacks += 1;
                } else {
                    assert(applied == (if tick == 1 { 2 } else { 1 }));
                    if packet.bytes[0] >= 128 { m.compact += 1; }
                }
                if lane == 16 {
                    m.dropped_ack += 1;
                } else {
                    send_bits(sockets[cid], peers.clients[cid], server.port, ack);
                    let received = receive_bits(server, sessions.clients[cid], sockets[cid].port);
                    ns = clock_ns()-started[cid];
                    assert(ns > 0);
                    if rtt[cid] != 0 { m.jitter_ns = max(m.jitter_ns, abs(ns-rtt[cid])); }
                    rtt[cid] = ns;
                    m.rtt_sum_ns += ns;
                    m.rtt_max_ns = max(m.rtt_max_ns, ns);
                    if tick == 1 && cid < 63 {
                        // Same sequence is outstanding on another connection.
                        assert(!net_iris::accept_delivery_ack(authority, cid+1, pending[cid+1], received));
                        assert(authority.last_ack_sequence[cid+1] == 0);
                    }
                    assert(net_iris::accept_delivery_ack(authority, cid, pending[cid], received));
                    assert(!net_iris::accept_delivery_ack(authority, cid, pending[cid], received));
                    assert(net_iris::dirty_object_count(authority,cid) == (if shadows[cid].objs[0].health < tick { 1 } else { 0 }));
                    m.acks += 1;
                }
                if lane == 8 || lane == 24 {
                    // Send a duplicate or a late Iris payload with a new
                    // transport envelope so it reaches the delta decoder.
                    let extra = if lane == 8 { packet } else { last[cid] };
                    send_bits(server, sessions.clients[cid], sockets[cid].port, extra);
                    let old = receive_bits(sockets[cid], peers.clients[cid], server.port);
                    m.snapshot_bytes += net_bitstream::writer_bytes_used(old);
                    assert(net_iris::receive_delivery(shadows[cid], cid, old, ack) == 0);
                    assert(shadows[cid].last_applied_sequence == seq);
                    if lane == 8 {
                        assert(ack.bit_pos == 72);
                        send_bits(sockets[cid], peers.clients[cid], server.port, ack);
                        let duplicate = receive_bits(server, sessions.clients[cid], sockets[cid].port);
                        assert(!net_iris::accept_delivery_ack(authority,cid,pending[cid],duplicate));
                        m.duplicates += 1;
                    } else {
                        assert(ack.bit_pos == 0);
                        m.late += 1;
                    }
                }
                last[cid] = packet;
            }
            let hp = shadows[cid].objs[0].health;
            let lag = tick - hp;
            let expected_lag = lane == 0 || impairment(tick-1,cid) == 0 || impairment(tick-1,cid) == 16;
            assert(lag == (if expected_lag { 1 } else { 0 }));
            assert(shadows[cid].objs[0].tags == 1 && shadows[cid].objs[1].tags == 2 &&
                   length(shadows[cid].objs[0].pos - authority.objs[0].pos) < 0.02);
            assert(lag == 0 || lag == 1);
            m.tick_lag = max(m.tick_lag, lag);
            format(trace, ",[", seq, ",", base, ",", octets, ",", applied, ",", hp, ",",
                   authority.last_ack_sequence[cid], ",", ns, "]");
        }
        trace.push(']');
    }
    m.elapsed_ns = clock_ns()-start;
    for cid in 64 {
        assert(shadows[cid].objs[0].health == SOAK_TICKS && shadows[cid].objs[1].tags == 2);
        assert(shadows[cid].receive_conn == cid && shadows[cid].last_applied_sequence == authority.last_ack_sequence[cid]);
        assert(authority.last_sent_sequence[cid] > 127 && pending[cid].sequence == 0);
        assert(net_iris::dirty_object_count(authority,cid) == 0);
    }
    assert(m.packets == m.acks && m.packets + m.retries == SOAK_TICKS * 64);
    assert(m.retries == m.dropped_data + m.dropped_ack && m.reacks == m.dropped_ack);
    assert(m.negotiated == 64 && m.schema_rejects == 64 && m.compact == 4032);
    assert(m.dropped_ack == 1182 && m.dropped_data == 1182 && m.late == 1182 && m.duplicates == 1182);
    m.soak_epoch = sessions.world_epoch;
    m.soak_ticks = sw.tick;
    m.fields = authority.fields_sent;
    m.bytes = authority.bytes_sent;
    large_update(authority, shadows, pending, sessions, peers, server, sockets, fragments);
    kx_reconnect::run(sw,authority,shadows,pending,sessions,peers,server,sockets,reconnect);
    return m;
}

fn negotiate_fragments(tx: net_iris::ReplicationState&, rx: net_iris::ClientShadow&, cid: i64, epoch: i64,
                       server: const udp_transport::Socket&, client: const udp_transport::Socket&,
                       down: net_secure_session::ClientSession&, up: net_secure_session::ClientSession&) {
    var offer = net_bitstream::BitWriter { .. };
    assert(net_iris::pack_fragment_hello(cid,epoch,offer));
    send_bits(client,up,server.port,offer);
    let request = receive_bits(server,down,client.port);
    assert(net_iris::accept_fragment_hello(tx,cid,epoch,request));
    send_bits(server,down,client.port,offer);
    let answer = receive_bits(client,up,server.port);
    assert(net_iris::accept_fragment_hello(rx,cid,epoch,answer));
}

// Exercise two further world changes on the original sockets. A session
// datagram remains queued across each transition. Also pass an old Iris
// epoch in a new session datagram to test the inner check independently.
fn travel_updates(tx: net_iris::ReplicationState&, rx: net_iris::ClientShadow[>..]&,
                  pending: net_iris::Delivery[>..]&, sessions: net_secure_session::ServerSessions&,
                  peers: net_secure_session::ServerSessions&, server: const udp_transport::Socket&,
                  sockets: const udp_transport::Socket[64]&, report: u8[>..]&) {
    var rejected: i64 = 0;
    var commits: i64 = 0;
    for epoch in 3..5 {
        assert(net_iris::travel_ready(tx) && sessions.world_epoch == epoch-1);
        for cid in 64 {
            var old = net_bitstream::BitWriter { .. };
            assert(net_iris::pack_fragment_hello(cid,epoch-1,old));
            send_bits(server,sessions.clients[cid],sockets[cid].port,old);
        }
        assert(net_secure_session::begin_seamless_travel(sessions) == epoch);
        assert(net_secure_session::begin_seamless_travel(peers) == epoch);
        for slot in 256 {
            net_iris::set_health(tx,slot,(epoch*100+slot) as i32);
            net_iris::set_tags(tx,slot,(epoch*1000+slot) as u32);
        }
        if epoch > 3 { report.push(','); }
        format(report,"[",sessions.world_epoch);
        for cid in 64 {
            assert(net_secure_session::complete_seamless_travel(sessions,cid));
            assert(net_secure_session::complete_seamless_travel(peers,cid));
            var bytes: u8[>..] = [];
            var port: i32 = 0;
            assert(!net_secure_transport::recv_secure_udp(sockets[cid],peers.clients[cid],bytes,port,100));
            assert(port == server.port && bytes.len == 0);
            rejected += 1;
            let base = tx.last_ack_sequence[cid];
            assert(rx[cid].last_applied_sequence == base && net_iris::dirty_object_count(tx,cid) == 256);
            assert(!net_iris::prepare_delivery(tx,cid,pending[cid],DELTA_BUDGET,epoch));
            assert(tx.last_sent_sequence[cid] == base && pending[cid].sequence == 0);
            negotiate_fragments(tx,rx[cid],cid,epoch,server,sockets[cid],sessions.clients[cid],peers.clients[cid]);
            assert(net_iris::prepare_delivery(tx,cid,pending[cid],DELTA_BUDGET,epoch));
            assert(pending[cid].page_mask == 15 && !net_iris::travel_ready(tx));
            var ack = net_bitstream::BitWriter { .. };
            var data = net_bitstream::BitWriter { .. };
            assert(net_iris::delivery_piece(pending[cid],0,data));
            data.bytes[3] = (epoch-1) as u8;
            send_bits(server,sessions.clients[cid],sockets[cid].port,data);
            let stale = receive_bits(sockets[cid],peers.clients[cid],server.port);
            let tick = 620 + epoch*10;
            assert(net_iris::receive_delivery(rx[cid],cid,stale,ack,epoch,tick) == 0);
            assert(rx[cid].incoming.seen == 0 && ack.bit_pos == 0 && rx[cid].last_applied_sequence == base);
            rejected += 1;
            var records: i64 = 0;
            var octets: i64 = 0;
            for j in 4 {
                assert(net_iris::delivery_piece(pending[cid],3-j,data));
                send_bits(server,sessions.clients[cid],sockets[cid].port,data);
                let pkt = receive_bits(sockets[cid],peers.clients[cid],server.port);
                octets += net_bitstream::writer_bytes_used(pkt);
                records += net_iris::receive_delivery(rx[cid],cid,pkt,ack,epoch,tick+j);
                if j < 3 { assert(records == 0 && ack.bit_pos == 0 && rx[cid].last_applied_sequence == base); }
            }
            assert(records == 256 && ack.bit_pos == 128 && octets == 4*331);
            send_bits(sockets[cid],peers.clients[cid],server.port,ack);
            let received = receive_bits(server,sessions.clients[cid],sockets[cid].port);
            assert(net_iris::accept_delivery_ack(tx,cid,pending[cid],received,epoch));
            assert(tx.last_ack_sequence[cid] == base+1 && rx[cid].last_applied_sequence == base+1);
            assert(net_iris::dirty_object_count(tx,cid) == 0);
            for slot in 256 {
                assert(rx[cid].objs[slot].health == epoch*100+slot && rx[cid].objs[slot].tags == epoch*1000+slot);
            }
            commits += 1;
            format(report,",[",base,",",octets,",",records,",",tx.last_ack_sequence[cid],",",
                   rx[cid].objs[255].health,",",rx[cid].objs[255].tags,",",rejected,"]");
        }
        assert(net_iris::travel_ready(tx));
        report.push(']');
    }
    assert(rejected == 256 && commits == 128);
    print("ok Iris travel epoch=",sessions.world_epoch," stale_rejected=",rejected," commits=",commits);
}

// Continue the same 64 receiver histories after the 600-tick soak. Retire a
// single logical update only after all 256 records have been received.
fn large_update(tx: net_iris::ReplicationState&, rx: net_iris::ClientShadow[>..]&,
                pending: net_iris::Delivery[>..]&, sessions: net_secure_session::ServerSessions&,
                peers: net_secure_session::ServerSessions&, server: const udp_transport::Socket&,
                sockets: const udp_transport::Socket[64]&, report: u8[>..]&) {
    let epoch = sessions.world_epoch as i64;
    let prior_bytes = tx.bytes_sent;
    let prior_fields = tx.fields_sent;
    for slot in 256 {
        assert(net_iris::spawn_obj(tx, slot, (slot+1) as u32, float3 { slot, 2, -3 },
                                   float4 { 0,0,0,1 }, (slot+10) as i32, (slot+42) as u32));
    }
    var negotiated: i64 = 0;
    for cid in 64 {
        let seq = tx.next_sequence[cid];
        assert(!net_iris::prepare_delivery(tx, cid, pending[cid], DELTA_BUDGET, epoch));
        assert(tx.next_sequence[cid] == seq && pending[cid].sequence == 0);
        negotiate_fragments(tx,rx[cid],cid,epoch,server,sockets[cid],sessions.clients[cid],peers.clients[cid]);
        negotiated += 1;
        // One byte short for a full range. No partial reservation.
        assert(!net_iris::prepare_delivery(tx,cid,pending[cid],1090,epoch));
        assert(tx.next_sequence[cid] == seq && net_iris::dirty_object_count(tx,cid) == 256);
        assert(net_iris::prepare_delivery(tx,cid,pending[cid],DELTA_BUDGET,epoch));
        assert(pending[cid].page_mask == 15 && pending[cid].sequence == seq);
        assert(!net_iris::ack_conn_sequence(tx,cid,seq));
        if cid < 63 { assert(tx.fragment_epoch[cid+1] == 0); }
    }
    let packed = tx.bytes_sent-prior_bytes;
    let fields = tx.fields_sent-prior_fields;
    assert(packed == 64*4*1091 && fields == 64*256*4);
    net_iris::set_health(tx,255,900);
    var pages: i64 = 0;
    var wire: i64 = 0;
    var expired: i64 = 0;
    var acks: i64 = 0;
    var commits: i64 = 0;
    var reacks: i64 = 0;
    var wait_ns: i64 = 0;
    var trace: u8[>..] = [];
    // Suppress page 2 until expiry, duplicate page 1. Then lose the ACK
    // of attempt 1 and recover using the same records in a different order.
    let order: i64[13] = [3,1,1,0,2, 2,3,0,1, 1,0,3,2];
    for round in 13 {
        let page = order[round];
        let attempt = if round < 5 { 0 } else { if round < 9 { 1 } else { 2 } };
        let tick: i64 = if round < 4 { 600 } else { 608+attempt };
        if round == 4 {
            let since = clock_ns();
            let interval = 8*1000000000/60;
            while clock_ns()-since < interval { sleep_ms(1); }
            wait_ns = clock_ns() - since;
            assert(wait_ns >= 8*1000000000/60);
            for cid in 64 {
                assert(!net_iris::expire_fragments(rx[cid],cid,epoch,607));
                assert(net_iris::expire_fragments(rx[cid],cid,epoch,608));
                assert(!net_iris::expire_fragments(rx[cid],cid,epoch,608));
                expired += 1;
            }
        }
        if round != 0 { trace.push(','); }
        format(trace,"[",attempt,",",page,",",tick);
        for cid in 64 {
            if round == 5 || round == 9 {
                assert(net_iris::prepare_delivery(tx,cid,pending[cid],DELTA_BUDGET,epoch));
            }
            assert(pending[cid].retries == attempt);
            var outgoing = net_bitstream::BitWriter { .. };
            assert(net_iris::delivery_piece(pending[cid],page,outgoing));
            send_bits(server,sessions.clients[cid],sockets[cid].port,outgoing);
        }
        for cid in 64 {
            let packet = receive_bits(sockets[cid],peers.clients[cid],server.port);
            let octets = net_bitstream::writer_bytes_used(packet);
            assert(octets == 1091 && packet.bytes[13] == page && packet.bytes[17] == attempt);
            wire += octets;
            pages += 1;
            var ack = net_bitstream::BitWriter { .. };
            let base = pending[cid].baseline;
            let seq = pending[cid].sequence;
            let applied = net_iris::receive_delivery(rx[cid],cid,packet,ack,epoch,tick);
            assert(applied == (if round == 8 { 256 } else { 0 }));
            assert(rx[cid].last_applied_sequence == (if round < 8 { base } else { seq }));
            if round < 8 {
                assert(rx[cid].objs[0].health == 600 && !rx[cid].objs[255].active);
            } else {
                assert(rx[cid].objs[0].health == 10 && rx[cid].objs[255].health == 265);
            }
            if round == 8 {
                assert(ack.bit_pos == 128 && tx.last_ack_sequence[cid] == base);
                for slot in 256 {
                    assert(rx[cid].objs[slot].active && rx[cid].objs[slot].health == slot+10 &&
                           rx[cid].objs[slot].tags == slot+42 && abs(rx[cid].objs[slot].pos.x - slot) < 0.02);
                }
                commits += 1;
            } else if round == 12 {
                assert(ack.bit_pos == 128 && applied == 0);
                reacks += 1;
                send_bits(sockets[cid],peers.clients[cid],server.port,ack);
                let received = receive_bits(server,sessions.clients[cid],sockets[cid].port);
                if cid < 63 {
                    assert(!net_iris::accept_delivery_ack(tx,cid+1,pending[cid+1],received,epoch));
                }
                assert(!net_iris::accept_delivery_ack(tx,cid,pending[cid],received,epoch-1));
                assert(net_iris::accept_delivery_ack(tx,cid,pending[cid],received,epoch));
                assert(!net_iris::accept_delivery_ack(tx,cid,pending[cid],received,epoch));
                assert(net_iris::dirty_object_count(tx,cid) == 1);
                acks += 1;
            } else { assert(ack.bit_pos == 0); }
            format(trace,",[",octets,",",rx[cid].incoming.seen,",",applied,",",ack.bit_pos,",",
                   rx[cid].last_applied_sequence,",",tx.last_ack_sequence[cid],",",rx[cid].objs[0].health,"]");
        }
        trace.push(']');
    }
    var recovered: i64 = 0;
    for cid in 64 {
        assert(net_iris::prepare_delivery(tx,cid,pending[cid],DELTA_BUDGET,epoch));
        assert(pending[cid].page_mask == 0 && pending[cid].packet.bit_pos == 96);
        send_bits(server,sessions.clients[cid],sockets[cid].port,pending[cid].packet);
        let packet = receive_bits(sockets[cid],peers.clients[cid],server.port);
        var ack = net_bitstream::BitWriter { .. };
        assert(net_iris::receive_delivery(rx[cid],cid,packet,ack,epoch,611) == 1);
        assert(rx[cid].objs[255].health == 900 && rx[cid].incoming.sequence == 0);
        send_bits(sockets[cid],peers.clients[cid],server.port,ack);
        let received = receive_bits(server,sessions.clients[cid],sockets[cid].port);
        assert(net_iris::accept_delivery_ack(tx,cid,pending[cid],received,epoch));
        assert(net_iris::dirty_object_count(tx,cid) == 0 && tx.last_ack_sequence[cid] == rx[cid].last_applied_sequence);
        recovered += 1;
    }
    assert(commits == 64 && expired == 64 && acks == 64 && reacks == 64 && recovered == 64);
    print("ok Iris fragments negotiated=",negotiated," pages=",pages," partial_expired=",expired,
          " commits=",commits," reacks=",reacks," recovered=",recovered," bytes=",wire);
    format(report,"{\"epoch\":",epoch,",\"negotiated\":",negotiated,",\"pages\":",pages,
           ",\"packed_bytes\":",packed,",\"fields\":",fields,",\"received_bytes\":",wire,
           ",\"wait_ns\":",wait_ns,",\"expired\":",expired,",\"commits\":",commits,
           ",\"acks\":",acks,",\"reacks\":",reacks,",\"recovered\":",recovered,",\"rounds\":[");
    report.append(trace);
    report.append("],\"travel\":[");
    travel_updates(tx,rx,pending,sessions,peers,server,sockets,report);
    report.append("]}");
}

// Exercise non-adjacent ranges and malformed frames using the real UDP
// bridge as well as the domain checks. Faults are injected before send.
fn sparse_fragments(server: const udp_transport::Socket&, client: const udp_transport::Socket&,
                    down: net_secure_session::ClientSession&, up: net_secure_session::ClientSession&) {
    var tx = net_iris::ReplicationState { .. };
    var rx = net_iris::ClientShadow { .. };
    var pending = net_iris::Delivery { .. };
    var hello = net_bitstream::BitWriter { .. };
    var ack = net_bitstream::BitWriter { .. };
    let epoch = down.epoch as i64;
    assert(net_iris::pack_fragment_hello(63,epoch,hello));
    assert(!net_iris::accept_fragment_hello(tx,63,epoch,hello));
    assert(net_iris::pack_schema_hello(hello));
    assert(net_iris::apply_schema_hello_for(tx,63,hello) && net_iris::apply_schema_hello_for(rx,63,hello));
    assert(net_iris::pack_fragment_hello(63,epoch,hello));
    assert(!net_iris::accept_fragment_hello(tx,62,epoch,hello));
    assert(!net_iris::accept_fragment_hello(tx,63,epoch+1,hello));
    assert(net_iris::accept_fragment_hello(tx,63,epoch,hello));
    hello.bytes[2] ^= 1;
    assert(!net_iris::accept_fragment_hello(tx,63,epoch,hello) && tx.fragment_epoch[63] == 0);
    hello.bytes[2] ^= 1;
    assert(net_iris::accept_fragment_hello(tx,63,epoch,hello));
    // Only slots 0..63 and 248..255. One huge update near exhaustion.
    for i in 72 {
        let slot = if i < 64 { i } else { i+184 };
        assert(net_iris::spawn_obj(tx,slot,(slot+1) as u32,float3 { 1,0,2 },float4 { 0,0,0,1 },30,1));
    }
    tx.next_sequence[63] = 4294967295;
    tx.last_sent_sequence[63] = 4294967294;
    tx.last_ack_sequence[63] = 4294967294;
    rx.last_applied_sequence = 4294967294;
    assert(!net_iris::prepare_delivery(tx,63,pending,DELTA_BUDGET,epoch+1));
    assert(net_iris::prepare_delivery(tx,63,pending,DELTA_BUDGET,epoch));
    assert(pending.page_mask == 9 && pending.sequence == 4294967295 && tx.next_sequence[63] == 0);
    var first = net_bitstream::BitWriter { .. };
    var last = net_bitstream::BitWriter { .. };
    assert(!net_iris::delivery_piece(pending,1,first) && !net_iris::delivery_piece(pending,4,first));
    assert(net_iris::delivery_piece(pending,0,first) && net_iris::delivery_piece(pending,3,last));
    assert(net_iris::receive_delivery(rx,63,last,ack,epoch,1) == 0 && rx.incoming.seen == 0);
    assert(net_iris::accept_fragment_hello(rx,63,epoch,hello));
    // Missing schema, wrong connection/epoch/baseline/sequence, illegal
    // page/mask/count/attempt, wrong slot and malformed terminators.
    for k in 13 {
        var bad = first;
        if k == 0 { bad.bytes[1] = 0; }
        if k == 1 { bad.bytes[2] = 62; }
        if k == 2 { bad.bytes[3] ^= 1; }
        if k == 3 { bad.bytes[9] ^= 1; }
        if k == 4 { bad.bytes[5] ^= 1; }
        if k == 5 { bad.bytes[13] = 4; }
        if k == 6 { bad.bytes[14] = 1; }
        if k == 7 { bad.bytes[15] = 2; }
        if k == 8 { bad.bytes[17] = 4; }
        if k == 9 { bad.bytes[18] |= 128; }
        if k == 10 { bad.bit_pos -= 1; }
        if k == 11 { bad.bit_pos += 1; }
        if k == 12 { bad.bytes[19] &= 225; }
        send_bits(server,down,client.port,bad);
        let received = receive_bits(client,up,server.port);
        assert(net_iris::receive_delivery(rx,63,received,ack,epoch,1) == 0);
        assert(ack.bit_pos == 0 && rx.incoming.seen == 0 && rx.last_applied_sequence == 4294967294);
    }
    assert(net_iris::receive_delivery(rx,63,last,ack,epoch,2) == 0 && rx.incoming.seen == 8);
    var conflict = last;
    conflict.bytes[20] ^= 1;
    assert(net_iris::receive_delivery(rx,63,conflict,ack,epoch,3) == 0 && ack.bit_pos == 0);
    assert(net_iris::receive_delivery(rx,63,first,ack,epoch,1) == 0 && rx.incoming.seen == 8);
    assert(net_iris::receive_delivery(rx,63,first,ack,epoch,10) == 0 && rx.incoming.expired);
    assert(!rx.objs[255].active && !rx.objs[0].active && ack.bit_pos == 0);
    assert(!net_iris::prepare_delivery(tx,63,pending,1090,epoch) && pending.retries == 0);
    assert(!net_iris::prepare_delivery(tx,63,pending,DELTA_BUDGET,epoch+1) && pending.retries == 0);
    for attempt in 1..4 {
        assert(net_iris::prepare_delivery(tx,63,pending,DELTA_BUDGET,epoch));
        assert(net_iris::delivery_piece(pending,0,first) && net_iris::delivery_piece(pending,3,last));
        assert(net_iris::receive_delivery(rx,63,first,ack,epoch,10+attempt) == 0 && ack.bit_pos == 0);
        if attempt == 2 {
            conflict = last;
            conflict.bytes[20] ^= 1;
            assert(net_iris::receive_delivery(rx,63,conflict,ack,epoch,12) == 0 && ack.bit_pos == 0);
        }
        let n = net_iris::receive_delivery(rx,63,last,ack,epoch,10+attempt);
        assert(n == (if attempt == 1 { 72 } else { 0 }) && ack.bit_pos == 128);
        assert(rx.objs[255].active && rx.objs[0].active && !rx.objs[200].active);
        assert(abs(rx.objs[255].pos.x - 1.0) < 0.02);
    }
    assert(!net_iris::prepare_delivery(tx,63,pending,DELTA_BUDGET,epoch));
    assert(net_iris::dirty_object_count(tx,63) == 72 && tx.last_ack_sequence[63] == 4294967294);
    for i in 16 {
        var bad_ack = ack;
        bad_ack.bytes[i] ^= 1;
        assert(!net_iris::accept_delivery_ack(tx,63,pending,bad_ack,epoch));
    }
    assert(net_iris::accept_delivery_ack(tx,63,pending,ack,epoch));
    assert(tx.last_ack_sequence[63] == 4294967295 && net_iris::dirty_object_count(tx,63) == 0);
    assert(net_iris::exhausted(tx,63,0,pending,16));
    net_iris::set_health(tx,0,31);
    assert(!net_iris::prepare_delivery(tx,63,pending,DELTA_BUDGET,epoch));
    assert(tx.next_sequence[63] == 0 && net_iris::dirty_object_count(tx,63) == 1);
    print("ok sparse Iris 72 slots, 13 invalid UDP pages, 16 invalid ACKs, timeout, retries and exhaustion");
}

fn drain_secure_server(sock: const udp_transport::Socket&,
                       sessions: net_secure_session::ServerSessions&,
                       sw:       dedicated_server::ServerWorld&,
                       sockets: const udp_transport::Socket[64]&, tick: i64,
                       accepted: i64&, rejected: i64&, reordered: i64&) {
    var seen_second: bool[64] = [false; 64];
    var raw:       u8[>..] = [];
    var host:      u8[>..] = [];
    var from_port: i32     = 0;
    while udp_transport::recv(sock, raw, host, from_port, 0) {
        if raw.len < net_secure_session::HEADER_BYTES { rejected += 1; continue; }
        let cid: i64 = raw[4] | ((raw[5] as i64) << 8);
        if cid < 0 || cid >= net_secure_session::MAX_CLIENTS {
            rejected += 1;
            continue;
        }
        assert(host[..] == LOOPBACK && from_port == sockets[cid].port);
        var msg: u8[>..] = [];
        if net_secure_session::open_packet(sessions.clients[cid], raw[..], msg) {
            var first: u8[>..] = [];
            var second: u8[>..] = [];
            var dup: u8[>..] = [];
            format(first, "INP_", cid, "_", tick, "_A");
            format(second, "INP_", cid, "_", tick, "_B");
            format(dup, "DUP_", tick);
            if msg[..] == second[..] { seen_second[cid] = true; }
            else if msg[..] == first[..] {
                if seen_second[cid] { reordered += 1; }
            } else { assert(cid == 0 && msg[..] == dup[..]); }
            accepted += 1;
            sw.packets_rx += 1;
        } else {
            rejected += 1;
            sw.rejected_rx += 1;
        }
    }
}

fn capture_report_arg(out: u8[>..]&) {
    let argv = args();
    var i: i64 = 1;
    while i < argv.len {
        if argv[i] == "--report" && i + 1 < argv.len {
            out.clear(); out.append(argv[i + 1]); return;
        }
        i += 1;
    }
}

// An overlong datagram must not become a valid MAX_PACKET-byte prefix.
// Verify both polling modes consume it and leave the next datagram intact.
fn check_datagram_boundary(server: const udp_transport::Socket&, client: const udp_transport::Socket&) {
    var raw: u8[>..] = [];
    for i in net_udp::MAX_PACKET+1 { raw.push((i % 251) as u8); }
    var data: u8[>..] = [];
    var addr: u8[>..] = [];
    var port: i32 = 0;
    for i in 2 {
        let timeout = if i == 0 { 100 } else { 0 };
        assert(!udp_transport::send(client, raw[..], LOOPBACK, server.port));
        assert(net::sendto(client.fd, raw[..], LOOPBACK, server.port) == raw.len);
        assert(udp_transport::send(client, raw[..net_udp::MAX_PACKET], LOOPBACK, server.port));
        if timeout == 0 { assert(net::poll_read(server.fd, 100) == 1); }
        assert(!udp_transport::recv(server, data, addr, port, timeout as i32));
        assert(data.len == 0 && addr.len == 0 && port == 0);
        assert(udp_transport::recv(server, data, addr, port, 100));
        assert(port == client.port && data[..] == raw[..net_udp::MAX_PACKET]);
    }
}

fn check_delivery_edges() {
    var tx = net_iris::ReplicationState { .. };
    var rx = net_iris::ClientShadow { .. };
    var pending = net_iris::Delivery { .. };
    var hello = net_bitstream::BitWriter { .. };
    var ack = net_bitstream::BitWriter { .. };
    assert(net_iris::spawn_obj(tx, 0, 1, float3 { 0,0,0 }, float4 { 0,0,0,1 }, 20, 1));
    assert(!net_iris::prepare_delivery(tx, 63, pending, DELTA_BUDGET));
    assert(net_iris::pack_schema_hello(hello));
    assert(net_iris::apply_schema_hello_for(tx, 63, hello));
    assert(!net_iris::prepare_delivery(tx, 63, pending, 4));
    assert(tx.last_sent_sequence[63] == 0 && pending.sequence == 0 && tx.bytes_sent == 0);
    assert(net_iris::prepare_delivery(tx, 63, pending, DELTA_BUDGET));
    assert(net_iris::receive_delivery(rx, 63, pending.packet, ack) == 0 && ack.bit_pos == 0);
    assert(net_iris::apply_schema_hello_for(rx, 63, hello));
    let original = pending.packet;
    var altered = original;
    let n = net_bitstream::writer_bytes_used(original);
    assert(original.bit_pos % 8 != 0);
    altered.bytes[n-1] |= 128;
    var raw: u8[>..] = [];
    assert(!net_bitstream::encode_packet_bytes(altered, raw));
    assert(net_iris::receive_delivery(rx, 63, altered, ack) == 0 && ack.bit_pos == 0);
    assert(net_bitstream::encode_packet_bytes(original, raw));
    raw[raw.len-1] |= 128;
    assert(!net_bitstream::decode_packet_bytes(raw[..], altered));
    assert(net_iris::receive_delivery(rx, 63, original, ack) == 1);
    let good = ack;
    altered = original;
    altered.bytes[n-2] ^= 1;
    assert(net_iris::receive_delivery(rx, 63, altered, ack) == 0 && ack.bit_pos == 0);
    assert(rx.objs[0].tags == 1);
    for i in 9 {
        var invalid = good;
        invalid.bytes[i] ^= 1;
        assert(!net_iris::accept_delivery_ack(tx, 63, pending, invalid));
    }
    ack = good;
    ack.bit_pos -= 1;
    assert(!net_iris::accept_delivery_ack(tx, 63, pending, ack));
    net_iris::set_health(tx,0,21);
    assert(!net_iris::prepare_delivery(tx, 63, pending, n-1) && pending.retries == 0);
    for i in 3 {
        assert(net_iris::prepare_delivery(tx, 63, pending, DELTA_BUDGET));
        assert(pending.retries == i+1 && pending.packet.bytes[..n] == original.bytes[..n]);
    }
    assert(!net_iris::prepare_delivery(tx, 63, pending, DELTA_BUDGET));
    assert(pending.retries == 3 && tx.last_ack_sequence[63] == 0);
    assert(net_iris::receive_delivery(rx, 63, pending.packet, ack) == 0 && ack.bit_pos == 72);
    hello.bytes[2] ^= 1;
    assert(!net_iris::apply_schema_hello_for(tx, 63, hello));
    assert(!net_iris::accept_delivery_ack(tx, 63, pending, ack) && tx.last_ack_sequence[63] == 0);
    assert(net_iris::pack_schema_hello(hello) && net_iris::apply_schema_hello_for(tx, 63, hello));
    assert(net_iris::accept_delivery_ack(tx, 63, pending, ack));
    assert(net_iris::dirty_object_count(tx,63) == 1);
    assert(net_iris::prepare_delivery(tx, 63, pending, DELTA_BUDGET));
    assert(net_iris::receive_delivery(rx, 63, pending.packet, ack) == 1 && rx.objs[0].health == 21);
    assert(net_iris::accept_delivery_ack(tx, 63, pending, ack));
    assert(net_iris::dirty_object_count(tx,63) == 0);
}

fn run_self_test(report_path: const u8[:]) {
    // Invalidate any previous artifact before opening sockets. If the live
    // pressure run aborts, the gate must observe `pending` instead of a stale
    // passing report from an earlier invocation.
    if report_path.len > 0 {
        var pending_report: u8[>..] = [];
        format(pending_report, "{\"schema\":\"kx.v4.network.v1\",\"status\":\"pending\"}");
        assert(asset_io::save_text(report_path, pending_report[..]));
    }
    var sw = dedicated_server::ServerWorld { .. };
    var sessions = net_secure_session::ServerSessions { .. };
    var peers = net_secure_session::ServerSessions { .. };
    dedicated_server::init(sw, 60, 64);

    // Admit 64 concurrent encrypted client sessions
    for cid in 64 {
        let ok = dedicated_server::join_client(
            sw, sessions, cid, 50000 + (cid as u64), 0x1020304050607080, 0xA0B0C0D0E0F01122,
            float3 { (cid % 8) * 10.0, 0.0, (cid / 8) * 10.0 });
        assert(ok);
        peers.clients[cid] = sessions.clients[cid];
        peers.active_count += 1;
    }
    assert(sessions.active_count == 64);

    // Spawn near + far actors to test spatial relevancy & byte budget
    let a_near = dedicated_server::add_actor(sw, float3 { 2.0, 1.0, 2.0 }, 0);
    let a_far = dedicated_server::add_actor(sw, float3 { 500.0, 1.0, 500.0 }, 1);
    assert(a_near == 0 && a_far == 1);
    sw.actors[a_near].vel = float3 { 1.5, 0.0, 0.0 };
    dedicated_server::step_tick(sw, 0.016667);

    var srv_sock = udp_transport::Socket { .. };
    assert(udp_transport::open(srv_sock, LOOPBACK, 0));
    var sockets: udp_transport::Socket[64] = [udp_transport::Socket { .. }; 64];
    var ports: u8[>..] = [];
    for cid in 64 {
        assert(udp_transport::open(sockets[cid], LOOPBACK, 0));
        assert(sockets[cid].port != srv_sock.port);
        for j in cid { assert(sockets[cid].port != sockets[j].port); }
        if cid != 0 { ports.push(','); }
        format(ports, sockets[cid].port);
    }

    check_datagram_boundary(srv_sock, sockets[0]);
    check_delivery_edges();

    // Client 0 & Client 1 send encrypted inputs -> Server decrypts & authenticates
    assert(net_secure_transport::send_secure_udp(sockets[0], peers.clients[0], "127.0.0.1", srv_sock.port, "INP_C0_T1"));
    var msg:    u8[>..] = [];
    var from_p: i32     = 0;
    assert(net_secure_transport::recv_secure_udp(srv_sock, sessions.clients[0], msg, from_p, 100));
    assert(msg[..] == "INP_C0_T1" && from_p == sockets[0].port);
    sw.packets_rx += 1;

    assert(net_secure_transport::send_secure_udp(sockets[1], peers.clients[1], "127.0.0.1", srv_sock.port, "INP_C1_T1"));
    assert(net_secure_transport::recv_secure_udp(srv_sock, sessions.clients[1], msg, from_p, 100));
    assert(msg[..] == "INP_C1_T1" && from_p == sockets[1].port);
    sw.packets_rx += 1;

    // Replay & Tamper rejection check
    var replay_raw: u8[>..] = [];
    var stale_c0 = peers.clients[0];
    stale_c0.tx_seq = 0;
    assert(net_secure_session::seal_packet(stale_c0, "STALE_REPLAY", replay_raw));
    var drop_out: u8[>..] = [];
    assert(!net_secure_session::open_packet(sessions.clients[0], replay_raw[..], drop_out));
    sw.rejected_rx += 1;

    // Authoritative spatial-relevancy delta replication from server -> client 0 over live UDP!
    var delta_b: u8[>..] = [];
    let packed_n = dedicated_server::build_client_delta(sw, 0, 512, delta_b);
    assert(packed_n == 1 && delta_b.len == 16); // only near actor replicated, far actor culled!
    assert(net_secure_transport::send_secure_udp(srv_sock, sessions.clients[0], "127.0.0.1", sockets[0].port, delta_b[..]));
    var rx_delta: u8[>..] = [];
    assert(net_secure_transport::recv_secure_udp(sockets[0], peers.clients[0], rx_delta, from_p, 100));
    assert(rx_delta[..] == delta_b[..] && from_p == srv_sock.port);

    // 64-client real-socket pressure run. Every client sends an authenticated
    // pair per tick. The pair is put on the wire in reverse order, a bounded
    // deterministic subset is dropped, and client 0 sends one exact duplicate
    // per tick. This exercises anti-replay and out-of-order acceptance against
    // the live UDP stack, rather than a logical transport mock.
    var stress_wire:   i64 = 0;
    var stress_drop:   i64 = 0;
    var stress_accept: i64 = 0;
    var stress_reject: i64 = 0;
    var stress_reordered: i64 = 0;
    var stress_duplicates: i64 = 0;
    var stress_jitter_max_ms: i64 = 0;
    for tick in 1..9 {
        for cid in 64 {
            var first:  u8[>..] = [];
            var second: u8[>..] = [];
            format(first, "INP_", cid, "_", tick, "_A");
            format(second, "INP_", cid, "_", tick, "_B");
            // Suppress known packets before send. Count only observed reversed pairs.
            let drop_first = ((cid + tick) % 5) == 0;
            let drop_second = ((cid * 3 + tick) % 7) == 0;
            if drop_first { stress_drop += 1; }
            if drop_second { stress_drop += 1; }
            let sent = send_reordered_pair(sockets[cid], peers.clients[cid], first[..], second[..],
                                           srv_sock.port, drop_first, drop_second);
            assert(sent == (if drop_first { 0 } else { 1 }) + (if drop_second { 0 } else { 1 }));
            stress_wire += sent;
        }
        var dup_payload: u8[>..] = [];
        format(dup_payload, "DUP_", tick);
        let copies = send_duplicate(sockets[0], peers.clients[0], dup_payload[..], srv_sock.port);
        assert(copies == 2);
        stress_wire += copies;
        stress_duplicates += 1;
        // Real bounded high-jitter scheduling between batches (0..100 ms).
        let jitter_ms = (tick * 37) % 101;
        if jitter_ms > stress_jitter_max_ms { stress_jitter_max_ms = jitter_ms; }
        sleep_ms(jitter_ms as i32);
        drain_secure_server(srv_sock, sessions, sw, sockets, tick, stress_accept, stress_reject, stress_reordered);
    }
    sleep_ms(20);
    drain_secure_server(srv_sock, sessions, sw, sockets, 8, stress_accept, stress_reject, stress_reordered);
    assert(stress_wire > 600 && stress_drop > 0);
    assert(stress_accept > 500 && stress_reject >= 8);
    assert(stress_accept + stress_reject == stress_wire);

    assert(stress_accept == 857 && stress_reject == 8);
    assert(stress_wire == 865 && stress_drop == 175 && stress_reordered == 353 && stress_duplicates == 8);
    let stress_loss_bps = (stress_drop * 10000) / (stress_wire + stress_drop);
    var trace: u8[>..] = [];
    var fragments: u8[>..] = [];
    var reconnect: u8[>..] = [];
    let m = run_replication(sw, sessions, peers, srv_sock, sockets, trace, fragments, reconnect);
    sparse_fragments(srv_sock,sockets[63],sessions.clients[63],peers.clients[63]);
    assert(dedicated_server::lag_rewind_bounded(200, 50) == 136);
    let server_port = srv_sock.port;
    udp_transport::close(srv_sock);
    var handles_end = udp_transport::live_handles(srv_sock);
    for cid in 64 {
        udp_transport::close(sockets[cid]);
        handles_end += udp_transport::live_handles(sockets[cid]);
    }
    assert(handles_end == 0);
    print("ok kx_server 64p authoritative UDP (clients=64 rx=", sw.packets_rx,
          " rejected=", sw.rejected_rx, " pressure_accept=", stress_accept,
          " pressure_reject=", stress_reject, " dropped=", stress_drop,
          " loss_bps=", stress_loss_bps,
          " reordered_pairs=", stress_reordered, " duplicate_batches=", stress_duplicates,
          " jitter_max_ms=", stress_jitter_max_ms,
          " delta_actors=", packed_n, " epoch=", sessions.world_epoch, " handles=0)");

    print("ok Iris clients=64 ticks=", m.soak_ticks, " packets=", m.packets, " acks=", m.acks, " compact=", m.compact,
          " retries=", m.retries, " reacks=", m.reacks, " late=", m.late, " duplicates=", m.duplicates,
          " tick_lag=", m.tick_lag, " rtt_max_ns=", m.rtt_max_ns, " handles=", handles_end);
    if report_path.len > 0 {
        var report: u8[>..] = [];
        format(report, "{\"schema\":\"kx.v4.network.v1\",\"status\":\"measured\",",
               "\"clients\":64,\"impairment_seed\":37,\"wire_packets\":", stress_wire,
               ",\"dropped_packets\":", stress_drop,
               ",\"accepted_packets\":", stress_accept,
               ",\"rejected_packets\":", stress_reject,
               ",\"reordered_pairs\":", stress_reordered,
               ",\"duplicate_batches\":", stress_duplicates,
               ",\"jitter_max_ms\":", stress_jitter_max_ms,
               ",\"loss_bps\":", stress_loss_bps,
               ",\"snapshot_delta_actors\":", packed_n,
               ",\"replication_schema_version\":", net_iris::REPLICATION_SCHEMA_VERSION,
               ",\"replication_packets\":", m.packets, ",\"replication_fields\":", m.fields,
               ",\"replication_bytes\":", m.bytes, ",\"replication_acks\":", m.acks,
               ",\"replication_schema_negotiated\":", (if m.negotiated == 64 { 1 } else { 0 }), ",\"replication_schema_rejects\":", m.schema_rejects,
               ",\"travel_epoch\":", m.soak_epoch, ",\"handles_end\":", handles_end,
               ",\"soak\":{\"negotiated\":", m.negotiated, ",\"ticks\":", m.soak_ticks, ",\"tick_hz\":", sw.tick_hz,
               ",\"elapsed_ns\":", m.elapsed_ns, ",\"server_port\":", server_port, ",\"ports\":[");
        report.append(ports);
        format(report, "],\"data_drops\":", m.dropped_data, ",\"ack_drops\":", m.dropped_ack,
               ",\"retries\":", m.retries, ",\"reacks\":", m.reacks, ",\"duplicates\":", m.duplicates,
               ",\"late_rejected\":", m.late, ",\"compact\":", m.compact, ",\"snapshot_bytes\":", m.snapshot_bytes,
               ",\"max_tick_lag\":", m.tick_lag, ",\"rtt_max_ns\":", m.rtt_max_ns, ",\"rtt_sum_ns\":", m.rtt_sum_ns,
               ",\"rtt_jitter_max_ns\":", m.jitter_ns, ",\"frames\":[");
        report.append(trace);
        report.append("]},\"fragments\":");
        report.append(fragments);
        report.append(",\"reconnect\":");
        report.append(reconnect);
        report.push('}');
        assert(asset_io::save_text(report_path, report[..]));
    }
}

fn main() {
    var report_path: u8[>..] = [];
    capture_report_arg(report_path);
    run_self_test(report_path[..]);
}
