"""Convert a local URDF 1.0 collision model to a KX v1 simulation."""
import argparse
from dataclasses import dataclass
import json
import math
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET


# ROS REP 103 -> KX. Forward is -Z, left is -X and up is +Y.
BASIS = ((0, -1, 0), (0, 0, 1), (-1, 0, 0))
ZERO = (0.0, 0.0, 0.0)
IDENTITY = ((1, 0, 0), (0, 1, 0), (0, 0, 1))
PRODUCTS = ((0, 1), (0, 2), (1, 2))
TYPES = {"fixed": "weld", "revolute": "hinge", "prismatic": "slide", "continuous": "spin"}


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def check(tag, attrs="", children=""):
    unexpected = set(tag.attrib) - set(attrs.split())
    require(not unexpected, f"<{tag.tag}> unsupported attributes {sorted(unexpected)}")
    require(not (tag.text or "").strip(), f"<{tag.tag}> unexpected text")
    seen = set()
    for child in tag:
        require(child.tag in children.split(), f"<{tag.tag}> unsupported child <{child.tag}>")
        repeat = tag.tag == "robot" or (tag.tag == "link" and child.tag in ("visual", "collision"))
        require(repeat or child.tag not in seen, f"duplicate <{child.tag}>")
        require(not (child.tail or "").strip(), f"<{tag.tag}> unexpected text")
        seen.add(child.tag)


def required(tag, name):
    child = tag.find(name)
    require(child is not None, f"<{tag.tag}> missing <{name}>")
    return child


def identifier(tag):
    name = tag.get("name", "")
    require(re.fullmatch(r"[a-zA-Z0-9_-]{1,32}", name), f"invalid <{tag.tag}> name {name!r}")
    return name


def number(text, field, lo=-math.inf, hi=math.inf):
    require(text and "_" not in text, f"invalid or missing {field}")
    x = float(text)
    require(math.isfinite(x) and lo <= x <= hi, f"{field} out of range")
    return x


def vector(text, field):
    parts = text.split()
    require(len(parts) == 3, f"{field} requires three components")
    return tuple(number(p, field) for p in parts)


def rotate(matrix, v):
    return tuple(sum(a * b for a, b in zip(row, v)) for row in matrix)


def transpose(m):
    return tuple(zip(*m))


def compose(a, b):
    return transpose(rotate(a, column) for column in transpose(b))


def subtract(a, b):
    return tuple(x - y for x, y in zip(a, b))


def quaternion(m):
    """Choose the largest component to keep 180 degree rotations well conditioned."""
    trace = sum(m[i][i] for i in range(3))
    if trace > 0:
        q = (m[2][1] - m[1][2], m[0][2] - m[2][0], m[1][0] - m[0][1], 1 + trace)
    else:
        i = max(range(3), key=lambda j: m[j][j])
        j, k = (i + 1) % 3, (i + 2) % 3
        q = [0.0] * 4
        q[i] = 1 + 2 * m[i][i] - trace
        q[j], q[k] = m[i][j] + m[j][i], m[i][k] + m[k][i]
        q[3] = m[k][j] - m[j][k]
    length = math.hypot(*q)
    return [x / length for x in q]


def offset(parent, tag):
    """Compose parent * Rz(yaw) * Ry(pitch) * Rx(roll) at zero joint travel."""
    p, rot = parent
    origin = tag.find("origin")
    if origin is None:
        return parent
    check(origin, "xyz rpy")
    xyz = vector(origin.get("xyz", "0 0 0"), "xyz")
    p = tuple(x + y for x, y in zip(p, rotate(rot, xyz)))
    require(all(abs(c) <= 1000 for c in p), "world position exceeds KX bounds")
    rpy = vector(origin.get("rpy", "0 0 0"), "rpy")
    rows = [list(row) for row in rot]
    for axis in (2, 1, 0):
        angle = rpy[axis]
        quarter = round(angle / (math.pi / 2))
        if abs(angle) < 1000 and abs(angle - quarter * math.pi / 2) < 1e-8:
            # Retain the original exact signed permutations for quarter turns.
            c, s = ((1, 0), (0, 1), (-1, 0), (0, -1))[quarter % 4]
        else:
            c, s = math.cos(angle), math.sin(angle)
        j, k = (axis + 1) % 3, (axis + 2) % 3
        for row in rows:
            row[j], row[k] = c * row[j] + s * row[k], c * row[k] - s * row[j]
    return p, tuple(map(tuple, rows))


