"""Compare the complete managed RGBA8 material arrays from two KX devices."""
import argparse
from collections import Counter
import hashlib
import json
import operator
from pathlib import Path
import sys

from compare_box_views import DRIVERS


def layout():
    for layer in range(24):
        for level in range(11):
            yield layer, level, 1024 >> level


def driver(stream):
    header = stream.read(8)
    if header[:7] != b"KXMATS1" or header[7:] not in DRIVERS:
        raise ValueError("invalid material header")
    return DRIVERS[header[7:]]


def plane(stream, layer, level, edge):
    size = edge * edge * 4
    rgba = stream.read(size)
    if len(rgba) != size:
        raise ValueError(f"short layer {layer} mip {level}")
    if not level and rgba == rgba[:4] * (size // 4):
        raise ValueError(f"constant base layer {layer}")
    if layer % 3 == 1:
        # All eight tangent normal generators normalize (dx, dy, 1) and
        # emit opaque alpha. These bounds also hold for averaged mip texels.
        if rgba[3::4].count(255) != size // 4 or min(rgba[2::4]) < 128:
            raise ValueError(f"invalid tangent normal layer {layer} mip {level}")
    return rgba


def measure(a, b):
    if a == b:
        return dict(different_pixels=0, different_channels=0, maximum=0, absolute_sum=0)
    hist = Counter(map(abs, map(operator.sub, a, b)))
    pixels = sum(map(operator.ne, memoryview(a).cast("I"), memoryview(b).cast("I")))
    return dict(different_pixels=pixels, different_channels=len(a) - hist[0],
                maximum=max(hist), absolute_sum=sum(k * n for k, n in hist.items()))


# Independent oracle for each of the 240 reductions. All quarter increments
# are exact in binary64 and Python rounds half-way cases to the even integer.
ROUNDED = bytes(round(total / 4) for total in range(1021))


def mip_errors(parent, child, edge):
    width = edge * 8
    errors = 0
    for y in range(edge):
        row = y * 2 * width
        top = parent[row:row + width]
        bottom = parent[row + width:row + width * 2]
        start = y * edge * 4
        for c in range(4):
            codes = zip(top[c::8], top[c+4::8], bottom[c::8], bottom[c+4::8],
                        child[start+c:start+edge*4:4])
            errors += sum(ROUNDED[a+b+d+e] != actual for a, b, d, e, actual in codes)
    return errors


def compare(left, right):
    backends = [driver(left), driver(right)]
    if backends[0] == backends[1]:
        raise ValueError("expected different backends")
    planes = []
    previous = None
    for layer, mip, edge in layout():
        a = plane(left, layer, mip, edge)
        b = plane(right, layer, mip, edge)
        errors = [mip_errors(p, q, edge) for p, q in zip(previous, (a, b))] if mip else [0, 0]
        previous = (a, b)
        planes.append(dict(layer=layer, mip=mip, edge=edge, mip_mismatch_channels=errors,
                           sha256=[hashlib.sha256(t).hexdigest() for t in (a, b)],
                           **measure(a, b)))
    if left.read(1) or right.read(1):
        raise ValueError("trailing material bytes")
    return dict(schema="kx.materials.v1", backends=backends, planes=planes,
                mip_mismatch_channels=[sum(p["mip_mismatch_channels"][i] for p in planes) for i in range(2)],
                pixels=sum(p["edge"] ** 2 for p in planes),
                different_pixels=sum(p["different_pixels"] for p in planes),
                maximum=max(p["maximum"] for p in planes))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("left", type=Path)
    parser.add_argument("right", type=Path)
    parser.add_argument("--out", type=Path, required=True, help="New JSON report")
    args = parser.parse_args()
    try:
        with args.left.open("rb") as left, args.right.open("rb") as right:
            report = compare(left, right)
        with args.out.open("x", encoding="utf-8") as out:
            json.dump(report, out, indent=2)
            out.write("\n")
    except (OSError, ValueError) as exc:
        parser.error(str(exc))
    print(f'{report["different_pixels"]} of {report["pixels"]} pixels differ, maximum {report["maximum"]}')
    print("Mismatched mip channels", dict(zip(report["backends"], report["mip_mismatch_channels"])))
    return int(not matches(report))


def matches(report):
    return report["different_pixels"] == 0 and not any(report["mip_mismatch_channels"])


if __name__ == "__main__":
    sys.exit(main())
