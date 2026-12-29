// Live reconnect regression for the dedicated server. Keep the other 63
// clients receiving updates during both retirements and snapshot recovery.
namespace kx_reconnect;

import std;
import os;
import vec;
import engine.domain.net_iris;
import engine.domain.net_iris_link;
import engine.domain.net_bitstream;
import engine.domain.dedicated_server;
import engine.domain.net_secure_session;
import engine.infrastructure.udp_transport;
import engine.infrastructure.iris_transport;

let PEER: i64 = 62;
let ADDRESS = "127.0.0.1";

// Six independent updates must reach both endpoints of every other link.
// Check the subtraction only after ordering has ruled out sequence wrap.
fn advanced_six(base: u32, sent: u32, applied: u32) -> bool
    ensures result == (sent >= base && sent-base == 6 && applied == sent)
{
    return sent >= base && sent-base == 6 && applied == sent;
}

struct Previous {
    snapshot: net_bitstream::BitWriter = net_bitstream::BitWriter { .. },
    snapshot_ack: net_bitstream::BitWriter = net_bitstream::BitWriter { .. },
    delta: net_bitstream::BitWriter = net_bitstream::BitWriter { .. },
    delta_ack: net_bitstream::BitWriter = net_bitstream::BitWriter { .. },
    offer: net_bitstream::BitWriter = net_bitstream::BitWriter { .. },
}

fn read_frame(sock: const udp_transport::Socket&, sess: net_secure_session::ClientSession&,
              port: i32) -> net_bitstream::BitWriter {
    var wire = net_bitstream::BitWriter { .. };
    assert(iris_transport::receive_frame(sock,sess,port,wire,100));
    return wire;
}

fn flush_others(tx: net_iris::ReplicationState&, rx: net_iris::ClientShadow[>..]&,
                pending: net_iris::Delivery[>..]&, sessions: net_secure_session::ServerSessions&,
                peers: net_secure_session::ServerSessions&, server: const udp_transport::Socket&,
                sockets: const udp_transport::Socket[64]&, tick: i64) {
    for cid in 64 {
        if cid == PEER { continue; }
        let base = tx.last_ack_sequence[cid];
        let count = net_iris::dirty_object_count(tx,cid);
        assert(count > 0 && pending[cid].sequence == 0 && rx[cid].last_applied_sequence == base);
        assert(iris_transport::send_update(server,sessions.clients[cid],ADDRESS,sockets[cid].port,
                                           tx,pending[cid],tick) > 0);
        let pages = if pending[cid].page_mask == 0 { 1 } else { net_iris::page_count(pending[cid].page_mask) };
        for page in pages {
            let n = iris_transport::receive_update(sockets[cid],peers.clients[cid],ADDRESS,server.port,rx[cid],tick,100);
            assert(n == (if page+1 == pages { count } else { 0 }));
        }
        assert(iris_transport::receive_ack(server,sessions.clients[cid],sockets[cid].port,tx,pending[cid],100));
        assert(pending[cid].sequence == 0 && net_iris::dirty_object_count(tx,cid) == 0);
        assert(rx[cid].last_applied_sequence == base+1 && tx.last_ack_sequence[cid] == base+1);
        assert(rx[cid].objs[0].health == tx.objs[0].health && rx[cid].objs[255].health == tx.objs[255].health);
    }
}