def warning(reason):
    print("URDF warning:", reason, file=sys.stderr)


def material(tag):
    check(tag, "name", "color texture")
    texture = tag.find("texture")
    if texture is not None:
        check(texture, "filename")
        require(texture.get("filename"), "missing texture filename")
        warning("texture ignored, external files are never loaded")
    color = tag.find("color")
    if color is None:
        return None
    check(color, "rgba")
    values = color.get("rgba", "").split()
    require(len(values) == 4, "rgba requires four components")
    rgba = [number(x, "rgba", 0, 1) for x in values]
    if rgba[3] != 1:
        warning("visual opacity ignored, KX bodies are opaque")
    return [round(x * 255) for x in rgba[:3]]


def palette(robot):
    colors = {}
    # Allow forward references to robot-level or inline named materials.
    roots = robot.findall("material")
    for tag in roots:
        require(tag.get("name") and len(tag), "robot materials require a name and color or texture")
    for tag in roots + robot.findall("link/visual/material"):
        check(tag, "name", "color texture")
        name = tag.get("name")
        if name and len(tag):
            rgb = material(tag)
            require(name not in colors or colors[name] == rgb, f"conflicting material {name!r}")
            colors[name] = rgb
    return colors


def appearance(link, colors):
    """A KX body can display one opaque color on its collision geometry."""
    selected = []
    types = set()
    for visual in link.findall("visual"):
        check(visual, "name", "origin geometry material")
        offset((ZERO, IDENTITY), visual)
        geometry = required(visual, "geometry")
        check(geometry, children="box sphere cylinder mesh")
        require(len(geometry) == 1, "visual needs one geometry")
        primitive = geometry[0]
        types.add(primitive.tag)
        if primitive.tag == "mesh":
            check(primitive, "filename scale")
            require(primitive.get("filename"), "missing mesh filename")
            vector(primitive.get("scale", "1 1 1"), "mesh scale")
        elif primitive.tag == "box":
            check(primitive, "size")
            require(min(vector(primitive.get("size", ""), "visual size")) > 0, "invalid visual size")
        else:
            check(primitive, "radius length" if primitive.tag == "cylinder" else "radius")
            require(number(primitive.get("radius"), "visual radius") > 0, "invalid visual radius")
            if primitive.tag == "cylinder":
                require(number(primitive.get("length"), "visual length") > 0, "invalid visual length")
        tag = visual.find("material")
        if tag is not None:
            name = tag.get("name")
            if name:
                require(name in colors, f"unknown material {name!r}")
                rgb = colors[name]
            else:
                require(len(tag), "empty visual material")
                rgb = material(tag)
            if rgb is not None:
                selected.append(rgb)
    if types:
        warning(f"{identifier(link)}: visual geometry {sorted(types)} and its pose replaced by "
                "collision shapes, no external resources loaded")
    if any(c != selected[0] for c in selected[1:]):
        warning(f"{identifier(link)}: multiple colors, keeping the first RGB")
    return {"rgb": selected[0]} if selected else {}


@dataclass
class Shape:
    center: tuple
    axes: tuple
    geometry: dict
    volume: float
    # Principal moments per kilogram in local KX coordinates.
    moments: tuple


