// Native K room host. The KRun guest owns every fixed simulation step.
import os;
import net;
import games.arena.application.competition;
import games.arena.interfaces.room;
import games.arena.interfaces.wire;
import games.arena.infrastructure.guest;

fn main() {
    let argv = args();
    assert(argv.len == 6);
    var port: i64[>..] = [];
    assert(wire::numbers(argv[4], port) && port.len == 1 && port[0] > 0 && port[0] < 65536);
    let listener = net::listen_tcp(argv[3], port[0] as i32);
    assert(listener > 0);
    var m = competition::Match { .. };
    let kernel = guest::command(argv[1], argv[2]);
    var ip: u8[>..] = [];
    if argv[3] == "0.0.0.0" {
        if argv[5].len > 0 { ip.append(argv[5]); }
        else { let _ = net::outbound_ip(ip); }
    }
    else { ip.append(argv[3]); }
    print("KX  |  三国 · 风云再起    ", ip, ":", port[0]);
    var address: u8[>..] = [];
    format(address, ip, ":", port[0]);
    flush_stdout();
    while true {
        let ok = competition::advance(m, clock_ns() / 1000000) { state, frame, result =>
            guest::execute(kernel, state, frame, result)
        };
        if !ok {
            print("KRun failed to return a valid battle frame");
            break;
        }
        let fd = net::accept(listener, 4);
        if fd > 0 {
            room::serve(m, fd, address);
            net::close(fd);
        }
    }
    net::close(listener);
}
