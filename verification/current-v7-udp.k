// Executable witnesses for the K predictor. No sockets, devices or packet timing.
import engine.domain.net_udp;

fn main() {
    var p = net_udp::Predictor { .. };
    var auth = net_udp::EntityState { .. };
    let first = net_udp::predict_input(p, -22000, 25000, 1);
    assert(first.seq == 1 && first.move_x == -20000 && first.move_z == 20000);
    net_udp::step_entity(auth, first);
    auth.ack_seq = 1;
    assert(auth.pos_x_mm == -96 && auth.pos_z_mm == 96);
    let second = net_udp::predict_input(p, 100, -150, 2);
    var reference = auth;
    net_udp::step_entity(reference, second);
    assert(net_udp::reconcile(p, auth));
    assert(p.pending.len == 1 && p.pending[0].seq == 2 && p.replayed_cmds == 1);
    assert(p.state.digest == reference.digest && p.state.tick == 2);
    var stale = auth;
    stale.ack_seq = 0;
    assert(!net_udp::reconcile(p, stale));
    assert(p.state.digest == reference.digest && p.pending.len == 1);
    for i in 65 {
        let _ = net_udp::predict_input(p, 0, 0, 0);
    }
    assert(p.pending.len == 64 && p.pending[0].seq == 4 && p.pending[63].seq == 67);

    p.ack_bits = 31;
    var reset = net_udp::EntityState { epoch: 2, ack_seq: 4294967294, .. };
    assert(net_udp::reconcile(p, reset));
    assert(p.pending.len == 0 && p.ack_bits == 0 && p.last_ack == 4294967294);
    assert(!net_udp::reconcile(p, auth));
    let last = net_udp::predict_input(p, 0, -1, 0);
    assert(last.seq == 4294967295 && p.next_seq == 0);
    let stopped = net_udp::predict_input(p, 1, 1, 1);
    assert(stopped.seq == 0 && p.state.tick == 1 && p.pending.len == 1);
    reset.epoch = 3;
    reset.ack_seq = 4294967295;
    assert(net_udp::reconcile(p, reset));
    assert(p.next_seq == 0 && p.pending.len == 0 && p.state.tick == 0);
    reset.epoch = 4;
    reset.ack_seq = 0;
    assert(net_udp::reconcile(p, reset));
    assert(p.next_seq == 1 && p.last_ack == 0);
}
