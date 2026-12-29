"""Compare KX managed box-view captures, preserving every frame, face and channel."""
import argparse
import hashlib
import json
import math
from pathlib import Path
import struct
import sys
import zlib

DRIVERS = {b"M": "metal", b"D": "direct3d12", b"V": "vulkan"}
MRT = ("albedo_metal", "normal_roughness", "velocity_extra", "direct")
HISTORY = ("gi", "reflection", "resolved_hdr")
# Scale only the grayscale error PNG. Metrics use unmodified source units.
FORMATS = {"screen": ("4B", 8), "depth": ("f", 2**27), "probe": ("4e", 4096)}
FORMATS.update({name: ("4e", 1024) for name in MRT + HISTORY})
FORMATS.update(probe_mip2=("4e", 4096), irradiance=("4e", 4096))


def layout(version):
    for frame in range(12):
        for kind in ("screen", "depth"):
            yield frame, kind, None, 320, 180
        if version >= 3 or (version == 2 and frame in (0, 6)):
            for kind in MRT:
                yield frame, kind, None, 320, 180
        if version >= 3:
            for kind in HISTORY:
                yield frame, kind, None, 320, 180
        if frame in (0, 7, 10):
            for face in range(6):
                yield frame, "probe", face, 256, 256
            if version >= 4:
                for face in range(6):
                    yield frame, "probe_mip2", face, 64, 64
                    yield frame, "irradiance", face, 32, 32


def capture(path):
    with path.open("rb") as f:
        header = f.read(8)
        if header[:7] not in (b"KXVIEW1", b"KXVIEW2", b"KXVIEW3", b"KXVIEW4") or header[7:] not in DRIVERS:
            raise ValueError(f"unknown capture header in {path}")
        version = int(header[6:7])
        size = sum(w * h * struct.calcsize("<" + FORMATS[k][0])
                   for _, k, _, w, h in layout(version))
        raw = f.read(size + 1)
        if len(raw) != size:
            raise ValueError(f"truncated capture or trailing data in {path}")
    return version, DRIVERS[header[7:]], hashlib.sha256(header + raw).hexdigest(), raw


