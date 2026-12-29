# KX 原生图形本地验证

发布依赖由 `k.kcl` 和 `k.lock` 指定。当前 Git 版本为
`1f25c39f491389f32d41209788c357fe9bb88e02`，内容摘要为
`27a85a034152705d4112cb2148ac3e0320f02d272d2de865d018d01c7fcef863`。
该提交包含原生绘制、图片上传和描述符表接口。常规验证直接使用锁定依赖。

## 使用正式锁定依赖

在 KX 目录运行 `python3 tools/native_scene_e2e.py`。此命令默认离线，使用
`--locked --stdlib .`，同时检查 JIT 索引绘制和 AOT 场景。两者可能使用不同的
原生构建缓存，场景编译成功仍可能缺少 JIT 的 SDL 和 Nuklear 源码。

首次运行或原生缓存变化时，在允许下载依赖的环境中显式预热，然后离线复测。

```sh
python3 -B tools/native_scene_e2e.py --warm
python3 -B tools/native_scene_e2e.py
```

`--warm` 仅允许两次 K 调用使用网络。它们仍使用同一份锁文件，CMake 校验
SDL 和 Nuklear 的固定版本与摘要。任一调用失败或缺少所选后端的成功标记时，
脚本返回失败。此命令只为本次场景选择原生绘制，不改变引擎默认路径。

### 在全量测试前检查默认构建

场景入口的 AOT 使用 `-O0`。Hi-Z 和托管场景使用默认编译选项，可能需要第三份原生缓存。K 还会把编译器、构建工具和 `PATH` 等环境信息纳入缓存标识。即使 `k.lock` 没有变化，在另一终端中运行也可能选中未预热的目录。建议在同一终端中先用锁定依赖完成默认构建，再单独运行原有离线目标。

```sh
mkdir -p build
k build engine/tests/gpu_hiz_e2e.k --locked --stdlib "$PWD" -o build/gpu_hiz_e2e
make gpu-hiz-test
```

遇到离线 CMake 报告找不到 SDL 版本头或 Nuklear 的 `clib.json` 时，核对错误中的原生构建目录与本次编译选项。按缺失的模式重新执行上面的锁定构建或显式场景预热。不要在不同构建目录之间复制依赖或切换到本地 k-gfx 路径。只有正式验证需要的求解器路径可以单独限定在该命令的环境中。

### 托管场景的跨设备材质回读

在两台设备分别运行以下命令。macOS 用 Metal，Windows 用 D3D12。每次给场景和材质使用不同的输出路径。此测试只走 SDL_GPU，原生帧保持关闭。

```sh
make gpu-box-views-test CAPTURE=build/metal.kxview MATERIAL_CAPTURE=build/metal.kxmat
```

Windows 在已加载 MSVC 的 KX 目录中也可直接运行同一入口。

```bat
k build engine/tests/box_views_e2e.k --offline --locked --stdlib . -o build/box_views.exe
build\box_views.exe --capture build\d3d.kxview --materials build\d3d.kxmat
```

把四份回读文件放在同一机器上，分别运行两条比较命令。输出文件和目录必须是新的。

```sh
python3 -B tools/compare_materials.py build/metal.kxmat build/d3d.kxmat --out build/materials.json
python3 -B tools/compare_box_views.py build/metal.kxview build/d3d.kxview --out build/frames
```

- 场景沿用 KXVIEW4。材质文件由 7 字节的 `KXMATS1`、1 字节后端标记及 134,217,696 字节 RGBA8 组成。先按 0 至 23 层排列，每层按 1024×1024 至 1×1 共 11 级排列，行间没有填充。材质快照取自分组绘制的真实场景，在单层上传测试之前保存。省略 `MATERIAL_CAPTURE` 仍会执行单层上传与邻层隔离测试。
- 每个子纹素取父级 2×2 的四个已存储值，按通道求平均，恰好一半时取偶数。比较器独立验证两端各 240 次降采样，同时比较全部 264 个面。即使两份读回字节相同，任一端生成了错误的子级也会失败。
- 两个比较命令各自以 0 表示完全一致，1 表示发现差异，2 表示输入或输出路径无效。比较结果不能代替后端实机身份、设备恢复或原生场景证据。启用 `rhi_native_frame_path` 仍须满足完整实机门禁。
- 程序化材质的格点混合方式有变化，旧的植被布局和纹理图案会改变。外部上传的 RGBA8 第 0 级保留原始字节。自定义材质若依赖旧的低级别舍入结果，需要重新核对远景。

