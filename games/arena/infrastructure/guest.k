namespace guest;
import engine.domain.input;
import engine.infrastructure.transport;
import games.arena.interfaces.wire;

// Build the invariant command prefix once. The transport appends the
// snapshot and sampled controls as one argument, without a shell.
fn command(runtime: const u8[:], program: const u8[:]) -> u8[>..] {
    return str(runtime, "\0run\0--\0", program, "\0");
}

fn execute(kernel: const u8[:], state: const i64[:], frame: input::Frame, result: i64[>..]&) -> bool {
    var payload: u8[>..] = [];
    for n in state { format(payload, n, ","); }
    format(payload, frame.left, ",", frame.right);
    var response: u8[>..] = [];
    return transport::kernel(kernel, payload, response) && wire::numbers(response, result);
}
