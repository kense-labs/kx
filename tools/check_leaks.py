"""OS-level zombie process and native memory-leak verification gate for KX."""
import os
import re
import subprocess
import sys


def run_checked(cmd):
    proc = subprocess.run(cmd, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    print(proc.stdout, end="", flush=True)
    if proc.returncode != 0:
        raise SystemExit(f"Command failed ({proc.returncode}): {' '.join(cmd)}")
    return proc.stdout


def measure_smoke_rss(breach_bin: str, frames: int) -> int:
    cmd = ["/usr/bin/time", "-l", breach_bin, "--smoke", "--frames", str(frames)]
    proc = subprocess.run(cmd, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if proc.returncode != 0 or f"ok breach smoke: frames={frames} " not in proc.stdout:
        print(proc.stdout)
        raise SystemExit(f"breach --smoke --frames {frames} failed ({proc.returncode})")
    footprint = re.search(r"(\d+)\s+peak memory footprint", proc.stdout)
    if footprint:
        print(f"breach {frames}f peak footprint={footprint.group(1)} bytes")
    m = re.search(r"(\d+)\s+maximum resident set size", proc.stdout)
    if not m:
        raise SystemExit(f"Could not parse RSS from /usr/bin/time -l:\n{proc.stdout}")
    return int(m.group(1))


def scan_kx_zombies() -> list[str]:
    proc = subprocess.run(
        ["ps", "-axo", "pid,ppid,stat,comm,args"],
        text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=True,
    )
    rows = []
    parents: dict[str, str] = {}
    for line in proc.stdout.splitlines()[1:]:
        parts = line.split(None, 4)
        if len(parts) < 5:
            continue
        pid, ppid, stat, comm, args = parts
        parents[pid] = ppid
        rows.append((pid, stat, comm, args))

    ancestors = set()
    cur = str(os.getpid())
    while cur and cur not in ancestors:
        ancestors.add(cur)
        cur = parents.get(cur, "")

    targets = {"breach", "breach_server", "breach_kernel", "resource_leak_tests"}
    bad = []
    for pid, stat, comm, args in rows:
        if pid in ancestors:
            continue
        comm_base = os.path.basename(comm).strip("()")
        exe_base = os.path.basename(args.split(None, 1)[0]).strip("()")
        is_target = (
            comm_base in targets
            or exe_base in targets
            or ((comm_base == "krun" or exe_base == "krun") and "breach_kernel" in args)
        )
        if is_target:
            bad.append(f"{pid} ({stat}) {args}")
    return bad


def main():
    if len(sys.argv) != 6:
        raise SystemExit(
            "usage: check_leaks.py <leak_test_bin> <breach_bin> <server_bin> <krun_bin> <kernel_bin>"
        )
    leak_bin, breach_bin, server_bin, krun_bin, kernel_bin = sys.argv[1:6]

    # 1. Run in-process GPU/UI/Box3D/Audio/Subprocess lifecycle & anti-zombie stress suite.
    run_checked([leak_bin, server_bin, krun_bin, kernel_bin])

    # 2. Verify zero lingering live or zombie (<defunct>) KX processes on OS table.
    strays = scan_kx_zombies()
    if strays:
        raise SystemExit("Leaked or zombie KX processes detected:\n  " + "\n  ".join(strays))

    # 3. Verify flat physical RSS between 150 frames and 350 frames (no per-frame native leak).
    if os.path.exists("/usr/bin/time"):
        rss_150 = measure_smoke_rss(breach_bin, 150)
        rss_350 = measure_smoke_rss(breach_bin, 350)
        growth = (rss_350 - rss_150) / max(1, rss_150)
        print(f"ok RSS stability: 150f={rss_150 // (1024 * 1024)}MB, "
              f"350f={rss_350 // (1024 * 1024)}MB (delta={growth * 100:+.2f}%)")
        if growth > 0.12:
            raise SystemExit(f"RSS grew by {growth * 100:.1f}% (> 12% threshold): potential native leak")

        rss_long = measure_smoke_rss(breach_bin, 1500)
        long_growth = (rss_long - rss_150) / max(1, rss_150)
        print(f"RSS 150f={rss_150} 1500f={rss_long} bytes (delta={long_growth:+.2%})")
        if long_growth > 0.12:
            raise SystemExit(f"Long run RSS grew by {long_growth:.2%} (> 12% threshold)")

    strays_after = scan_kx_zombies()
    if strays_after:
        raise SystemExit("Leaked or zombie KX processes after smoke:\n  " + "\n  ".join(strays_after))
    print("ok OS process table clean (0 KX zombies, 0 orphaned servers/kernels)")


if __name__ == "__main__":
    main()
