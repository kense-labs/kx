# Studio photography for Robot Lab

Use `--studio` with `robot run` or `robot demo` and at least one of
`--capture`, `--frames`, or `--view`. The external camera keeps the model's
`eye` and `look`. These examples show the initial state and a 24 fps replay.

```sh
./build/kx robot run weigh --studio --capture build/weigh-start.png </dev/null
./build/kx robot run weigh --script sim/robot/tasks/weigh.jsonl \
    --studio --frames build/weigh-frames --fps 24 --require-held
```

Choose unused output paths. A live view uses `./build/kx robot demo weigh --view --studio`.
Omitting `--studio` keeps the ordinary renderer and its goal indicators.

## Export a frame range

With `--frames DIR --fps N`, add `--frame-range FIRST LAST` to save a
contiguous section. The bounds are inclusive and zero-based. This example
exports frames `48.png` through `71.png` at 24 fps, starting two seconds
into the simulation.

```sh
./build/kx robot run weigh --script sim/robot/tasks/weigh.jsonl \
    --studio --frames build/weigh-detail --fps 24 --frame-range 48 71 --require-held
```

The simulator still processes the full action tape from tick zero and
emits all observations. Skipped images are never drawn or read back.
The range applies to the numbered PNGs only. A separate `--capture`
still records the final state. No images are added beyond the end of
the tape. Frame numbers continue across resets, with a new frame at
tick zero after time has advanced. These rules also apply without
`--studio`.

## What the image shows

The viewer draws each body at its simulated pose. Soft shadows use the
existing shadow maps. Depth-based ambient occlusion adds contrast near
contacts. Broad reflected lights and a neutral background help separate
coloured parts from metal fixtures. Primitive surfaces receive procedural
edge highlights and fine grain. Grooves and fastener marks on fixtures
are surface details with no collision geometry. Mounted glTF meshes retain
their mesh normals, colour, roughness and metalness factors.

The studio view omits goal rings and the decorative package stripe.
It does not colour objects by mass, grasp success or sensor readings.
Lighting and occlusion are approximations. Features outside the frame
cannot contribute to screen-space occlusion. Small gaps and contact forces
should be checked with the simulation's range and touch sensors.

## Camera isolation and checks

The extra GPU pipelines are created once for the spectator and released
when the viewer closes. `--camera RAY` and the automatic camera chosen by
`--sensors-only` use the ordinary onboard renderer and its 1 mm near plane.
With `--follow-scan`, scan frames keep their onboard pixels and the
spectator view resumes on the next ordinary command. Rendering has no
effect on physics or sensor observations.

Run the GPU regression on the local backend and keep the two images
`default.png` and `studio.png` for inspection.

```sh
python3 sim/robot/tests/studio_test.py ./build/kx --out build/studio-check
```

The test compares simulation logs, camera pixels before and after a scan,
and a target 2 mm from the sensor. It also changes a goal and a surface
colour independently. Range exports are checked byte for byte against
full exports, including a reset and a range past the final frame.
Image equality is checked on the same GPU backend.
