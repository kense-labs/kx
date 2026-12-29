"""Require both KX's JIT indexed draw and its threaded AOT scene on the chosen native backend."""
import argparse
import os
from pathlib import Path
import subprocess
import sys

parser = argparse.ArgumentParser()
parser.add_argument("--warm", action="store_true", help="allow locked dependency downloads for both AOT and JIT")
parser.add_argument("--windows-memory", type=Path, metavar="REPORT",
                    help="write PID-scoped D3D12 process memory samples to a new JSON file")
args = parser.parse_args()
if args.windows_memory:
    if sys.platform != "win32":
        parser.error("--windows-memory requires Windows")
    if args.windows_memory.exists() or not args.windows_memory.parent.is_dir():
        parser.error("choose a new report file in an existing directory")
backend = {"win32": 2, "darwin": 1, "linux": 3}.get(sys.platform)
if backend is None:
    sys.exit("Requires Metal, D3D12 or Vulkan")
root = Path(__file__).resolve().parents[1]
output = root / "build" / "native-e2e"
output.mkdir(parents=True, exist_ok=True)
binary = output / ("scene.exe" if os.name == "nt" else "scene")
# AOT and JIT may use different native dependency caches.
flags = ["--locked", "--stdlib", "."]
if not args.warm:
    flags.append("--offline")
env = dict(os.environ, K_GFX_NATIVE_SWAPCHAIN="1", K_GFX_NATIVE_FAULT="")
subprocess.run(["k", "build", "-O0", "games/voyager/tests/native_scene_frame_e2e.k",
                *flags, "-o", str(binary)],
               cwd=root, check=True, env=env, timeout=1200)
scene_markers = [f"native backend={backend} ", "ok KX native scene frame E2E"]
if args.windows_memory:
    scene_markers.extend(["ok native recovered scene serial=11", "ok native retirement serial=75"])
if sys.platform == "linux":
    scene_markers.append("ok Vulkan recovered scene serial=")
for command, markers in [
    (["k", "run", "engine/tests/native_draw_e2e.k", *flags],
     [f"ok KX indexed draw backend={backend}"]),
    ([str(binary)], scene_markers),
]:
    if args.windows_memory and command == [str(binary)]:
        from windows_scene_memory import sample_scene, save_report
        result, report = sample_scene(command, root, env, timeout=300)
    else:
        result = subprocess.run(command, cwd=root, env=env, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, timeout=300)
    print(result.stdout, end="", flush=True)
    if sys.platform == "linux" and any(issue in result.stdout for issue in
                                       ("Validation Error", "VUID-", "SYNC-HAZARD")):
        sys.exit(f"Vulkan validation failed for {command}")
    if result.returncode or not all(marker in result.stdout for marker in markers):
        sys.exit(f"Failed or skipped native execution of {command}")
if args.windows_memory:
    save_report(args.windows_memory, report, binary, root / "k.lock")
