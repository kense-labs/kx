import engine.domain.net_udp;
fn main() {
    var b: u8[>..] = [];
    var h = net_udp::Header { .. };
    var cmd = net_udp::InputCmd { seq: 1, move_x: -1, .. };
    var s = net_udp::EntityState { .. };
    net_udp::encode_input(1, 0, 0, cmd, b);
    assert(net_udp::decode_input(b, h, cmd));
    net_udp::step_entity(s, cmd);
    net_udp::encode_snapshot(2, 0, 0, s, b);
    assert(net_udp::decode_snapshot(b, h, s));
}
