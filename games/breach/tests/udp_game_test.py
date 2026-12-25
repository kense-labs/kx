"""Exercise the real GPU, physics and UDP loop in two independent Breach clients."""

import re
import socket
import subprocess
import sys
import time
from pathlib import Path


RESULT = re.compile(
    r"ok udp game: seat=(\d+) epoch=(\d+) seq=(\d+) digest=(\d+) remote=(\d+) reconciles=(\d+)"
)


def main(executable):
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
        probe.bind(("127.0.0.1", 0))
        port = str(probe.getsockname()[1])
    common = [str(Path(executable).resolve()), "--smoke", "--frames", "100"]
    modes = [
        ["--udp-host", port, "--client-id", "101"],
        ["--udp", "127.0.0.1", port, "--client-id", "202"],
    ]
    children = []
    results = []
    deadline = time.monotonic() + 60
    try:
        for mode in modes:
            children.append(subprocess.Popen(common + mode, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True))
        for expected, process in enumerate(children, 1):
            output, _ = process.communicate(timeout=max(0.1, deadline - time.monotonic()))
            match = RESULT.search(output)
            if process.returncode or "ok breach smoke" not in output or not match:
                raise RuntimeError(f"Breach seat {expected} failed ({process.returncode})\n{output}")
            seat, epoch, seq, digest, remote, reconciles = map(int, match.groups())
            if (seat, epoch, seq, remote) != (expected, 1, 2, 1) or reconciles < 1:
                raise RuntimeError(f"Unexpected seat {expected} event or position count\n{output}")
            results.append(digest)
            print(output.strip())
        if results[0] != results[1]:
            raise RuntimeError(f"Event digests differ: {results}")
        print(f"ok udp_game: both processes applied a peer blast and agreed on digest {results[0]}")
    finally:
        for process in children:
            if process.poll() is None:
                process.kill()
            process.wait()


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) == 2 else "./build/breach")