def shape(tag, pose, cylinder_hull):
    check(tag, "name", "origin geometry")
    center, rotation = offset(pose, tag)
    axes = compose(rotation, transpose(BASIS))
    geometry = required(tag, "geometry")
    check(geometry, children="box sphere cylinder")
    require(len(geometry) == 1, "one primitive required per collision")
    primitive = geometry[0]
    if primitive.tag == "box":
        check(primitive, "size")
        local = vector(primitive.get("size", ""), "box size")
        require(all(0.04 <= x <= 200 for x in local), "box size out of range")
        half = [abs(x) / 2 for x in rotate(BASIS, local)]
        x, y, z = (h*h for h in half)
        return Shape(center, axes, {"half": half}, math.prod(local),
                     ((y + z) / 3, (x + z) / 3, (x + y) / 3))
    if primitive.tag == "sphere":
        check(primitive, "radius")
        r = number(primitive.get("radius"), "radius", 0.02, 20)
        return Shape(center, axes, {"radius": r}, (4 * math.pi / 3) * r**3, (0.4 * r*r,) * 3)
    require(cylinder_hull, "cylinder collisions require --cylinder-hull")
    check(primitive, "radius length")
    r = number(primitive.get("radius"), "radius", 0.02, 20)
    h = number(primitive.get("length"), "length", 0.04, 200)
    warning("cylinder collision approximated by a 32-sided convex hull")
    lateral = (3 * r*r + h*h) / 12
    return Shape(center, axes, {"radius": r, "height": h}, math.pi * r*r*h,
                 (lateral, r*r / 2, lateral))


def baked_axes(axes, geometry):
    # Legacy single boxes bake exact axis permutations into their half extents.
    # Only cylinders need to retain which axis points along their length.
    if "height" not in geometry and all(x in (-1, 0, 1) for row in axes for x in row):
        if "half" in geometry:
            geometry = {"half": [abs(x) for x in rotate(axes, geometry["half"])]}
        return IDENTITY, geometry
    return axes, geometry


def relative_shape(part, center, axes):
    inv = transpose(axes)
    # Remove roundoff from composing a rotation with its own transpose.
    local = tuple(tuple(round(x, 14) for x in row) for row in compose(inv, part.axes))
    local, geom = baked_axes(local, part.geometry)
    pos = tuple(round(x, 14) for x in rotate(inv, subtract(part.center, center)))
    require(max(map(abs, pos)) <= 1000, "local shape position exceeds KX bounds")
    out = dict(geom, pos=pos)
    if local != IDENTITY:
        out["quat"] = quaternion(local)
    return out


def valid_tensor(tensor):
    # A physical inertia I is positive definite and its associated second moment
    # (trace(I)/2)E - I must be positive semidefinite (principal minors test).
    def minors(m):
        a, b, c = m[0]
        _, d, e = m[1]
        f = m[2][2]
        return (a, d, f, a*d-b*b, a*f-c*c, d*f-e*e,
                a*d*f + 2*b*c*e - a*e*e - d*c*c - f*b*b)
    scale = max(tensor[i][i] for i in range(3))
    require(1e-9 <= scale <= 1e9 and all(abs(x) <= scale for row in tensor for x in row),
            "invalid inertia scale")
    m = [[x / scale for x in row] for row in tensor]
    t = sum(m[i][i] for i in range(3)) / 2
    second = [[t * IDENTITY[i][j] - m[i][j] for j in range(3)] for i in range(3)]
    principal = minors(m)
    require(min(principal) > 0 and principal[-1] >= 1e-7 and min(minors(second)) >= -1e-12,
            "nonphysical or ill-conditioned inertia")


def mass_properties(link, pose, parts, pos, axes, volume):
    name = identifier(link)
    inertial = required(link, "inertial")
    check(inertial, children="origin mass inertia")
    com, rotation = offset(pose, inertial)
    mass_tag = required(inertial, "mass")
    check(mass_tag, "value")
    mass = number(mass_tag.get("value"), "mass")
    require(mass > 0, "mass must be positive")
    density = mass / volume
    tensor = inertial.find("inertia")
    if tensor is not None:
        check(tensor, "ixx iyy izz ixy ixz iyz")
        xx, yy, zz, xy, xz, yz = [number(tensor.get(key), key)
                                 for key in ("ixx", "iyy", "izz", "ixy", "ixz", "iyz")]
        source = ((xx, xy, xz), (xy, yy, yz), (xz, yz, zz))
        rot = compose(transpose(axes), rotation)
        local = compose(compose(rot, source), transpose(rot))
        valid_tensor(local)
        center = rotate(transpose(axes), subtract(com, pos))
        diag = [local[i][i] for i in range(3)]
        require(max(map(abs, center)) <= 1000, "inertial center out of range")
        if not uniform(parts, pos, axes, density, center, local):
            require(1e-6 <= mass <= 1e6, "inertial mass out of range")
            return dict(dynamic=True, inertial=dict(mass=mass, center=center, diagonal=diag,
                        products=[local[i][j] for i, j in PRODUCTS]))
    else:
        require(math.dist(com, pos) < 1e-8, f"{name} offset center of mass requires inertia")
    require(0.1 <= density <= 10000, f"{name} density out of range")
    return dict(dynamic=True, density=density)


