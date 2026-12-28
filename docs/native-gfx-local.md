# KX 原生图形本地验证

发布依赖由 `k.kcl` 和 `k.lock` 指定。当前 Git 版本为
`1f25c39f491389f32d41209788c357fe9bb88e02`，内容摘要为
`27a85a034152705d4112cb2148ac3e0320f02d272d2de865d018d01c7fcef863`。
该提交包含原生绘制、图片上传和描述符表接口。常规验证直接使用锁定依赖。
以下命令用于验证尚未推送的本地改动。

从 KX 目录运行以下命令。需要相邻的 k-gfx 检出目录，以及已经填充的 SDL 和 Nuklear 原生构建缓存。

```sh
python3 tools/local_gfx.py make check
python3 tools/local_gfx.py k verify engine/application/render3d.k --solver builtin --stats --offline --locked --stdlib .
python3 tools/local_gfx.py --scene
```

工具先对原项目运行 `k audit`，在临时 KX 项目内将 gfx 声明为本地路径，保留其他依赖的锁定版本，
再执行 `k lock --offline` 和 `k audit`。临时目录会随进程退出清理。
验证过程中修改 k-gfx 会导致摘要变化，须重新运行命令。
默认使用 k-gfx 下的 `build/native-check/_deps`，也可用
`K_GFX_FETCHCONTENT_CACHE` 指定已有的 CMake FetchContent 目录。
CMake 检查两份下载归档的 SHA-256，复用对应的已展开源码。只使用可信、未修改的构建缓存。

Windows 还需在 k-gfx 目录中运行 `python test/windows_d3d12.py`。
该门禁要求原生后端、采样回读、资源回收、窗口提交及故障恢复全部完成。
常规窗口通过 `K_GFX_NATIVE_SWAPCHAIN=1` 选择原生交换链。
固定表使用三个连续 SRV 和一个 sampler。每条直接命令列表在 Fence 完成后才能复用描述符。
固定表能力与 bindless 分开报告。仅交叉编译或 SDL 回退均无法通过原生场景门禁。

## Windows 原生回归

在 Windows x64 的 VS 2022 开发者终端中，从 k-gfx 目录运行以下命令。硬件测试需要支持 D3D12 的显卡、可用的桌面会话和 Windows SDK。

```powershell
cmake -S test/d3d12 -B build/d3d12 -A x64 -DK_GFX_TEST_WARP=OFF
cmake --build build/d3d12 --config Release
ctest --test-dir build/d3d12 -C Release -V --no-tests=error --output-on-failure --output-junit results.xml
k audit
k build test/native_pipeline_e2e_test.k --locked --stdlib . -o build/d3d12/warm.exe
python test/windows_d3d12.py
```

k-gfx 的 D3D12 native 工作流在 PR 和 main 推送时使用独立的 WARP 测试程序。
从默认分支手动运行时，还会在带有 `Windows`、`X64` 和 `d3d12` 标签的自托管 runner 上执行硬件测试。
每个适配器均有八个独立进程，分别覆盖正常帧、非法 HLSL、错误材质颜色、堆分配失败、
交换链获取失败、提交失败、Fence 超时和设备丢失。JUnit 报告保留 shader 编译掩码、
实际回读的 RGBA、direct 和 compute Fence 完成值。正常探测要求掩码为 7，
红色为 127 或 128，绿色和蓝色为 0，alpha 为 255。WARP 的结果不能证明硬件通过。

自托管 runner 还需预装 K、Python 和 CMake。KX 的 D3D12 hardware 工作流只使用发布锁，
在默认分支手动运行。发布锁未包含新接口时，此项会失败。发布前在本地用
`python tools/local_gfx.py --scene` 验证相邻工作树。两者都要求先通过
`engine/tests/native_draw_e2e.k` 的 JIT 实际提交和释放，再通过 AOT 场景。
JIT 入口与场景共享 `rdg_runtime::draw_indexed`。完整场景依赖线程，K 0.9.3 的
TinyCC 内存运行模式不支持线程局部存储。

## Linux Vulkan 计算和窗口路径