### 核对显示写回、遮蔽和时序噪声

`gpu-box-views-test` 还会执行下列检查。诊断用的额外绘制不写入 KXVIEW4，仍逐帧比较原先的 12 帧，保留 KXMATS1 的全部层和级别。

- 通过同一个后处理管线，把 0 至 1 内全部 15,361 个非负半精度码值送入显示转换。RGBA8 屏幕的输出按字节与 CPU 参考值比较。RGBA16F 子视图的参考值必须严格落在读回值的两个相邻半精度数之间，零点单独检查下界。每个目标检查 230,400 个通道。颜色附件决定是否需要对齐线性 UNORM8 码值，不能把屏幕的选择沿用到浮点目标。
- 对无地形且所有盒体都未受损的五帧，检查 G-buffer 的遮蔽通道等于半精度 1。另画一张带顶点遮蔽的自定义网格，检查正面中心 21 点在 1/3 与 2/3 之间严格单调并跨过 1/2。材质遮蔽、损伤和地形调制仍按原公式计算。
- 用生产着色器中的同一组函数生成 R32F 采样，与 CPU 格点结果逐字节比较。覆盖胶片颗粒的六个时间值和两层雨线。颗粒按一秒周期回绕，负时间也按有符号时间轴向下取整。旧的颗粒和雨线分布会改变，强度参数、周期与雨层数量保留。
- 这些检查区分了单个步骤的正确性和最终图像的一致性。最终图像仍由两条比较命令独立判定。显式原生场景及其提交、故障恢复与回收须另行验证。

逐帧报告和汇总的 `different_by_channel` 按附件通道给出数值不同的像素数。例如 `velocity_extra` 第四项只统计烘焙遮蔽。`storage_only` 统计所有分量数值都相等、存储字节却不同的像素，例如正零与负零。两种差异都会让严格比较失败。

KXVIEW3 和 KXVIEW4 的 `resolved_hdr.screen_overlap` 记录两端同一位置四个 HDR 分量字节相等的像素数，以及其中屏幕输出不同的数量。后处理还会读相邻像素和其他纹理，不能单靠该计数归因。`screen_peaks` 可用于追踪每帧屏幕误差峰值处的深度、材质、直接光和间接光。

### Windows 场景进程显存

在 Windows 交互桌面运行以下命令。报告路径需位于已有目录，且文件尚不存在。

```powershell
python -B tools/native_scene_e2e.py --windows-memory .\scene-memory.json
python -B tools/windows_scene_memory_test.py
```

`--windows-memory` 仅在 D3D12 场景中采样。程序通过 Windows PDH 读取
`GPU Process Memory`，只保留 AOT 子进程 PID 对应的实例。每个时刻将各适配器
同类字节数相加，再分别取专用和共享显存的最大值。两列峰值可能发生在不同时间。
`peak_working_set_bytes` 是该进程的工作集峰值。原始时间戳使用高分辨率计时器，
单位为纳秒。报告包含可执行文件和锁文件的 SHA-256。

进程创建及退出附近可能没有计数器，报告用 `missing` 单独记录这些采样轮次。
采样结果是观测下限。没有正的专用显存读数、时间倒退或重复、计数器不成对、
场景执行失败或缺少恢复标志时命令失败。缺失读数不能作为零分配证明。
常规性能复测请另外运行不带采样选项的命令。该选项不测 GPU 执行时间。


## 单独验证未发布的 k-gfx 改动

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