def uniform(parts, pos, axes, density, center, local):
    """Retain density for uniform solids, including parallel-axis contributions."""
    if math.hypot(*center) >= 1e-8 or not 0.1 <= density <= 10000:
        return False
    total = [[0.0] * 3 for _ in range(3)]
    for part in parts:
        if "height" in part.geometry:
            return False  # Preserve explicit tensors even when contact uses a faceted hull.
        rot = compose(transpose(axes), part.axes)
        delta = rotate(transpose(axes), subtract(part.center, pos))
        length2 = sum(x*x for x in delta)
        for i in range(3):
            for j in range(3):
                moment = sum(rot[i][k] * rot[j][k] * part.moments[k] for k in range(3))
                total[i][j] += part.volume * density * (moment + length2 * IDENTITY[i][j] - delta[i]*delta[j])
    return all(math.isclose(local[i][j], total[i][j], rel_tol=1e-5, abs_tol=1e-10)
               for i in range(3) for j in range(3))


def body(link, pose, root, colors, cylinder_hull):
    name = identifier(link)
    check(link, "name", "collision inertial visual")
    collisions = link.findall("collision")
    require(1 <= len(collisions) <= 16, f"{name} needs 1–16 collisions")
    parts = [shape(tag, pose, cylinder_hull) for tag in collisions]
    volume = sum(p.volume for p in parts)
    if len(parts) == 1:
        center = parts[0].center
        axes, geometry = baked_axes(parts[0].axes, parts[0].geometry)
    else:
        center = tuple(sum(p.volume * p.center[i] for p in parts) / volume for i in range(3))
        axes, _ = baked_axes(compose(pose[1], transpose(BASIS)), {})
        geometry = dict(shapes=[relative_shape(p, center, axes) for p in parts])
    result = dict(id=name, pos=center, **geometry, **appearance(link, colors))
    if axes != IDENTITY:
        result["quat"] = quaternion(axes)
    if link.find("inertial") is not None:
        result.update(mass_properties(link, pose, parts, center, axes, volume))
    else:
        require(root, f"non-root link {name} requires an inertial mass")
    return result, parts


def drive(joint, parent, child, pose):
    kind = TYPES[joint.get("type")]
    d = dict(id=identifier(joint), type=kind, a=parent, b=child)
    if kind == "weld":
        return d
    axis = joint.find("axis")
    local = (1, 0, 0)
    if axis is not None:
        check(axis, "xyz")
        local = vector(axis.get("xyz", ""), "axis")
    length = math.hypot(*local)
    require(math.isfinite(length) and length > 1e-12, "invalid joint axis")
    d["anchor"], rot = pose
    d["axis"] = rotate(rot, [v / length for v in local])
    limits = required(joint, "limit")
    check(limits, "effort velocity" if kind == "spin" else "effort velocity lower upper")
    d["effort"] = number(limits.get("effort"), "effort", 0.001, 100000)
    d["rate"] = number(limits.get("velocity"), "velocity", 0.001, 80)
    if kind != "spin":
        bound = math.pi if kind == "hinge" else 100
        d["low"] = number(limits.get("lower", "0"), "lower", -bound, 0)
        d["high"] = number(limits.get("upper", "0"), "upper", 0, bound)
        require(d["low"] < d["high"], "empty joint range")
    return d


