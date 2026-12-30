"""Run one native KX calibration capture, isolating checks from timed profiles."""
import argparse
import hashlib
import json
import os
import platform
import re
import sqlite3
import subprocess
import tempfile
from pathlib import Path

if __package__:
    from .m0_frames import BACKENDS, INIT_PRESENTS, add_nsys, parse
else:
    from m0_frames import BACKENDS, INIT_PRESENTS, add_nsys, parse

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / "build" / ("flagship.exe" if os.name == "nt" else "flagship")
SHADERS = ("interleave.comp", "vulkan/mesh.vert", "vulkan/mesh.frag", "vulkan/noop.comp",
           "vulkan/triangle.vert", "vulkan/triangle.frag", "vulkan/post.vert", "vulkan/post.frag")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def output(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True, timeout=60).strip()


def check_spirv(binary, shader_root):
    """Match the locked backend's offline shader output to this specific executable."""
    executable = binary.read_bytes()
    shaders = {}
    with tempfile.TemporaryDirectory(prefix="kx-spv-") as directory:
        compiled = Path(directory) / "shader.spv"
        for name in SHADERS:
            output("glslangValidator", "-V", "--target-env", "vulkan1.2",
                   "-o", compiled, shader_root / name)
            output("spirv-val", "--target-env", "vulkan1.2", compiled)
            if not compiled.stat().st_size or compiled.read_bytes() not in executable:
                raise ValueError(f"{name} missing or mismatched in {binary}")
            shaders[name] = digest(compiled)
    return shaders


def replay_color(dest, width, height, frames):
    """Compare decoded pixels within one replay, never across different devices."""
    from PIL import Image

    start = INIT_PRESENTS + 1
    subprocess.run(["gfxrecon-replay", "--swapchain", "offscreen", "--screenshots",
                    f"{start}-{start + frames - 1}", "--screenshot-format", "png", "material.gfxr"],
                   cwd=dest, check=True, timeout=300)
    hashes = {}
    for i in range(start, start + frames):
        image = dest / f"screenshot_frame_{i}.png"
        with Image.open(image) as frame:
            if frame.size != (width, height):
                raise ValueError(f"unexpected extent in {image}")
            rgb = frame.convert("RGB")
            if all(low == high for low, high in rgb.getextrema()):
                raise ValueError(f"uniform frame in {image}")
            hashes[image.name] = hashlib.sha256(rgb.tobytes()).hexdigest()
    if len(set(hashes.values())) != 1:
        raise ValueError("static frame mismatch in offscreen replay")
    return hashes