def png(path, width, height, pixels):
    def chunk(kind, data):
        return (struct.pack(">I", len(data)) + kind + data +
                struct.pack(">I", zlib.crc32(kind + data)))
    header = struct.pack(">2I5B", width, height, 8, 0, 0, 0, 0)
    rows = b"".join(b"\0" + pixels[i:i + width] for i in range(0, len(pixels), width))
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) +
                     chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def measure(kind, width, height, left, right, dest, histogram=None, *, frame=None, face=None):
    fmt, gain = FORMATS[kind]
    pixel = struct.Struct("<" + fmt)
    size = pixel.size * width * height
    if width <= 0 or height <= 0 or len(left) != size or len(right) != size:
        raise ValueError(f"invalid {kind} plane size")
    peak, where = -1, None
    errors = bytearray(width * height)
    different = 0
    total = squared = 0.0
    color = kind in ("screen", "probe", "probe_mip2", "irradiance")
    channels = 3 if color else (1 if kind == "depth" else 4)
    different_by_channel = [0] * channels
    storage_only = 0
    identical_bytes = left == right
    word = "I" if pixel.size == 4 else "Q"
    raw_left, raw_right = memoryview(left).cast(word), memoryview(right).cast(word)
    # In clear weather the -Y face is entirely below the horizon blend.
    ground = kind == "probe" and frame in (7, 10) and face == 3
    if ground:
        # Stored RGBA16F ground for (0.24, 0.21, 0.16, 1), truncated on write.
        expected = struct.pack("<4e", 0.239990234375, 0.2099609375, 0.159912109375, 1) * (width * height)
        if left != expected or right != expected:
            raise ValueError("unexpected clear-weather ground face")
    first = [None, None]
    varied = [False, False]
    for i, (a, b) in enumerate(zip(pixel.iter_unpack(left), pixel.iter_unpack(right))):
        for side, values in enumerate((a, b)):
            if not all(map(math.isfinite, values)):
                raise ValueError(f"nonfinite {kind} at pixel {i}")
            if color and values[3] != (255 if kind == "screen" else 1):
                raise ValueError(f"unexpected alpha in {kind} at pixel {i}")
            if kind == "depth" and not 0 <= values[0] <= 1:
                raise ValueError(f"invalid depth at pixel {i}")
            if i == 0:
                first[side] = values
            elif values != first[side]:
                varied[side] = True
        error = 0
        for c in range(channels):
            delta = abs(a[c] - b[c])
            if histogram is not None:
                histogram[delta] += 1
            if delta:
                different_by_channel[c] += 1
            total += delta
            squared += delta * delta
            if delta > peak:
                peak = delta
                where = dict(x=i % width, y=i // width, channel=c, left=a[c], right=b[c])
            error = max(error, delta)
        if error:
            different += 1
        elif kind != "screen" and not identical_bytes:
            # Signed zero compares equal numerically but still changes storage.
            storage_only += raw_left[i] != raw_right[i]
        errors[i] = min(255, round(gain * error))
    if kind in ("screen", "depth", "probe", "irradiance") and not ground and not all(varied):
        raise ValueError(f"constant {kind} plane")
    png(dest, width, height, errors)
    count = width * height * channels
    return dict(pixels=width * height, channels=channels, different=different, maximum=peak,
                maximum_at=where, mae=total / count, rmse=math.sqrt(squared / count),
                identical_bytes=identical_bytes, difference=dest.name, png_gain=gain,
                different_by_channel=different_by_channel, storage_only=storage_only)


def samples_at(a, b, offset, kind, x, y, width):
    pixel = struct.Struct("<" + FORMATS[kind][0])
    start = offset + (y * width + x) * pixel.size
    left, right = (pixel.unpack_from(data, start) for data in (a, b))
    return dict(left=left, right=right, absolute=tuple(abs(u-v) for u, v in zip(left, right)))


def screen_overlap(a, b, screen, hdr, count):
    """Compare stored pixels at the same location. Neighbouring taps can still differ."""
    # Read the packed words only for equality, independent of host byte order.
    def words(data, pos, code):
        size = struct.calcsize(code) * count
        return memoryview(data)[pos:pos + size].cast(code)

    screen_a, screen_b = words(a, screen, "I"), words(b, screen, "I")
    hdr_a, hdr_b = words(a, hdr, "Q"), words(b, hdr, "Q")
    same_hdr = screen_diff = 0
    for i in range(count):
        if hdr_a[i] == hdr_b[i]:
            same_hdr += 1
            screen_diff += screen_a[i] != screen_b[i]
    return dict(identical_hdr=same_hdr, different_screen_with_identical_hdr=screen_diff)


def compare(left, right, output):
    version, first, digest_a, a = capture(left)
    other, second, digest_b, b = capture(right)
    if version != other or first == second:
        raise ValueError("requires different drivers and the same capture version")
    output.mkdir(parents=True, exist_ok=False)
    offset = 0
    planes = []
    peaks = []
    histogram = [0] * 256
    for frame, kind, face, width, height in layout(version):
        end = offset + width * height * struct.calcsize("<" + FORMATS[kind][0])
        label = f"{frame:02}-{kind}" + ("" if face is None else f"-{face}")
        data = measure(kind, width, height, a[offset:end], b[offset:end],
                       output / (label + ".png"), histogram if kind == "screen" else None,
                       frame=frame, face=face)
        planes.append(dict(frame=frame, kind=kind, face=face, width=width, height=height, **data))
        if version >= 3 and face is None:
            # Preserve matching coordinates across stages. The screen peak may
            # differ from the maximum of any individual source attachment.
            if kind == "screen":
                screen_offset = offset
                where = data["maximum_at"]
                peaks.append(dict(frame=frame, x=where["x"], y=where["y"],
                                  channel=where["channel"], values={}))
            if kind == "resolved_hdr":
                planes[-1]["screen_overlap"] = screen_overlap(a, b, screen_offset, offset, width * height)
            peak = peaks[-1]
            peak["values"][kind] = samples_at(a, b, offset, kind, peak["x"], peak["y"], width)
        offset = end
    summary = {}
    for kind in sorted({p["kind"] for p in planes}):
        items = [p for p in planes if p["kind"] == kind]
        worst = max(items, key=lambda p: p["maximum"])
        summary[kind] = dict(
            pixels=sum(p["pixels"] for p in items), different=sum(p["different"] for p in items),
            different_by_channel=[sum(col) for col in zip(*(p["different_by_channel"] for p in items))],
            storage_only=sum(p["storage_only"] for p in items),
            mae=sum(p["mae"] for p in items) / len(items),
            rmse=math.sqrt(sum(p["rmse"] ** 2 for p in items) / len(items)),
            maximum=worst["maximum"], maximum_at=dict(
                frame=worst["frame"], face=worst["face"], **worst["maximum_at"]))
        if kind == "resolved_hdr":
            summary[kind]["screen_overlap"] = {
                key: sum(p["screen_overlap"][key] for p in items) for key in items[0]["screen_overlap"]}
    remaining = sum(histogram) * 99 // 100
    for value, count in enumerate(histogram):
        remaining -= count
        if remaining < 0:
            summary["screen"]["rgb_abs_p99"] = value
            break
    summary["screen"]["rgb_abs_histogram"] = histogram
    identical = a == b
    report = dict(schema="kx.managed.box_views.v1", capture_version=version, hardware_evidence=False,
                  drivers=[first, second], sha256=[digest_a, digest_b], identical_bytes=identical,
                  summary=summary, planes=planes)
    if version >= 3:
        report["screen_peaks"] = peaks
    (output / "report.json").write_text(json.dumps(report, allow_nan=False, indent=2) + "\n",
                                        encoding="utf-8")
    return identical


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("left", type=Path)
    parser.add_argument("right", type=Path)
    parser.add_argument("--out", type=Path, required=True, help="New directory for report and error maps")
    args = parser.parse_args()
    try:
        equal = compare(args.left, args.right, args.out)
    except (OSError, ValueError, struct.error) as exc:
        parser.error(str(exc))
    print("Identical" if equal else "Different", args.out / "report.json")
    sys.exit(0 if equal else 1)