fn handshake(tx: net_iris::ReplicationState&, rx: net_iris::ClientShadow&, generation: u32,
             server: const udp_transport::Socket&, client: const udp_transport::Socket&,
             down: net_secure_session::ClientSession&, up: net_secure_session::ClientSession&,
             old: Previous&) {
    let epoch = down.epoch as i64;
    var offer = net_bitstream::BitWriter { .. };
    assert(net_iris::pack_schema_hello(offer));
    assert(!net_iris::apply_schema_hello_for(tx,PEER,offer));
    assert(!net_iris::apply_schema_hello_for(rx,PEER,offer));
    assert(net_iris::pack_compact_hello(offer) && !net_iris::accept_compact_hello(rx,PEER,offer));
    assert(net_iris::pack_fragment_hello(PEER,epoch,offer) && !net_iris::accept_fragment_hello(tx,PEER,epoch,offer));
    if generation > 1 {
        assert(iris_transport::send_frame(client,up,ADDRESS,server.port,old.offer));
        let stale = read_frame(server,down,client.port);
        assert(!net_iris::accept_resume_hello(tx,PEER,epoch,true,stale));
    }
    assert(net_iris::pack_resume_hello(PEER,epoch,generation,true,offer));
    for i in 19 {
        var bad = offer;
        bad.bytes[i] ^= 1;
        assert(!net_iris::accept_resume_hello(tx,PEER,epoch,true,bad));
    }
    assert(!net_iris::accept_resume_hello(tx,PEER,epoch,false,offer));
    assert(!net_iris::delivery_ready(tx,PEER) && !net_iris::delivery_ready(rx,PEER));
    assert(iris_transport::send_frame(client,up,ADDRESS,server.port,offer));
    let request = read_frame(server,down,client.port);
    assert(net_iris::accept_resume_hello(tx,PEER,epoch,true,request));
    assert(iris_transport::send_frame(server,down,ADDRESS,client.port,offer));
    let response = read_frame(client,up,server.port);
    assert(net_iris::accept_resume_hello(rx,PEER,epoch,true,response));
    assert(net_iris::delivery_ready(tx,PEER) && net_iris::delivery_ready(rx,PEER));
    old.offer = offer;
}

// Old generation payloads use the same slot, epoch, sequence, baseline and
// fragment mask. Deliver them on the current loopback link, before the valid
// data and ACK, so only generation binding can distinguish their ownership.
fn reject_stale(tx: net_iris::ReplicationState&, rx: net_iris::ClientShadow&, pending: net_iris::Delivery&,
                server: const udp_transport::Socket&, client: const udp_transport::Socket&,
                down: net_secure_session::ClientSession&, up: net_secure_session::ClientSession&,
                data: const net_bitstream::BitWriter&, ack: const net_bitstream::BitWriter&, tick: i64) {
    let base = tx.last_ack_sequence[PEER];
    // After the full snapshot the four committed pages must stay cached
    // for an exact re-ACK until the next valid delta arrives.
    let seen: u32 = if base == 0 { 0 } else { 15 };
    assert(base <= 1 && rx.incoming.seen == seen && rx.incoming.committed == (base == 1));
    let before = rx.objs[255].health;
    assert(iris_transport::send_frame(server,down,ADDRESS,client.port,data));
    assert(iris_transport::receive_update(client,up,ADDRESS,server.port,rx,tick,100) == 0);
    assert(rx.last_applied_sequence == base && rx.incoming.seen == seen &&
           rx.incoming.committed == (base == 1) && rx.incoming.sequence == base);
    assert(rx.objs[255].health == before && rx.objs[255].active == (base == 1));
    assert(iris_transport::send_frame(client,up,ADDRESS,server.port,ack));
    assert(!iris_transport::receive_ack(server,down,client.port,tx,pending,100));
    assert(tx.last_ack_sequence[PEER] == base && pending.sequence == base+1);
}

// Deliver every altered receipt to the parser. A lost datagram must not
// satisfy a rejection test. The unmodified receipt follows in the caller.
fn reject_bad_receipts(tx: net_iris::ReplicationState&, pending: net_iris::Delivery&,
                       server: const udp_transport::Socket&, client: const udp_transport::Socket&,
                       down: net_secure_session::ClientSession&, up: net_secure_session::ClientSession&,
                       good: const net_bitstream::BitWriter&) {
    let base = tx.last_ack_sequence[PEER];
    let mask = pending.page_mask;
    let dirty = net_iris::dirty_object_count(tx,PEER);
    let n = net_bitstream::writer_bytes_used(good);
    for i in n+2 {
        var bad = good;
        if i < n { bad.bytes[i] ^= 1; }
        else if i == n { bad.bit_pos -= 8; }
        else { bad.bytes[n] = 0; bad.bit_pos += 8; }
        assert(iris_transport::send_frame(client,up,ADDRESS,server.port,bad));
        let got = read_frame(server,down,client.port);
        assert(got.bit_pos == bad.bit_pos);
        assert(!net_iris::accept_delivery_ack(tx,PEER,pending,got,down.epoch));
        assert(pending.sequence == base+1 && pending.page_mask == mask &&
               tx.fragment_pending[PEER] == (mask != 0) && tx.last_ack_sequence[PEER] == base &&
               tx.baseline_sequence[PEER] == base && net_iris::dirty_object_count(tx,PEER) == dirty);
    }
}