def frame(scene, parts):
    # The built-in view looks toward the origin from several metres away.
    # Fit a three-quarter view to the collision bounds of the zero pose.
    lo, hi = [math.inf] * 3, [-math.inf] * 3
    for part in parts:
        g = part.geometry
        if "half" in g:
            half = [sum(abs(x)*h for x, h in zip(row, g["half"])) for row in part.axes]
        elif "height" in g:
            half = [abs(y)*g["height"]/2 + math.hypot(x,z)*g["radius"] for x,y,z in part.axes]
        else:
            half = [g["radius"]] * 3
        for i, x in enumerate(part.center):
            lo[i] = min(lo[i], x - half[i])
            hi[i] = max(hi[i], x + half[i])
    center = [(l + h) / 2 for l, h in zip(lo, hi)]
    span = max(0.25, math.dist(lo, hi))
    eye = [x + span * d for x, d in zip(center, (0.92, 0.45, -0.55))]
    if all(abs(x) <= 1000 for x in eye + center):
        scene.update(eye=eye, look=center)


def convert(text, cylinder_hull=False):
    require("<!DOCTYPE" not in text and "<!ENTITY" not in text and "\0" not in text,
            "DTD and entity declarations are unsupported")
    robot = ET.fromstring(text)
    require(robot.tag == "robot" and robot.get("version", "1.0") == "1.0", "expected URDF 1.0 robot")
    check(robot, "name version", "link joint material")
    colors = palette(robot)
    links, joints = robot.findall("link"), robot.findall("joint")
    require(1 <= len(links) <= 128 and len(joints) <= 64, "link or joint count out of range")
    by_name = {identifier(link): link for link in links}
    require(len(by_name) == len(links), "duplicate link name")
    require(len(set(map(identifier, joints))) == len(joints), "duplicate joint name")
    children = {n: [] for n in by_name}
    attached = set()
    for joint in joints:
        kind = joint.get("type")
        require(kind in TYPES, f"unsupported joint type {kind!r}")
        fields = "origin parent child" if kind == "fixed" else "origin parent child axis limit"
        check(joint, "name type", fields)
        parent, child = required(joint, "parent"), required(joint, "child")
        check(parent, "link")
        check(child, "link")
        a, b = parent.get("link"), child.get("link")
        require(a in by_name and b in by_name and a != b, "invalid joint links")
        require(b not in attached, f"{b} has multiple parents")
        attached.add(b)
        children[a].append((b, joint))
    roots = set(by_name) - attached
    require(len(roots) == 1, "model must have exactly one root link")
    root = roots.pop()
    result = dict(version=1, name=identifier(robot), bodies=[], drives=[])
    queue = [(root, (ZERO, BASIS))]
    shapes = []
    while queue:
        name, pose = queue.pop(0)
        link, parts = body(by_name[name], pose, name == root, colors, cylinder_hull)
        result["bodies"].append(link)
        shapes.extend(parts)
        require(len(shapes) <= 256, "scene exceeds 256 shapes")
        for child, joint in children[name]:
            child_pose = offset(pose, joint)
            result["drives"].append(drive(joint, name, child, child_pose))
            queue.append((child, child_pose))
    require(len(result["bodies"]) == len(links), "disconnected links or joint cycle")
    frame(result, shapes)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("urdf", type=Path)
    parser.add_argument("-o", "--output", type=Path, help="Write a new JSON file instead of stdout")
    parser.add_argument("--cylinder-hull", action="store_true",
                        help="Approximate cylinder collisions with 32-sided convex hulls")
    args = parser.parse_args()
    try:
        with args.urdf.open("rb") as source:
            data = source.read(1024 * 1024 + 1)
        require(len(data) <= 1024 * 1024, "URDF exceeds 1 MiB")
        scene = convert(data.decode("utf-8-sig"), args.cylinder_hull)
        payload = json.dumps(scene, indent=2, allow_nan=False) + "\n"
        require(len(payload) <= 262144, "model exceeds 256 KiB")
        if args.output:
            with args.output.open("x", encoding="utf-8") as out:
                out.write(payload)
        else:
            sys.stdout.write(payload)
    except (ValueError, ET.ParseError, OSError) as exc:
        parser.exit(2, f"URDF import failed: {exc}\n")


if __name__ == "__main__":
    main()
