"""Check the offline scene CLI, optionally rendering the edited scene with Breach."""

import base64
import json
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile

ASSETS = Path(__file__).resolve().parents[3] / "engine/tests/assets"


def make_glb():
    # Exercise a real GLB BIN chunk using the same embedded two-material scene.
    model = json.loads((ASSETS / "two_materials.gltf").read_text())
    payload = base64.b64decode(model["buffers"][0].pop("uri").split(",")[1])
    payload += b"\0" * (-len(payload) % 4)
    data = json.dumps(model).encode()
    data += b" " * (-len(data) % 4)
    return (struct.pack("<4sII", b"glTF", 2, 28 + len(data) + len(payload)) +
            struct.pack("<I4s", len(data), b"JSON") + data +
            struct.pack("<I4s", len(payload), b"BIN\0") + payload)


def visuals(call, folder, breach):
    base = folder / "base.kxscene"
    base.write_text("KXSCENE 2 1 2 0 200\nC 0 4 10 -1.5708 -0.13\nV -14 0.2 13 0\nE 0 42 0.42 1\n"
                    "B 26 0 4 0 0.5 0.5 0.5 1 1 0 255 255 255 255\n"
                    "B 12 10 1 0 1 1 1 2 0 0 255 255 255 255\n")
    models = folder / "models"
    models.mkdir()
    (models / "arm.gltf").write_bytes((ASSETS / "inspection_arm.gltf").read_bytes())
    (models / "cube.glb").write_bytes(make_glb())
    bound = folder / "bound.kxscene"
    out = call("edit", base, bound, "--uid", 26, "--scale", 1.25, "--asset", "models/arm.gltf")
    visual = dict(uid="26", scale=1.25, file="models/arm.gltf", offset=[0, 0, 0])
    assert "visual" not in out["before"] and out["after"]["visual"] == visual
    assert out["before"]["target"] == out["after"]["target"]
    assert bound.read_text().startswith("KXSCENE 3 ")
    lines = bound.read_text().splitlines()
    lines[-2:] = reversed(lines[-2:])
    bound.write_text("\n".join(lines) + "\n")
    listing = call("list", bound, "--uid", 26)
    assert listing["scene"]["visual"] == visual and listing["objects"][0]["uid"] == "26"
    moved = folder / "moved.kxscene"
    assert call("edit", bound, moved, "--weather", "storm")["after"]["visual"] == visual
    scaled = folder / "scaled.kxscene"
    adjusted = call("edit", moved, scaled, "--uid", 26, "--scale", 1.75, "--offset", 0.1, -0.5, 0)
    assert adjusted["after"]["visual"] == dict(visual, scale=1.75, offset=[0.1, -0.5, 0])
    binary = folder / "binary.kxscene"
    altered = call("edit", scaled, binary, "--uid", 26, "--asset", "models/cube.glb")
    assert altered["after"]["visual"] == dict(visual, file="models/cube.glb", scale=1.75, offset=[0.1, -0.5, 0])
    cleared = folder / "removed.kxscene"
    result = call("edit", binary, cleared, "--uid", 26, "--asset", "none")
    assert "visual" not in result["after"] and cleared.read_text().startswith("KXSCENE 2 ")
    reject = folder / "blocked.kxscene"
    for name in ("../cube.glb", "/outside.glb", "foo/../cube.glb", "a\\b.glb", "./a.glb",
                 "C:/folder/a.glb", "https://example.com/a.glb", "a.bin", "a//b.glb"):
        call("edit", base, reject, "--uid", 26, "--asset", name, error="invalid_asset_path")
    for value in ("nan", "0", "-1", "1001"):
        call("edit", bound, reject, "--uid", 26, "--scale", value, error="invalid_asset_scale")
    call("edit", bound, reject, "--uid", 12, "--scale", 1, error="unbound_uid")
    call("edit", bound, reject, "--uid", 26, "--offset", 0, 1001, 0, error="invalid_asset_offset")
    call("edit", bound, reject, "--uid", 26, "--offset", 0, 0, error="invalid_asset_offset")
    dependency_error = "asset_missing_or_invalid_at_destination"
    elsewhere = folder / "elsewhere"
    elsewhere.mkdir()
    call("edit", bound, elsewhere / "new.kxscene", "--seed", 6, error=dependency_error)
    external = json.loads((models / "arm.gltf").read_text())
    external["buffers"][0]["uri"] = "other.bin"
    (models / "external.gltf").write_text(json.dumps(external))
    (elsewhere / "link.glb").symlink_to(models / "cube.glb")
    (elsewhere / "outside").symlink_to(models, target_is_directory=True)
    for path in ("link.glb", "outside/cube.glb"):
        call("edit", base, elsewhere / "ref.kxscene", "--uid", 26, "--asset", path, error=dependency_error)
    for path in ("missing.gltf", "models/external.gltf"):
        call("edit", base, reject, "--uid", 26, "--asset", path, error=dependency_error)
    assert not reject.exists() and not (elsewhere / "ref.kxscene").exists()
    invalid = folder / "invalid_visual.kxscene"
    record = "A 26 1.25 models/arm.gltf"
    assert record in bound.read_text()
    for bad in ("", record + "\n" + record, "A 27 1 cube.glb", "A 26 -2 cube.glb", "A 26 1 ../x.glb"):
        invalid.write_text(bound.read_text().replace(record, bad))
        call("list", invalid, error="invalid_scene")
    print("ok scene visuals: v2/v3, reordered IDs, glTF/GLB, scale, detach, directory and symlink checks")
    # Bind a second UID without changing the first, even after reordering B records.
    pair = folder / "pair.kxscene"
    dual = call("edit", bound, pair, "--uid", 12, "--asset", "models/cube.glb", "--scale", 1.4,
                "--offset", -0.25, 0.5, 0, "--position", 3, 2, 0)
    second = dict(uid="12", file="models/cube.glb", scale=1.4, offset=[-0.25, 0.5, 0])
    assert dual["before"]["visual"] == visual and dual["after"]["visuals"] == [visual, second]
    assert pair.read_text().startswith("KXSCENE 4 1 2 0 200 2\n")
    assert call("list", pair)["scene"]["visuals"] == [visual, second]
    tuned = folder / "tuned.kxscene"
    result = call("edit", pair, tuned, "--uid", 12, "--scale", 2.1)
    assert result["after"]["visuals"] == [visual, dict(second, scale=2.1)]
    for uid, survivor in ((12, visual), (26, second)):
        single = folder / f"keep-{survivor['uid']}.kxscene"
        one = call("edit", pair, single, "--uid", uid, "--asset", "none")
        assert one["after"]["visual"] == survivor and single.read_text().startswith("KXSCENE 3 ")
        assert "visuals" not in one["after"]
    for old, new in (("200 2\n", "200 3\n"), ("200 2\n", "200 17\n"), ("A 12 ", "A 26 "),
                     ("A 12 ", "A 80 "), ("A 12 ", "#A 12 "), ("A 12 1.4", "A 12 0")):
        invalid.write_text(pair.read_text().replace(old, new))
        call("list", invalid, error="invalid_scene")
    (elsewhere / "models").mkdir()
    (elsewhere / "models/arm.gltf").write_bytes((models / "arm.gltf").read_bytes())
    call("edit", pair, elsewhere / "missing.kxscene", "--weather", "storm", error=dependency_error)
    assert not (elsewhere / "missing.kxscene").exists()
    (elsewhere / "models/cube.glb").write_bytes(make_glb())
    transferred = call("edit", pair, elsewhere / "copied.kxscene", "--weather", "storm")
    assert transferred["after"]["visuals"] == [visual, second]
    previous = folder / "watchtower.kxscene"
    hosts = [o for o in call("list", previous)["objects"] if o["material"] != "ground"]
    for count, host in enumerate(hosts[:16], 1):
        path = folder / f"bound-{count}.kxscene"
        call("edit", previous, path, "--uid", host["uid"], "--asset", "models/cube.glb")
        previous = path
    assert len(call("list", previous)["scene"]["visuals"]) == 16
    call("edit", previous, reject, "--uid", hosts[16]["uid"], "--asset", "models/cube.glb",
         error="too_many_visuals")
    assert not reject.exists()
    print("ok scene v4: 16 UIDs, independent edit, downgrade, duplicate and count rejection, cross-directory assets")
    if not breach:
        return
    invalid = elsewhere / "outside.kxscene"
    invalid.write_text(bound.read_text().replace("models/arm.gltf", "outside/cube.glb"))
    assert "scene visual" in invoke(breach, "--scene", invalid, "--smoke", expected=2).stderr
    invoke(breach, "--scene", bound, "--asset", models / "cube.glb", "--smoke", expected=2)
    invoke(breach, "--scene", pair, "--asset", models / "cube.glb", "--smoke", expected=2)
    missing = elsewhere / "missing-second.kxscene"
    missing.write_text(pair.read_text().replace("models/cube.glb", "models/bad.glb"))
    assert "models/bad.glb" in invoke(breach, "--scene", missing, "--smoke", expected=2).stderr
    invoke(breach, "--asset", models / "bad.glb", "--smoke", expected=2)
    for file, count in ((cleared, 0), (pair, 2), (previous, 16)):
        probe = invoke(breach, "--scene", file, "--smoke", "--frames", 10,
                       "--after", folder / f"preview-{count}.png")
        assert "ok breach scene" in probe.stdout and probe.stdout.count("ok breach visual") == count
        if count == 2:
            assert "uid=26 scale=1.25 draws=4 animated=true" in probe.stdout
            assert "uid=12 scale=1.4 draws=2 animated=false" in probe.stdout
        assert "draws=0 " not in probe.stdout and (folder / f"preview-{count}.png").stat().st_size > 1000
    print("ok Breach loaded 0, 2 and 16 bindings with positive draw counts")
    reference = folder / "one-at-same-position.kxscene"
    call("edit", pair, reference, "--uid", 12, "--asset", "none")
    single_image = folder / "same-position.png"
    invoke(breach, "--scene", reference, "--smoke", "--frames", 10, "--after", single_image)
    assert single_image.read_bytes() != (folder / "preview-2.png").read_bytes()
    for scene, animated in [(bound, "true"), (binary, "false")]:
        start, end = folder / "start.png", folder / "end.png"
        preview = invoke(breach, "--scene", scene, "--smoke", "--frames", 40,
                         "--before", start, "--after", end)
        match = re.search(r"uid=26 scale=([\d.]+) draws=(\d+) animated=(\w+) start_y=([\d.]+) end_y=([\d.]+)",
                          preview.stdout)
        assert match and int(match[2]) > 0 and match[3] == animated, preview
        assert float(match[4]) == 4.0 and float(match[5]) < 3.0
        assert start.read_bytes() != end.read_bytes()
        print(preview.stdout.strip())


