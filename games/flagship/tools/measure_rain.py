"""Exercise the actual flagship renderer. Keep diagnostics and frame timing separate."""

import argparse
import hashlib
import json
import math
import os
import platform
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
BASE = ROOT / "build/rain"
BIN = BASE / ("kx-rain.exe" if os.name == "nt" else "kx-rain")
PACK = BASE / "scene"
START = re.compile(
    r"kx_wet_begin driver=(\w+) width=(\d+) height=(\d+) triangles=(\d+) lights=(\d+)"
)
FRAME = re.compile(r"kx_wet_frame index=(\d+) elapsed_us=(\d+)")
END = re.compile(r"kx_wet_end frames=(\d+)")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def parse(log, width, height, count, scene):
    if re.search(r"VUID-|SYNC-HAZARD|Validation Error|failed to load layer|gfx misuse", log, re.I):
        raise ValueError("driver or validation error")
    lines = [line for line in log.splitlines() if line.startswith("kx_wet_")]
    if len(lines) != count + 2:
        raise ValueError("wrong number of records")
    header, end = START.fullmatch(lines[0]), END.fullmatch(lines[-1])
    if not header or list(map(int, header.groups()[1:])) != [
        width,
        height,
        scene["triangles"],
        scene["lights"],
    ]:
        raise ValueError("scene or target mismatch")
    if not end or int(end[1]) != count:
        raise ValueError("incomplete render")
    driver = header[1].lower()
    if platform.system() == "Linux" and driver != "vulkan":
        raise ValueError(f"unexpected Linux driver {driver}")
    times = []
    for i, line in enumerate(lines[1:-1]):
        row = FRAME.fullmatch(line)
        if not row or int(row[1]) != i or int(row[2]) <= 0:
            raise ValueError(f"invalid or missing frame {i}")
        times.append(int(row[2]))
    return driver, times


def summarize(times):
    ordered = sorted(times)
    return dict(
        count=len(times),
        first_us=times[0],
        max_us=max(times),
        **{f"p{p}_us": ordered[math.ceil(p * len(times) / 100) - 1] for p in (50, 95, 99)},
    )


def budget_summary(times, budget_us=8333):
    stats = summarize(times)
    over = sum(1 for t in times if t > budget_us)
    return dict(
        budget_us=budget_us,
        over_budget_frames=over,
        p99_within_budget=stats["p99_us"] <= budget_us,
    )


def camera(index):
    # Independent double precision reference for the game's 30 Hz dolly.
    t = index / 30
    return (
        -0.28 + 0.26 * math.sin(t * 0.49),
        1.19 + 0.042 * math.sin(t * 0.82),
        2.85 * (1 - math.cos(t * 0.36)),
    )


def motion_error(aux, index):
    import numpy as np

    # Compare against reprojection in pixels. Evaluate a grid, excluding
    # disocclusions. The GPU packs both the depth and motion as half floats.
    h, w, _ = aux.shape
    y, x = np.mgrid[0:h:5, 0:w:5]
    d = aux[::5, ::5].astype(np.float64)
    dx, dy, dz = (a - b for a, b in zip(camera(index), camera(index - 1)))
    z = d[:, :, 0]
    prev = z + dz
    focal = h * 1.76 / 2
    expected_x = ((x + 0.5 - w * 0.5) * dz - focal * dx) / prev
    expected_y = ((y + 0.5 - h * 0.5175) * dz + focal * dy) / prev
    err = np.hypot(d[:, :, 1] * w - expected_x, d[:, :, 2] * h - expected_y)
    valid = (z < 99) & (prev > 0.06)
    if not valid.any() or not np.isfinite(err[valid]).all():
        raise ValueError("no finite motion samples")
    return float(np.percentile(err[valid], 99))


