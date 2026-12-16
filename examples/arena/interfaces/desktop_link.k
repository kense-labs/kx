namespace link;
import os;
import net;
import examples.arena.interfaces.wire;
import examples.arena.domain.duel;

root struct Client {
    address: u8[>..] = [],
    state: i64[>..] = [],
    port: i32 = 18765,
    host: i64 = -1,
    id: i64 = 0,
    seq: i64 = 0,
    choice: i64 = 12,
    arena: i64 = 0,
    ready: bool = false,
    inflight: i64 = 0,
    response: u8[>..] = [],
    deadline: i64 = 0,
}

fn cancel(c: Client&) {
    if c.inflight > 0 { net::close(c.inflight); }
    c.inflight = 0;
    c.response.clear();
}

// Only one packet at a time. Never wait on the host's simulation from
// the render loop. Menu admission and clean departure use request below.
fn begin(c: Client&, op: i64, mask: i64, now: i64) -> bool {
    if c.inflight != 0 { return false; }
    c.seq += 1;
    let packet = str("GET /play/", c.id, ",", c.seq, ",", op, ",", c.choice, ",", c.arena, ",",
        if c.ready { 1 } else { 0 }, ",", mask, " HTTP/1.1\r\nHost: kx\r\nConnection: close\r\n\r\n");
    let fd = net::connect_ip(c.address, c.port, if op==1||op==3 {160} else {15});
    if fd <= 0 { return false; }
    let _ = net::set_nodelay(fd, true);
    if net::write_some(fd, packet) != packet.len { net::close(fd); return false; }
    c.inflight = fd;
    c.deadline = now + 350;
    return true;
}

fn receive_state(c: Client&) -> bool {
    let response=c.response[..];
    if response.len < 15 || response[..12] != "HTTP/1.1 200" { return false; }
    for i in response.len - 3 {
        if response[i..i + 4] != "\r\n\r\n" { continue; }
        var s: i64[>..] = [];
        if !wire::numbers(response[i + 4..], s) || (s.len != 12 && s.len != 54) { return false; }
        if s[0] > 2 || s[1] > 3 || s[3] >= duel::STAGES || s[6] >= 40 || s[9] >= 40 { return false; }
        if s[1] > 0 && (s.len != 54 || s[21] >= 40 || s[39] >= 40 || s[49] > 3) { return false; }
        c.state.clear();
        c.state.append(s);
        return true;
    }
    false
}

// Return 0 for a partial reply, 1 for an accepted state and -1 on failure.
fn poll(c: Client&, now: i64) -> i64 {
    if c.inflight<=0 {return 0;}
    while c.response.len<4096 && now<c.deadline {
        let got=net::read_some(c.inflight,c.response,4096-c.response.len);
        if got== -2 {return 0;}
        if got>0 {continue;}
        let ok=got==0 && receive_state(c);
        cancel(c);
        return if ok {1} else {-1};
    }
    cancel(c);
    return -1;
}

fn request(c: Client&, op: i64, mask: i64) -> bool {
    cancel(c);
    if !begin(c,op,mask,clock_ns()/1000000) {return false;}
    while true {
        let state=poll(c,clock_ns()/1000000);
        if state!=0 {return state==1;}
        let _=net::poll_read(c.inflight,8);
    }
    return false;
}

fn disconnect(c: Client&) {
    cancel(c);
    if c.host >= 0 {
        let _ = proc_kill(c.host, 15);
        let _ = proc_wait(c.host);
        proc_close(c.host);
        c.host = -1;
    } else if c.state.len > 0 && c.state[0] == 2 {
        let _ = request(c, 2, 0);
    }
    c.state.clear();
    c.ready = false;
}

fn enter(c: Client&, create: bool, practice: bool) -> bool {
    c.id = clock_ns() % 99999999999999 + 1;
    c.ready = false;
    if create {
        c.address.clear();
        c.address.append("127.0.0.1");
        let bind = if practice { "127.0.0.1" } else { "0.0.0.0" };
        let probe = net::listen_tcp(bind, c.port);
        if probe <= 0 { return false; }
        net::close(probe);
        let dir = resource_dir();
        let command = str(dir,"arena\0",dir,"krun\0",dir,"battle\0",bind,"\0",c.port,"\0localhost\0");
        c.host = proc_spawn_ex(command, dir, "", true, "", false, false);
        if c.host < 0 { return false; }
        for i in 40 {
            sleep_ms(15);
            if request(c, 1, 0) && c.state[0] == 1 {
                if !practice || request(c, 4, 0) { return true; }
                break;
            }
        }
    } else {
        if request(c, 3, 0) && c.state[0] == 2 { return true; }
    }
    disconnect(c);
    false
}
