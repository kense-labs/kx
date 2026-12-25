# Importing a glTF scene into KX

From the repository root with K and the native graphics toolchain on PATH, run the bundled four-joint inspection arm.

```sh
make build/breach
./build/breach --asset engine/tests/assets/inspection_arm.gltf
```

With `--asset`, Breach draws one imported scene at (0, 4, 8) with a uniform scale of 3. It loops the first animation using the simulation clock. The imported mesh casts shadows and receives PBR lighting. The visual mesh does not create a Box3D collider, an actuator or a robot sensor.

For multiple objects use [scene bindings](scene.md). A blueprint can assign up to 16 assets to distinct body UIDs. Only the first binding runs its first animation. The other models retain their initial mesh poses and move with their bodies.

## Verification

```sh
k run engine/tests/gltf_tests.k --stdlib .
mkdir -p build
k build tools/gltf_render.k --stdlib . -o build/gltf_render
./build/gltf_render
./build/gltf_render engine/tests/assets/inspection_arm.gltf build/arm-start.png 0
./build/gltf_render engine/tests/assets/inspection_arm.gltf build/arm-middle.png 1
```

The CPU suite constructs a 24-vertex, 36-index GLB and checks scene selection, interleaved accessors, transforms, weights, inverse binds, seeking and malformed data. The headless GPU suite checks red and blue draw ranges against the empty scene, verifies that a failed reload preserves the previous mesh, then samples the arm at 0, 1 and 2 seconds. At 1 second the pose must change the rendered pixels. At 2 seconds the loop must exactly reproduce the first albedo frame. GPU buffer handles must stay stable and be released on shutdown. Both checked-in fixtures were created for KX.

The optional arguments to `gltf_render` are an input file, a PNG path and an absolute time in seconds. The preview uses a fixed camera. Large, off-center or tiny meshes may fall outside its view.

## API and scope

- `gltf::parse_asset(bytes, asset)` accepts a GLB v2 container or glTF JSON with embedded base64 buffers. For a JSON file with one external binary buffer, resolve it in the caller and use `gltf::parse_gltf_external(json, bin, asset)`. The parser never follows file or network references. A failed parse clears the output.
- `render3d::upload_asset(renderer, asset, origin, scale)` uploads the selected scene. Call `render3d::animate_asset(renderer, asset, clip_index, seconds, looping)` before rendering each frame with the same asset. For a static pose, `render3d::load_asset(renderer, bytes, origin, scale)` combines import and upload.
- The robot viewer uses up to 16 independent rigid assets with `render3d::load_model(renderer, slot, bytes, origin, scale)` and `pose_model(renderer, slot, origin, rotation)`. Each uses its own culled mesh, material ranges and shadow geometry. Release one slot with `unload_model` or all with `unload_models`. See [the four-part arm](robot.md#rigid-body-visuals). `engine/tests/multi_asset_tests.k` checks independent poses, shadows, replacement failures and resource release.
- `gltf::sample_animation(asset, clip_index, seconds, looping)` restores the initial TRS, interpolates translation, rotation and scale, and updates world matrices. It supports STEP and LINEAR with shortest-arc quaternion interpolation. `gltf::bake` applies joint transforms and inverse bind matrices on the CPU. The renderer updates existing vertex and index buffers. Clip selection uses zero-based indices.
- This [glTF 2.0](https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html) subset handles dense TRIANGLES, u8/u16/u32 or implicit indices, float positions and normals, UV0, four joint weights, scene roots, matrix or TRS nodes and opaque base color, roughness and metallic factors. Missing normals produce flat faces during baking. Source UVs are retained. Texture sampling, transparency, morph targets and additional weight sets are outside the rendering path. Sparse accessors, required extensions and CUBICSPLINE tracks are rejected.
- Input limits include 16 MiB per GLB or JSON document, 16 MiB of combined buffer data, 262,144 source vertices, 1,048,576 indices, 2,048 nodes, 64 joints per skin and 262,144 expanded keyframes. The legacy metadata-only and fixed-point fixtures remain readable. Rendering requires standard mesh primitives.