def quality(dest, w, h):
    import numpy as np
    from PIL import Image

    def pixels(name):
        with Image.open(dest / name) as image:
            if image.size != (w, h):
                raise ValueError(f"bad dimensions in {name}")
            return np.array(image.convert("RGB"))

    def raw(name):
        data = np.memmap(dest / name, mode="r", dtype="<f2")
        if data.size != w * h * 4 or not np.isfinite(data).all():
            raise ValueError(f"invalid diagnostic attachment {name}")
        return data.reshape(h, w, 4)

    wet = pixels("wet-1.png")
    if not np.array_equal(wet, pixels("repeat-0.png")):
        raise ValueError("same camera and time did not reproduce the same pixels")
    if np.array_equal(wet, pixels("wet-0.png")):
        raise ValueError("camera sequence is frozen")
    # Include the central, lower third of the road, clear of the storefronts.
    roi = np.s_[h * 2 // 3 :, w * 3 // 8 : w * 5 // 8]
    diff = np.abs(wet[roi].astype(float) - pixels("dry-0.png")[roi])
    if diff.max() == 0:
        raise ValueError("wet and dry pavement are identical")
    aux = raw("wet-depth-motion.rgba16f")
    hdr = raw("wet-hdr.rgba16f")
    depth = aux[:, :, 0]
    if not (0 < depth.min() < depth.max() <= 120 and hdr[:, :, :3].max() > 1):
        raise ValueError("expected visible depth variation and unclipped linear highlights")
    if not np.allclose(depth, hdr[:, :, 3], rtol=0.002, atol=0.001):
        raise ValueError("linear depth disagrees with source")
    err = motion_error(aux, 69)
    # This is a numerical consistency check, not an image quality target.
    if err > 0.2:
        raise ValueError(f"motion reprojection error {err} px")
    return dict(
        frame=69,
        repeat_rgb_equal=True,
        wet_dry_road_mean_abs_rgb8=float(diff.mean()),
        min_depth_m=float(depth.min()),
        max_linear_rgb=float(hdr[:, :, :3].max()),
        motion_error_p99_px=err,
        hero_sha256=digest(dest / "hero-0.png"),
    )


def compare_sampling(dest, w, h):
    """Measure error against 2x per axis with the same renderer, in linear RGB."""
    import numpy as np
    from PIL import Image

    with Image.open(dest / "native-0.png") as native, Image.open(dest / "dense-0.png") as dense:
        if native.size != (w, h) or dense.size != (w * 2, h * 2):
            raise ValueError("unexpected sampling reference dimensions")
        # Invert the shader's 1/2.2 display gamma before averaging. Keep the
        # two original render outputs unchanged. Reduce in bounded strips.
        lut = (np.arange(256, dtype=np.float32) / 255.0) ** 2.2
        a = np.asarray(native)[:, :, :3]
        b = np.asarray(dense)[:, :, :3]
        errors = np.empty((h, w), dtype=np.float32)
        for y in range(0, h, 64):
            hi = lut[b[y * 2 : (y + 64) * 2]]
            target = hi.reshape(-1, 2, w, 2, 3).mean(axis=(1, 3))
            errors[y : y + 64] = np.mean((lut[a[y : y + 64]] - target) ** 2, axis=2)
    if not errors.mean() > 0:
        raise ValueError("degenerate sampling comparison")
    return {
        "method": "same shader at 2x each axis averaged in display-linear RGB",
        "dense_extent": [w * 2, h * 2],
        "psnr_db": -10 * math.log10(float(errors.mean())),
        "rmse": float(np.sqrt(errors.mean())),
        "overhead_rmse": float(np.sqrt(errors[: h // 3].mean())),
        "road_rmse": float(np.sqrt(errors[2 * h // 3 :, w * 3 // 8 : 5 * w // 8].mean())),
        "native_sha256": digest(dest / "native-0.png"),
        "dense_sha256": digest(dest / "dense-0.png"),
    }


def encode(dest, width, height, count):
    from PIL import Image

    exe = shutil.which("ffmpeg")
    if not exe:
        import imageio_ffmpeg

        exe = imageio_ffmpeg.get_ffmpeg_exe()
    with tempfile.TemporaryDirectory(dir=dest) as work:
        folder = Path(work)
        driver, _ = run(folder, "rain-", "record", count, 0, 100, width, height)
        shutil.copyfile(folder / "rain.log", dest / "render.log")
        for i in range(count):
            with Image.open(folder / f"rain-{i}.png") as im:
                if im.size != (width, height):
                    raise ValueError("unexpected frame size")
        subprocess.run(
            [
                exe,
                "-v",
                "error",
                "-framerate",
                "30",
                "-i",
                str(folder / "rain-%d.png"),
                "-frames:v",
                str(count),
                "-c:v",
                "libx264",
                "-crf",
                "15",
                "-pix_fmt",
                "yuv420p",
                "-movflags",
                "+faststart",
                "-threads",
                "8",
                "-preset",
                "fast",
                "-an",
                str(dest / "KX-Rain.mp4"),
            ],
            check=True,
            timeout=1200,
        )
    return driver


def run(dest, prefix, mode, frames, start, wet, w, h):
    env = dict(os.environ, K_GFX_NATIVE_SWAPCHAIN="0")
    log = dest / (prefix.rstrip("-") + ".log")
    with log.open("wb") as stream:
        subprocess.run(
            [BIN, str(w), str(h), str(frames), mode, str(start), str(wet), PACK, dest / prefix],
            cwd=ROOT,
            env=env,
            stdout=stream,
            stderr=subprocess.STDOUT,
            check=True,
            timeout=1200,
        )
    return parse(log.read_text(), w, h, frames, json.loads((PACK / "scene.json").read_text()))


def measure(mode, width, height, frames):
    if not (128 <= width <= 8192 and 128 <= height <= 8192 and 1 <= frames <= 100000):
        raise ValueError("invalid extent or sample count")
    if mode == "profile" and os.getenv("VK_INSTANCE_LAYERS"):
        raise ValueError("disable explicit layers for timing")
    if mode == "reference" and max(width, height) > 4096:
        raise ValueError("2x reference exceeds the 8192 limit")
    scene = json.loads((PACK / "scene.json").read_text())
    for name in ("lights.bin", "triangles.bin", "glyphs.bin"):
        if digest(PACK / name) != scene["sha256"][name]:
            raise ValueError(f"stale asset {name}")
    dest = Path(tempfile.mkdtemp(prefix=mode + "-", dir=BASE))
    print("Capture directory", dest, flush=True)
    report = dict(
        mode=mode,
        width=width,
        height=height,
        scene=scene,
        platform=platform.platform(),
        executable_sha256=digest(BIN),
        lock_sha256=digest(ROOT / "games/flagship/k.lock"),
        main_extent=[width, height],
        reflection_extent=[width // 2, height // 2],
        validation_layers=os.getenv("VK_INSTANCE_LAYERS"),
        vulkan_driver_files=os.getenv("VK_DRIVER_FILES"),
        present_hz=None,
        gpu_ns=None,
        fps_acceptance=None,
    )
    if mode == "reference":
        report["driver"], _ = run(dest, "native-", "record", 1, 0, 100, width, height)
        run(dest, "dense-", "record", 1, 0, 100, width * 2, height * 2)
        report["quality"] = compare_sampling(dest, width, height)
    elif mode == "check":
        report["driver"], _ = run(dest, "hero-", "record", 1, 0, 100, width, height)
        run(dest, "wet-", "check", 2, 68, 100, width, height)
        run(dest, "repeat-", "record", 1, 69, 100, width, height)
        run(dest, "dry-", "record", 1, 69, 0, width, height)
        report["quality"] = quality(dest, width, height)
    elif mode == "profile":
        report["driver"], times = run(dest, "timed-", "profile", frames, 0, 100, width, height)
        report["timing"] = (
            "CPU wall around six passes through GPU fence, no readback or presentation"
        )
        report["wall"] = summarize(times)
        report["elapsed_us"] = times
    else:
        report["driver"] = encode(dest, width, height, frames)
        report.update(frames=frames, playback_hz=30, video_sha256=digest(dest / "KX-Rain.mp4"))
    (dest / "report.json").write_text(json.dumps(report, indent=2, allow_nan=False) + "\n")
    print(report.get("quality", report.get("wall", "ok video")))


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("mode", choices=("check", "profile", "video", "reference"))
    cli.add_argument("--width", type=int, required=True)
    cli.add_argument("--height", type=int, required=True)
    cli.add_argument("--frames", type=int, default=240)
    try:
        measure(**vars(cli.parse_args()))
    except (OSError, ValueError, ImportError, subprocess.SubprocessError) as error:
        cli.error(str(error))