fn snapshot(tx: net_iris::ReplicationState&, rx: net_iris::ClientShadow&, pending: net_iris::Delivery&,
            server: const udp_transport::Socket&, client: const udp_transport::Socket&,
            down: net_secure_session::ClientSession&, up: net_secure_session::ClientSession&,
            old: Previous&, tick: i64, trace: u8[>..]&) {
    let epoch = down.epoch as i64;
    assert(net_iris::dirty_object_count(tx,PEER) == 256 && tx.last_ack_sequence[PEER] == 0);
    assert(!net_iris::prepare_delivery(tx,PEER,pending,1102,epoch) && tx.next_sequence[PEER] == 1);
    assert(net_iris::prepare_delivery(tx,PEER,pending,iris_transport::DELTA_BUDGET,epoch));
    assert(pending.page_mask == 15 && pending.sequence == 1 && pending.baseline == 0);
    if pending.generation > 1 {
        reject_stale(tx,rx,pending,server,client,down,up,old.snapshot,old.snapshot_ack,tick);
    }
    var ack = net_bitstream::BitWriter { .. };
    var records: i64 = 0;
    var bytes: i64 = 0;
    for i in 4 {
        var page = net_bitstream::BitWriter { .. };
        assert(net_iris::delivery_piece(pending,3-i,page));
        if i == 0 { old.snapshot = page; }
        assert(iris_transport::send_frame(server,down,ADDRESS,client.port,page));
        let wire = read_frame(client,up,server.port);
        bytes += net_bitstream::writer_bytes_used(wire);
        records += net_iris::receive_delivery(rx,PEER,wire,ack,epoch,tick);
        if i < 3 { assert(records == 0 && !rx.objs[255].active && ack.bit_pos == 0); }
    }
    assert(records == 256 && bytes == 4412 && ack.bit_pos == 224);
    for slot in 256 {
        assert(rx.objs[slot].active && rx.objs[slot].health == tx.objs[slot].health &&
               rx.objs[slot].tags == tx.objs[slot].tags && length(rx.objs[slot].pos - tx.objs[slot].pos) < 0.02);
    }
    reject_bad_receipts(tx,pending,server,client,down,up,ack);
    old.snapshot_ack = ack;
    assert(iris_transport::send_frame(client,up,ADDRESS,server.port,ack));
    assert(iris_transport::receive_ack(server,down,client.port,tx,pending,100));
    assert(tx.last_ack_sequence[PEER] == 1 && net_iris::dirty_object_count(tx,PEER) == 0);
    format(trace,",\"snapshot\":[",records,",",bytes,",",rx.objs[0].health,",",tx.last_ack_sequence[PEER],"]");
}

fn compact_update(tx: net_iris::ReplicationState&, rx: net_iris::ClientShadow&, pending: net_iris::Delivery&,
                  server: const udp_transport::Socket&, client: const udp_transport::Socket&,
                  down: net_secure_session::ClientSession&, up: net_secure_session::ClientSession&,
                  old: Previous&, tick: i64, trace: u8[>..]&) {
    let epoch = down.epoch as i64;
    var raw = net_bitstream::BitWriter { .. };
    assert(net_iris::pack_delta(tx,PEER,raw) == 0 && tx.next_sequence[PEER] == 2);
    assert(!net_iris::prepare_delivery(tx,PEER,pending,15,epoch));
    assert(net_iris::prepare_delivery(tx,PEER,pending,16,epoch));
    assert(pending.sequence == 2 && pending.packet.bit_pos == 32 && pending.page_mask == 0);
    assert(!net_iris::ack_conn_sequence(tx,PEER,2));
    assert(net_iris::receive_delivery(rx,PEER,pending.packet,raw,epoch,tick) == 0 && raw.bit_pos == 0);
    assert(net_iris::apply_delta_for(rx,PEER,pending.packet) == 0);
    if pending.generation > 1 {
        reject_stale(tx,rx,pending,server,client,down,up,old.delta,old.delta_ack,tick);
    }
    assert(net_iris::delivery_piece(pending,0,old.delta));
    assert(iris_transport::send_frame(server,down,ADDRESS,client.port,old.delta));
    let wire = read_frame(client,up,server.port);
    assert(net_iris::receive_delivery(rx,PEER,wire,old.delta_ack,epoch,tick) == 1);
    assert(old.delta_ack.bit_pos == 168 && wire.bit_pos == 128);
    reject_bad_receipts(tx,pending,server,client,down,up,old.delta_ack);
    assert(iris_transport::send_frame(client,up,ADDRESS,server.port,old.delta_ack));
    assert(iris_transport::receive_ack(server,down,client.port,tx,pending,100));
    assert(tx.last_ack_sequence[PEER] == 2 && rx.last_applied_sequence == 2 &&
           rx.objs[255].health == tx.objs[255].health && net_iris::dirty_object_count(tx,PEER) == 0);
    format(trace,",\"compact\":[",net_bitstream::writer_bytes_used(wire)-net_iris_link::LINK_HEADER_BYTES,",",
           net_bitstream::writer_bytes_used(wire),",",rx.objs[255].health,",",tx.last_ack_sequence[PEER],"]");
}