Linux 使用 Vulkan 1.2 及以上的设备、Vulkan SDK 头文件和加载器、glslangValidator、spirv-val。
在 k-gfx 内构建独立硬件测试时运行以下命令。公共接口测试还需要 SDL3 的构建依赖和显示会话。

```sh
cmake -S test/vulkan -B build/vulkan -G Ninja -DK_GFX_TEST_FACADE=ON -DK_GFX_TEST_LAVAPIPE=OFF
cmake --build build/vulkan
ctest --test-dir build/vulkan --no-tests=error -V --output-junit results.xml
```

k-gfx 的 Vulkan native 工作流在 Debian trixie 下使用 lavapipe、Xvfb 和 Khronos 验证层，
另行编译无测试宏的后端以检查 CPU 设备拒绝。默认分支的手动硬件任务需要带
`Linux` 和 `vulkan` 标签的自托管 runner。KX Vulkan hardware 使用正式依赖锁，
发布前可在 KX 目录用相邻 k-gfx 工作树运行相同的引擎测试。

```sh
python3 tools/local_gfx.py sh -ec 'mkdir -p build && k build engine/tests/vulkan_compute_e2e.k --locked --offline --stdlib . -o build/vulkan_compute && build/vulkan_compute'
```

`rdg_runtime::interleave_streams` 将两条等长的 32 位属性流交错写入独立输出。
每条流最多 4,194,240 字节，长度须为 4 的倍数。绑定使用有界的三个 storage buffer 描述符。
着色器使用非均匀索引和运行时数组，不发布通用 bindless 能力。一次只允许一个待回收批次。
只有第二个物理队列实际执行计算并通过回读时，才报告独立计算队列。超时不能释放在途资源。
设备重建后须重新申请句柄，重新初始化会复测别名、SPIR-V 调度和时间线等待。

无窗口或未选择原生交换链时，计算探测成功的操作掩码为 65751，
`rhi_native_frame_path` 保持关闭。普通窗口使用 `K_GFX_NATIVE_SWAPCHAIN=1`
选择原生提交，`WINDOW_ONLY` 窗口由原生适配器独占。运行场景测试需要可用的显示服务。

窗口路径要求 Vulkan 1.3、dynamic rendering、sampler anisotropy、
支持图形、计算和呈现的同一队列族，以及可回读的 BGRA8 或 RGBA8 UNORM 交换链。
SDL 负责窗口和 Surface，SDL_GPU 不占用原生窗口。初始化先执行交错计算探测，
再用 PNG、线性纹理、材质缓冲、深度附件和索引三角形绘制离屏图像，
经过后处理送入交换链。呈现并等待时间线后检查中心像素。
KX 只在掩码为 131063、bindless 关闭、设备及场景资源探测通过时启用原生帧。

每次只允许一个批次在途。每个交换链图像有独立的呈现信号量。
颜色和深度目标尺寸变化时重新创建，旧句柄在时间线完成后失效。
超时保留资源所有权。设备丢失或呈现失败需要重建设备并重新探测。
原生窗口探测失败时打开操作失败。未提供 JPEG 解码、HDR 和多帧并行。

在 k-gfx 目录运行窗口及恢复测试。硬件测试去掉 Lavapipe 选项，并在真实桌面会话中直接运行 ctest。

```sh
cmake -S test/vulkan -B build/vulkan -DK_GFX_TEST_FACADE=ON -DK_GFX_TEST_LAVAPIPE=ON
cmake --build build/vulkan -j 6
VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation VK_LAYER_VALIDATE_SYNC=1 \
  xvfb-run -a -s "-screen 0 1280x1024x24 -noreset" ctest --test-dir build/vulkan --no-tests=error -V
```

在 KX 目录运行 `python3 tools/local_gfx.py --scene`。Linux 要求 JIT 索引绘制、
AOT 原生帧和故障恢复后的新帧全部通过。生产构建拒绝 CPU 设备。
Alpine musl 下的软件驱动测试需要为 LLVM 工作线程提供足够的栈空间，
本地测试使用 8 MiB。软件测试结果不代表物理 GPU 性能。
