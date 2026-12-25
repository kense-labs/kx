---
name: kx-scene-author
description: Create, edit and playtest KX Breach .kxscene blueprints. Use for stable UID edits, up to 16 persistent GLB or glTF visuals, materials, cameras, weather variants and headless scene verification. 适用于 KX 游戏场景编辑、多模型挂接和自动试玩验收。
---

# KX Scene Author

Work at the repository root, three levels above this file. On a fresh checkout run `k install --locked`. Build the scene CLI and game with `make build/scene build/breach`. The CLI works without graphics. Headless rendering needs an SDL3 GPU backend.

## Inspect the baseline

Use a supplied scene when available. Preserve it and save variants to new paths. Inspect `scene`, `objects` and `links` with `./build/scene list FILE.kxscene`. Select a non-ground object by position, material and structural role. Address it by persistent UID even when the block order changes. Keep UIDs and seeds as decimal strings in JSON.

For this example, place two models on separate barrels. Move UID 126 into view before taking the reference capture and keep the camera fixed. Other presets include `viaduct` and `fortress`.

```sh
out=$(mktemp -d build/scene.XXXXXX)
./build/scene export watchtower "$out/base.kxscene" > "$out/export.json"
./build/scene list "$out/base.kxscene" --uid 124
./build/scene edit "$out/base.kxscene" "$out/before.kxscene" \
  --uid 126 --position 2.1 0.72 4.1 --camera 5.85 2 8.2 -2.08 -0.22 > "$out/camera.json"
./build/scene list "$out/before.kxscene" > "$out/before.json"
```

## Edit and save

Use `./build/scene edit INPUT NEW_OUTPUT` with just the requested parameters. For example, `--uid 7 --material steel` changes a block and `--weather storm` changes weather. The tool refuses existing output paths. Check the exit status, JSON `ok` and the `before` and `after` summaries. For limits see `./build/scene --help` and [scene format](../../../docs/scene.md).

For a persistent model, put the file beside the **output** scene or in an ordinary subdirectory. Use a relative path with ASCII letters, digits, underscores, hyphens, dots and forward slashes. Avoid dot-prefixed components and symlinks. Use a [supported GLB or glTF](../../../docs/gltf.md) with embedded mesh buffers, up to 16 MiB. When moving an existing scene, copy its referenced model to the same relative path first. On `asset_missing_or_invalid_at_destination`, check the destination and embedded buffers before retrying.

```sh
mkdir "$out/models"
cp engine/tests/assets/inspection_arm.gltf sim/robot/assets/parcel.gltf "$out/models/"
./build/scene edit "$out/before.kxscene" "$out/one.kxscene" \
  --uid 124 --asset models/inspection_arm.gltf --scale 2 --offset 0 -0.72 0 > "$out/add-arm.json"
./build/scene edit "$out/one.kxscene" "$out/edited.kxscene" \
  --uid 126 --asset models/parcel.gltf --scale 3 --offset 0 -0.168 0 > "$out/add-case.json"
./build/scene list "$out/edited.kxscene" > "$out/after.json"
```

- Bind one UID per edit and use each output as the next input. Keep every referenced file at the same relative destination. Rebinding a UID preserves its scale and offset by default. Binding another UID appends a model. `--uid 126 --asset none` removes just that model.
- Unbound scenes save as v2. A single binding saves as `KXSCENE 3` with one `A uid scale file [x y z]` record and a JSON `visual` object. Two to sixteen bindings save as `KXSCENE 4`. The header ends with a binding count and the JSON `visuals` array follows record order. Removal automatically downgrades the format. The loader also reads v1.
- `--scale` applies a uniform factor. `--offset` places the model origin in metres relative to the rigid body's centre and rotates with the body. The example lowers the base by the barrel's 0.72 m half-height. The host retains its original collider, mass, welds and explosive behaviour. Fracture replaces the model with fragments.
- Launch persistent bindings with `breach --scene FILE`. The standalone `breach --asset FILE` occupies the same slot temporarily and conflicts with a bound scene.
- In the F2 editor, aim at the host, check **Aim UID**, enter the relative file, scale and offsets, then use **Bind to Aim**. **Read Aim** retrieves a binding for editing. **Remove at Aim** detaches the selected model. **Save Scene** replaces `custom_scene.kxscene` next to the launched file, or in `feedback/` for a preset. Preserve any earlier save first. **Load Scene** restores that blueprint. Undo and redo include all bindings.

## Verify and deliver

Compare object tables keyed by UID and weld pairs normalized by endpoint. Check all untouched fields including the camera, vehicle, weather and seed. For the example, only `scene.visuals` should change.

```sh
python3 - "$out" <<'PY'
import json, pathlib, sys
folder = pathlib.Path(sys.argv[1])
before, after = [json.loads((folder / name).read_text()) for name in ("before.json", "after.json")]
def stable(doc):
    return ({b["uid"]: b for b in doc["objects"]}, sorted(sorted(link) for link in doc["links"]))
assert before["ok"] and after["ok"] and stable(before) == stable(after)
assert after["scene"].pop("visuals") == [
    dict(uid="124", file="models/inspection_arm.gltf", scale=2, offset=[0, -0.72, 0]),
    dict(uid="126", file="models/parcel.gltf", scale=3, offset=[0, -0.168, 0]),
]
assert before["scene"] == after["scene"]
PY
for name in before one edited
do
  ./build/breach --scene "$out/$name.kxscene" --smoke --frames 40 \
    --before "$out/$name-early.png" --after "$out/$name.png" > "$out/$name.log"
  cat "$out/$name.log"
done
```

Require successful exit and `ok breach scene` with expected counts and ticks. Check one `ok breach visual` per binding, its UID, scale and positive draw count for intact hosts. Inspect captures for placement, ground contact and clipping. The first binding loops its first animation when available. All others follow their rigid bodies with the initial mesh pose. Use `make scene-test asset-render-test` for editor, animation, collision and destruction regressions, or `make crossing-test` for the independent driving fixture. If graphics are unavailable, report the missing visual check.

Deliver the saved blueprint with all its models, before and after captures, verified differences, any limitations and the command `./build/breach --scene PATH/edited.kxscene`.