// The final retry is allowed the same eight simulation ticks as a fragment
// window. Keep serving all other slots while this link is outstanding.
fn run(sw: dedicated_server::ServerWorld&, tx: net_iris::ReplicationState&, rx: net_iris::ClientShadow[>..]&,
       pending: net_iris::Delivery[>..]&, sessions: net_secure_session::ServerSessions&,
       peers: net_secure_session::ServerSessions&, server: const udp_transport::Socket&,
       sockets: udp_transport::Socket[64]&, report: u8[>..]&) {
    var old = Previous { .. };
    let epoch = sessions.world_epoch as i64;
    let started = clock_ns();
    let initial_tick = sw.tick;
    assert(initial_tick == 600 && epoch == 4);
    format(report,"{\"slot\":",PEER,",\"epoch\":",epoch,",\"start\":",initial_tick,",\"cycles\":[");
    for cycle in 1..3 {
        let prior = (cycle-1) as u32;
        let generation = cycle as u32;
        let port = sockets[PEER].port;
        let baseline = tx.last_ack_sequence;
        assert(sw.views[PEER].generation == prior && tx.generation[PEER] == prior);
        assert(!dedicated_server::join_client(sw,sessions,PEER,1,1,2,float3 { 0,0,0 }));
        if cycle > 1 { report.push(','); }
        format(report,"{\"old_port\":",port,",\"attempts\":[");
        if cycle == 2 {
            for slot in 256 {
                net_iris::set_tags(tx,slot,(5000+slot) as u32);
                net_iris::set_health(tx,slot,(512+slot) as i32);
            }
        }
        for attempt in 4 {
            net_iris::set_health(tx,0,(500+cycle*10+attempt) as i32);
            let sent = iris_transport::send_update(server,sessions.clients[PEER],ADDRESS,port,tx,pending[PEER],sw.tick);
            assert(sent == (if cycle == 1 { 12 } else { 1372 }));
            let pages = if cycle == 1 { 1 } else { 4 };
            var applied: i64 = 0;
            var ack = net_bitstream::BitWriter { .. };
            for i in pages {
                let data = read_frame(sockets[PEER],peers.clients[PEER],server.port);
                if cycle == 2 && i == 3 { continue; }
                // Suppress ACKs on cycle one. Drop the last fragment on cycle two.
                applied += net_iris::receive_delivery(rx[PEER],PEER,data,ack,epoch,sw.tick);
            }
            assert(applied == (if cycle == 1 && attempt == 0 { 1 } else { 0 }));
            assert(ack.bit_pos == (if cycle == 1 { 72 } else { 0 }));
            assert(!net_iris::travel_ready(tx) && pending[PEER].retries == attempt);
            assert(tx.last_ack_sequence[PEER] == baseline[PEER]);
            if attempt > 0 { report.push(','); }
            format(report,"[",attempt,",",sw.tick,",",sent,",",applied,",",ack.bit_pos,",",
                   rx[PEER].incoming.seen,",",rx[PEER].last_applied_sequence,",",tx.last_ack_sequence[PEER],"]");
            flush_others(tx,rx,pending,sessions,peers,server,sockets,sw.tick);
            for dt in 8 {
                assert(!dedicated_server::retire_exhausted(sw,sessions,tx,PEER,prior,pending[PEER]));
                let target = started + (sw.tick+1-initial_tick)*1000000000/sw.tick_hz;
                while clock_ns() < target { sleep_ms(1); }
                dedicated_server::step_tick(sw,1.0/60.0);
            }
        }
        assert(!net_iris::prepare_delivery(tx,PEER,pending[PEER],iris_transport::DELTA_BUDGET,epoch));
        assert(!dedicated_server::retire_exhausted(sw,sessions,tx,PEER,generation,pending[PEER]));
        assert(!dedicated_server::leave_client(sw,sessions,tx,PEER,prior,pending[0]));
        assert(dedicated_server::retire_exhausted(sw,sessions,tx,PEER,prior,pending[PEER]));
        assert(!dedicated_server::leave_client(sw,sessions,tx,PEER,prior,pending[PEER]));
        assert(net_secure_session::disconnect_client(peers,PEER));
        assert(sessions.active_count == 63 && peers.active_count == 63 && net_iris::travel_ready(tx));
        assert(pending[PEER].sequence == 0 && !tx.fragment_pending[PEER] && tx.closed[PEER]);
        format(report,"],\"retired\":",sw.tick,",\"offline\":",sessions.active_count);
        var spatial: u8[>..] = [];
        assert(dedicated_server::build_client_delta(sw,PEER,512,spatial) == 0 && spatial.len == 0);
        assert(!net_iris::delivery_ready(tx,PEER));
        assert(!dedicated_server::join_client(sw,sessions,PEER,1,1,2,float3 { 0,0,0 }));
        assert(!dedicated_server::rejoin_client(sw,sessions,tx,PEER,generation,1,1,2,float3 { 0,0,0 }));
        assert(sessions.active_count == 63 && tx.closed[PEER]);
        net_iris::set_health(tx,0,(505+cycle*10) as i32);
        flush_others(tx,rx,pending,sessions,peers,server,sockets,sw.tick);
        var replacement = udp_transport::Socket { .. };
        assert(udp_transport::open(replacement,ADDRESS,0) && replacement.port != port);
        udp_transport::close(sockets[PEER]);
        assert(udp_transport::live_handles(sockets[PEER]) == 0);
        sockets[PEER] = replacement;
        // Test admission data is local to this fixture. The production caller
        // supplies a newly authorized session when the client returns.
        assert(dedicated_server::rejoin_client(sw,sessions,tx,PEER,prior,60000+(cycle as u64),
                                               0x1020304050607080,0xA0B0C0D0E0F01122,float3 { 3,0,7 }));
        peers.clients[PEER] = sessions.clients[PEER];
        peers.active_count += 1;
        assert(!dedicated_server::rejoin_client(sw,sessions,tx,PEER,prior,1,1,2,float3 { 0,0,0 }));
        assert(net_iris::restart_shadow(rx[PEER],PEER,generation));
        assert(!net_iris::restart_shadow(rx[PEER],PEER,generation));
        assert(!net_iris::restart_shadow(rx[PEER],0,generation));
        assert(tx.last_ack_sequence[PEER] == 0 && rx[PEER].last_applied_sequence == 0);
        assert(!rx[PEER].objs[0].active && !rx[PEER].objs[255].active && rx[PEER].incoming.seen == 0);
        assert(sw.views[PEER].online && sw.views[PEER].last_rx_tick == sw.tick &&
               sw.views[PEER].generation == generation && sessions.active_count == 64 && peers.active_count == 64);
        assert(!net_iris::prepare_delivery(tx,PEER,pending[PEER],iris_transport::DELTA_BUDGET,epoch));
        format(report,",\"generation\":",tx.generation[PEER],",\"port\":",sockets[PEER].port,
               ",\"restored\":",sessions.active_count,",\"dirty\":",net_iris::dirty_object_count(tx,PEER));
        handshake(tx,rx[PEER],generation,server,sockets[PEER],sessions.clients[PEER],peers.clients[PEER],old);
        snapshot(tx,rx[PEER],pending[PEER],server,sockets[PEER],sessions.clients[PEER],peers.clients[PEER],old,sw.tick,report);
        net_iris::set_health(tx,255,(700+cycle) as i32);
        compact_update(tx,rx[PEER],pending[PEER],server,sockets[PEER],sessions.clients[PEER],peers.clients[PEER],old,sw.tick,report);
        flush_others(tx,rx,pending,sessions,peers,server,sockets,sw.tick);
        report.append(",\"peers\":[");
        for cid in 64 {
            if cid == PEER { continue; }
            assert(tx.generation[cid] == 0 && advanced_six(baseline[cid],tx.last_ack_sequence[cid],rx[cid].last_applied_sequence) && tx.compact_v1[cid] == (cid%2 == 0));
            if cid != 0 { report.push(','); }
            format(report,"[",cid,",",sockets[cid].port,",",baseline[cid],",",tx.last_ack_sequence[cid],",",
                   rx[cid].last_applied_sequence,",",rx[cid].objs[255].health,"]");
        }
        report.append("]}");
    }
    assert(net_iris::travel_ready(tx) && sw.tick == initial_tick+64);
    format(report,"],\"end\":",sw.tick,",\"elapsed_ns\":",clock_ns()-started);
    last_ack(sw,tx,rx,pending,sessions,peers,server,sockets,report);
    report.push('}');
    print("ok Iris reconnect generation=",tx.generation[PEER]," peers=",sessions.active_count,
          " retire_attempts=8 last_ack_saved=1 tick=",sw.tick," ack=",tx.last_ack_sequence[PEER]);
}

