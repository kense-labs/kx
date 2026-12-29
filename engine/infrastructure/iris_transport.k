// Iris delivery over an already admitted UDP session. The session supplies
// the slot and world. Only the replication state supplies the generation.
namespace iris_transport;

import std;
import engine.domain.net_udp;
import engine.domain.net_secure_session;
import engine.domain.net_bitstream;
import engine.domain.net_iris;
import engine.infrastructure.udp_transport;
import engine.infrastructure.net_secure_transport;

let DELTA_BUDGET: i64 = net_udp::MAX_PACKET - net_secure_session::HEADER_BYTES - 4;

fn fits_datagram(size: i64) -> bool
    ensures result == (size >= 1 && size <= 1172)
{
    return size > 0 && size <= DELTA_BUDGET;
}

fn send_frame(sock: const udp_transport::Socket&, session: net_secure_session::ClientSession&,
              host: const u8[:], port: i32, packet: const net_bitstream::BitWriter&) -> bool {
    if sock.fd < 0 || port < 1 || port > 65535 || !net_bitstream::valid_packet_bits(packet.bit_pos) ||
       !fits_datagram(net_bitstream::writer_bytes_used(packet)) { return false; }
    var payload: u8[>..] = [];
    return net_bitstream::encode_packet_bytes(packet,payload) &&
           net_secure_transport::send_secure_udp(sock,session,host,port,payload[..]);
}

fn receive_frame(sock: const udp_transport::Socket&, session: net_secure_session::ClientSession&,
                 port: i32, packet: net_bitstream::BitWriter&, timeout_ms: i32 = 0) -> bool {
    packet = net_bitstream::BitWriter { .. };
    if port < 1 || port > 65535 { return false; }
    var payload: u8[>..] = [];
    var source: i32 = 0;
    return net_secure_transport::recv_secure_udp(sock,session,payload,source,timeout_ms) &&
           source == port && net_bitstream::decode_packet_bytes(payload[..],packet);
}

// A partial send is still outstanding. Only an actual final transmission
// starts the grace period, and the ACK path alone retires the dirty fields.
fn send_update(sock: const udp_transport::Socket&, session: net_secure_session::ClientSession&,
               host: const u8[:], port: i32, tx: net_iris::ReplicationState&,
               pending: net_iris::Delivery&, tick: i64) -> i64 {
    let cid = session.client_id as i64;
    let prior_retries = pending.retries;
    if tick < 0 || sock.fd < 0 || port < 1 || port > 65535 ||
       session.state != net_secure_session::SESS_ACTIVE ||
       !net_iris::prepare_delivery(tx,cid,pending,DELTA_BUDGET,session.epoch) { return 0; }
    var bytes: i64 = 0;
    for page in 4 {
        if pending.page_mask == 0 && page != 0 { break; }
        if pending.page_mask != 0 && (pending.page_mask & net_iris::page_bit(page)) == 0 { continue; }
        var packet = net_bitstream::BitWriter { .. };
        if !net_iris::delivery_piece(pending,page,packet) ||
           !send_frame(sock,session,host,port,packet) {
            // A local failure must not consume the last retry and leave
            // the link waiting forever for an ACK that cannot arrive.
            pending.retries = prior_retries;
            return 0;
        }
        bytes += net_bitstream::writer_bytes_used(packet);
    }
    if pending.retries == net_iris::MAX_DELIVERY_RETRIES &&
       !net_iris::mark_final_send(tx,cid,pending.generation,pending,tick) { return 0; }
    return bytes;
}

// Returns the number of applied records. Zero includes partial groups and
// rejected frames. -1 signals receive failure and -2 signals ACK send failure.
fn receive_update(sock: const udp_transport::Socket&, session: net_secure_session::ClientSession&,
                  host: const u8[:], port: i32, rx: net_iris::ClientShadow&,
                  tick: i64, timeout_ms: i32 = 0) -> i64 {
    var packet = net_bitstream::BitWriter { .. };
    if tick < 0 || !receive_frame(sock,session,port,packet,timeout_ms) { return -1; }
    var ack = net_bitstream::BitWriter { .. };
    let n = net_iris::receive_delivery(rx,session.client_id,packet,ack,session.epoch,tick);
    if ack.bit_pos > 0 && !send_frame(sock,session,host,port,ack) { return -2; }
    return n;
}

fn receive_ack(sock: const udp_transport::Socket&, session: net_secure_session::ClientSession&,
               port: i32, tx: net_iris::ReplicationState&, pending: net_iris::Delivery&,
               timeout_ms: i32 = 0) -> bool {
    var frame = net_bitstream::BitWriter { .. };
    if !receive_frame(sock,session,port,frame,timeout_ms) { return false; }
    return net_iris::accept_delivery_ack(tx,session.client_id,pending,frame,session.epoch);
}