def capture(width, height, frames, backend, mode, trace, replay):
    project = ROOT / "games/flagship"
    env = dict(os.environ, K_GFX_NATIVE_SWAPCHAIN="1", K_GFX_NATIVE_FAULT="")
    if trace and (mode != "profile" or backend != 3):
        raise ValueError("Nsight batch tracing requires Vulkan profile mode")
    if replay and (mode != "check" or backend != 3 or frames != 3 or env.get("VK_INSTANCE_LAYERS")):
        raise ValueError("color replay requires 3 Vulkan check frames without other explicit layers")
    if replay:
        env.update(VK_INSTANCE_LAYERS="VK_LAYER_LUNARG_gfxreconstruct",
                   GFXRECON_CAPTURE_FILE_TIMESTAMP="false", GFXRECON_CAPTURE_FILE="material.gfxr")
    if mode == "profile" and env.get("VK_INSTANCE_LAYERS"):
        raise ValueError("disable explicit Vulkan layers before profiling")
    base = ROOT / "build/m0"
    base.mkdir(exist_ok=True)
    prefix = "trace" if trace else "color" if replay else mode
    dest = Path(tempfile.mkdtemp(prefix=prefix + "-", dir=base))
    if replay:
        env["GFXRECON_CAPTURE_FILE"] = str(dest / "material.gfxr")
    print(f"Capture directory: {dest}", flush=True)
    log = dest / "frames.log"
    command = [str(BIN), str(width), str(height), str(frames), mode]
    meta = {
        "commit": output("git", "rev-parse", "HEAD"),
        "dirty": bool(output("git", "status", "--porcelain")),
        "platform": platform.platform(),
        "compiler": output(os.environ.get("K", "k"), "--version"),
        "binary_sha256": digest(BIN),
        "lock_sha256": digest(project / "k.lock"),
        "source_sha256": digest(project / "bin/flagship.k"),
        "scene": "flagship/wet-slate", "hidden_window": True,
        "texture_size": [1024, 576], "lighting": "static CPU relief bake",
        "process_peak_rss_bytes": None, "vram_bytes": None,
    }
    if backend == 3:
        if mode == "check":
            revision = next(line.split("\t")[4] for line in (project / "k.lock").read_text().splitlines()
                            if line.startswith("git\tgfx\t"))
            home = Path(os.environ.get("K_HOME", Path.home() / (".k" if os.name == "nt" else ".klang")))
            shaders = home / "pkg/github.com/kense-labs/k-gfx" / revision[:12] / "src/gfx"
            meta["spirv_sha256"] = check_spirv(BIN, shaders)
            meta["glslang"] = output("glslangValidator", "--version").splitlines()[0]
            meta["index_readback"] = True
        meta["vulkan_driver_files"] = env.get("VK_DRIVER_FILES")
        meta["explicit_layers"] = env.get("VK_INSTANCE_LAYERS")
        (dest / "vulkan.txt").write_text(output("vulkaninfo", "--summary") + "\n", encoding="utf-8")
    if trace:
        meta["nsys"] = output("nsys", "--version")
        command = ["nsys", "profile", "--sample=none", "--cpuctxsw=none", "--trace=vulkan",
                   "--vulkan-gpu-workload=batch", "--export=sqlite", "--output=" + str(dest / "gpu"),
                   *command, "--trace"]
    elif platform.system() == "Linux" and Path("/usr/bin/time").is_file():
        command = ["/usr/bin/time", "-f", "%M", "-o", str(dest / "peak_rss_kib"), *command]
    with log.open("wb") as stream:
        subprocess.run(command, env=env, cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT,
                       timeout=1200, check=True)
    lines = log.read_text(encoding="utf-8").splitlines()
    for line in lines:
        if any(tag in line for tag in ("VUID-", "SYNC-HAZARD", "Validation Error", "failed to load layer")):
            raise ValueError(line)
    report = parse(lines, width=width, height=height, frames=frames, backend=backend, mode=mode, trace=trace)
    [setup] = [line for line in lines if line.startswith("KX material ")]
    timing = re.fullmatch(r"KX material generation_ns=(\d+) bake_ns=(\d+)", setup)
    if not timing:
        raise ValueError("invalid material setup timing")
    meta["generation_ns"], meta["bake_ns"] = map(int, timing.groups())
    if (dest / "peak_rss_kib").exists():
        meta["process_peak_rss_bytes"] = int((dest / "peak_rss_kib").read_text()) * 1024
    if replay:
        meta["replay_rgb_sha256"] = replay_color(dest, width, height, frames)
    if trace:
        add_nsys(report, dest / "gpu.sqlite")
    meta["log_sha256"] = digest(log)
    report["run"] = meta
    (dest / "frames.json").write_text(json.dumps(report, indent=2, allow_nan=False) + "\n", encoding="utf-8")
    print(f"{report['backend_name']} {width}x{height}, {frames} frames, wall P99 "
          f"{report['wall_ns']['p99'] / 1e6:.3f} ms (not a display rate)")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ("width", "height", "frames"):
        parser.add_argument("--" + key, type=int, required=True)
    parser.add_argument("--backend", type=int, choices=BACKENDS, required=True)
    parser.add_argument("--mode", choices=("check", "profile"), required=True)
    parser.add_argument("--trace", action="store_true")
    parser.add_argument("--replay", action="store_true")
    try:
        capture(**vars(parser.parse_args()))
    except (ImportError, OSError, ValueError, sqlite3.Error, subprocess.SubprocessError) as error:
        parser.error(str(error))