def invoke(*args, expected=0):
    result = subprocess.run([str(a) for a in args], capture_output=True, timeout=45, text=True)
    if result.returncode != expected:
        raise AssertionError(f"{args}: {result.returncode}\n{result.stdout[:1000]}\n{result.stderr}")
    return result


def verify(scene, breach, folder):
    def call(*args, error=None):
        result = invoke(scene, *args, expected=2 if error else 0)
        doc = json.loads(result.stdout)
        assert doc["v"] == 1 and doc["ok"] is (error is None), doc
        if error:
            assert doc["error"] == error, doc
        return doc

    for number, preset in enumerate(("watchtower", "viaduct", "fortress")):
        original = folder / f"{preset}.kxscene"
        exported = call("export", preset, original)
        assert exported["before"] is None and exported["after"]["scenario"] == number
        listing = call("list", original)
        assert listing["scene"] == exported["after"]
        identities = {obj["uid"] for obj in listing["objects"]}
        assert len(identities) == len(listing["objects"]) == listing["scene"]["blocks"]
        assert len(listing["links"]) == listing["scene"]["welds"]
        assert all(a in identities and b in identities for a, b in listing["links"])

    # Exercise a non-default scene and a welded block to catch accidental
    # resets to the watchtower or regeneration of IDs when saving the edit.
    original = folder / "viaduct.kxscene"
    untouched = original.read_bytes()
    old = call("list", original)
    linked = {uid for link in old["links"] for uid in link}
    target = next(b for b in old["objects"] if b["dynamic"] and b["uid"] in linked and b["material"] != "wood")
    uid = target["uid"]
    filtered = call("list", original, "--uid", uid)
    assert filtered["objects"] == [target]
    assert filtered["links"] == [link for link in old["links"] if uid in link]
    dest = folder / "桥 梁.kxscene"
    seed = "18446744073709551615"
    x, y, z = target["position"]
    changed_pos = [x, y + 0.125, z]
    tint = [250, 40, 60, 173]
    result = call("edit", original, dest, "--material", "wood", "--uid", uid,
                  "--tint", *tint, "--position", *changed_pos, "--weather", "storm",
                  "--sun", 0.55, "--weld-strength", 1.25, "--seed", seed,
                  "--camera", *old["scene"]["camera"], "--vehicle", -11, 0.3, 13, -0.62)
    assert result["before"] == dict(old["scene"], target=target)
    new = call("list", dest)
    expected = dict(target, material="wood", position=changed_pos, tint=tint)
    assert new["scene"] == dict(old["scene"], weather=1, seed=seed, sun=0.55,
                                weld_strength=1.25, vehicle=[-11, 0.3, 13, -0.62])
    assert result["after"] == dict(new["scene"], target=expected)
    assert new["objects"] == [expected if obj["uid"] == uid else obj for obj in old["objects"]]
    assert new["links"] == old["links"] and original.read_bytes() == untouched
    call("edit", original, original, "--weather", "storm", error="output_exists")
    call("export", "fortress", dest, error="output_exists")
    call("list", dest, "--uid", "99999999", error="unknown_uid")
    bad = folder / "bad.kxscene"
    bad.write_text("KXSCENE 2 1 1 0 2\n")
    call("list", bad, error="invalid_scene")
    rejected = folder / "rejected.kxscene"
    for error, options in [
        ("missing_edit", ["--uid", uid]),
        ("missing_uid", ["--tint", 1, 2, 3, 4]),
        ("unknown_uid", ["--uid", 99999999, "--material", "concrete"]),
        ("ground_anchor", ["--uid", 1, "--position", 0, 0, 0]),
        ("invalid_material", ["--uid", uid, "--material", "invalid"]),
        ("invalid_transform", ["--uid", uid, "--position", "nan", 1, 0]),
        ("invalid_transform", ["--vehicle", 1, 0]),
        ("invalid_pitch", ["--camera", 1, 1, 1, 0, 3]),
        ("invalid_tint", ["--weather", "dusk", "--uid", uid, "--tint", 255, -1, 1, 1]),
        ("invalid_weather", ["--weather", "fog"]),
        ("invalid_seed", ["--seed", "18446744073709551616"]),
        ("invalid_sun", ["--sun", -1]),
        ("invalid_strength", ["--weld-strength", 0]),
        ("duplicate_option", ["--weather", "storm", "--weather", "dusk"]),
        ("unknown_option", ["--unknown", 1]),
    ]:
        call("edit", original, rejected, *options, error=error)
        assert not rejected.exists() and original.read_bytes() == untouched
    print(f"ok scene tool: all presets, UID {uid}, isolated edit, unchanged links and invalid edits")
    visuals(call, folder, breach)
    if breach:
        failed = invoke(breach, "--scene", bad, "--smoke", expected=2)
        assert "Invalid Breach scene" in failed.stderr
        png = folder / "preview.png"
        preview = invoke(breach, "--scene", dest, "--smoke", "--frames", 24, "--after", png)
        summary = new["scene"]
        expected = (f"ok breach scene: id=1 blocks={summary['blocks']} welds={summary['welds']} "
                    f"weather=1 seed={seed} ticks=24")
        assert expected in preview.stdout, preview
        data = png.read_bytes()
        assert data.startswith(b"\x89PNG\r\n\x1a\n") and len(data) > 4096
        print(preview.stdout.strip())


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        verify(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else None, Path(temp))