// A valid last ACK arriving one tick before retirement must keep the same
// session. Delivery of the first three ACKs is suppressed, not fabricated.
fn last_ack(sw: dedicated_server::ServerWorld&, tx: net_iris::ReplicationState&,
            rx: net_iris::ClientShadow[>..]&, pending: net_iris::Delivery[>..]&,
            sessions: net_secure_session::ServerSessions&, peers: net_secure_session::ServerSessions&,
            server: const udp_transport::Socket&, sockets: const udp_transport::Socket[64]&,
            report: u8[>..]&) {
    let port = sockets[PEER].port;
    let epoch = sessions.world_epoch;
    let start = clock_ns();
    let initial = sw.tick;
    net_iris::set_health(tx,255,703);
    flush_others(tx,rx,pending,sessions,peers,server,sockets,sw.tick);
    var ack = net_bitstream::BitWriter { .. };
    var applied: i64 = 0;
    for attempt in 4 {
        assert(iris_transport::send_update(server,sessions.clients[PEER],ADDRESS,port,tx,pending[PEER],sw.tick) == 16);
        let wire = read_frame(sockets[PEER],peers.clients[PEER],server.port);
        let n = net_iris::receive_delivery(rx[PEER],PEER,wire,ack,epoch,sw.tick);
        assert(n == (if attempt == 0 { 1 } else { 0 }) && ack.bit_pos == 168);
        applied += n;
        let wait = if attempt == 3 { 7 } else { 8 };
        for i in wait {
            let target = start+(sw.tick-initial+1)*1000000000/sw.tick_hz;
            while clock_ns() < target { sleep_ms(1); }
            dedicated_server::step_tick(sw,1.0/60.0);
            assert(!dedicated_server::retire_exhausted(sw,sessions,tx,PEER,2,pending[PEER]));
        }
    }
    let emitted = pending[PEER].final_send_tick;
    assert(sw.tick == emitted+7 && !net_iris::mark_final_send(tx,PEER,2,pending[PEER],sw.tick));
    assert(iris_transport::send_frame(sockets[PEER],peers.clients[PEER],ADDRESS,server.port,ack));
    assert(iris_transport::receive_ack(server,sessions.clients[PEER],port,tx,pending[PEER],100));
    let accepted = sw.tick;
    dedicated_server::step_tick(sw,1.0/60.0);
    assert(!dedicated_server::retire_exhausted(sw,sessions,tx,PEER,2,pending[PEER]));
    assert(applied == 1 && sw.views[PEER].online && sessions.active_count == 64 &&
           tx.generation[PEER] == 2 && tx.last_ack_sequence[PEER] == 3 && pending[PEER].sequence == 0);
    for i in 64 {
        assert(rx[i].objs[255].health == 703 && rx[i].last_applied_sequence == tx.last_ack_sequence[i] &&
               net_iris::dirty_object_count(tx,i) == 0);
    }
    format(report,",\"grace\":[",emitted,",",accepted,",",sw.tick,",",applied,",",tx.generation[PEER],
           ",",tx.last_ack_sequence[PEER],",",sessions.active_count,",",rx[PEER].objs[255].health,"]");
}
