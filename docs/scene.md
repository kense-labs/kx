# Breach 场景、编辑历史与景观

按 `F2` 打开编辑器。放置方块、绑定或移除模型前会记录一次快照，`Undo` 和 `Redo` 各保留最多 32 步。撤销后继续编辑会清空重做记录。`Save Scene` 默认写入 `feedback/custom_scene.kxscene`。通过 `--scene` 打开场景时，编辑器在该文件旁读写 `custom_scene.kxscene`，保存会覆盖这个同名文件。`Load Scene` 成功后会重建场景并清空历史。解析或资源加载失败保留当前场景和历史。

保存对象是编辑蓝图，包括当前镜头、车辆出生点和初始朝向、天气、太阳高度、种子、焊接强度、方块与焊点。正在行驶的车体姿态、刚体速度、弹坑、损伤和粒子没有写入。加载后可按 `V` 驾驶，按 `C` 切换驾驶舱视角。

## 让 Agent 检查、修改并运行场景

从仓库根目录执行下列命令。示例导出瞭望塔，查看 UID 2 的方块和相邻焊点，把该方块换成红色钢材，移动 0.1 米，再预览暴雨效果。需要使用新的输出文件名，工具会拒绝覆盖已有文件。

```sh
make build/scene build/breach
./build/scene export watchtower build/tower.kxscene
./build/scene list build/tower.kxscene --uid 2
./build/scene edit build/tower.kxscene build/tower-storm.kxscene \
  --uid 2 --material steel --tint 255 40 50 255 --position 0 0.6 -27.9 \
  --weather storm --sun 0.55 --seed 42
./build/breach --scene build/tower-storm.kxscene --smoke --frames 24 --after build/tower-storm.png
./build/breach --scene build/tower-storm.kxscene
```

`scene` 无需图形设备。每次操作向标准输出写一条 JSON，版本字段为 `v=1`。成功退出码为 0，失败退出码为 2，失败时返回 `ok=false` 及 `error`。UID 和种子以十进制字符串表示，可保留 64 位精度。

- `export` 接受 `watchtower`、`viaduct`、`fortress` 或相应编号，返回 `before=null` 和初始蓝图摘要 `after`。
- `list` 返回 `scene`、`objects` 和焊点 UID 对 `links`。省略 `--uid` 可列出全部对象。可先按位置、尺寸、材质、动态属性或承重属性筛选，再用 UID 精确定位。
- `edit` 读取现有蓝图，校验全部改动后保存一份新版文件。返回 `before` 和 `after` 摘要，针对单个对象操作时两边都含 `target`。未指定的字段不变。未知 UID、重复选项、非有限坐标、无效参数和已有输出路径都会返回错误。地面 UID 用于物理锚定，不能通过此工具移动或替换。

| 编辑选项 | 值 |
| --- | --- |
| `--uid N` | 为下面的材质、颜色和位置指定同一个目标 |
| `--material NAME` | `concrete`、`brick`、`steel`、`wood` 或 `explosive` |
| `--tint R G B A` | 0 至 255 的四个整数 |
| `--position X Y Z` | 以米指定物体中心的绝对位置 |
| `--asset FILE` | 把相对路径指向的 GLB 或嵌入式 glTF 绑定到指定 UID。`--asset none` 移除该绑定 |
| `--scale F` | 模型等比缩放 0.001 至 1000，首次绑定默认为 1。可单独修改已绑定模型的缩放 |
| `--offset X Y Z` | 模型原点相对刚体中心的局部偏移，单位为米，每轴在 ±1000 内，默认均为 0 |
| `--weather NAME` | `golden`、`storm` 或 `dusk`，太阳高度单独控制 |
| `--sun RAD` | 0 至 π/2 弧度 |
| `--seed N` | 无符号 64 位整数 |
| `--weld-strength F` | 0.3 至 2.5 |
| `--camera X Y Z YAW PITCH` | 镜头位置和方向，俯仰角在 ±π/2 内 |
| `--vehicle X Y Z YAW` | 车辆初始位置和朝向 |

`breach --scene FILE` 在启动图形设备前校验文件。按 `R` 重建这份初始蓝图，切换预设后恢复预设重置逻辑。显式传给游戏的 `--weather` 覆盖文件中的天气设置。使用 `--scene` 加 `--smoke` 时，游戏运行物理与无窗口渲染，核对方块和焊点数。普通 `--smoke` 继续执行原有瞭望塔爆破脚本。无窗口截图仍需要可用的图形后端。

## 给可碰撞物体绑定模型

下面把瞭望塔前的两只油桶分别换成机械臂和货箱。先将 UID 126 移到墙外，调整相机，让两个物体都在画面内。机械臂的原点在底座，油桶中心离地 0.72 米，因此向下偏移 0.72 米。两只油桶仍保留原碰撞体和爆炸行为。

```sh
out=$(mktemp -d build/visual.XXXXXX)
mkdir "$out/models"
cp engine/tests/assets/inspection_arm.gltf sim/robot/assets/parcel.gltf "$out/models/"
./build/scene export watchtower "$out/base.kxscene"
./build/scene edit "$out/base.kxscene" "$out/before.kxscene" \
  --uid 126 --position 2.1 0.72 4.1 --camera 5.85 2 8.2 -2.08 -0.22
./build/scene edit "$out/before.kxscene" "$out/one.kxscene" \
  --uid 124 --asset models/inspection_arm.gltf --scale 2 --offset 0 -0.72 0
./build/scene edit "$out/one.kxscene" "$out/edited.kxscene" \
  --uid 126 --asset models/parcel.gltf --scale 3 --offset 0 -0.168 0
./build/scene list "$out/edited.kxscene"
./build/breach --scene "$out/edited.kxscene" --smoke --frames 40 --after "$out/preview.png"
./build/breach --scene "$out/edited.kxscene"
```

每个场景最多绑定 16 个 UID，每条 `edit` 指令修改一个 UID。再次指定同一 UID 的模型会保留该模型的缩放和偏移，其他 UID 不受影响。`--uid 126 --asset none` 只移除货箱。第一个绑定支持循环播放文件中的首段动画，其余绑定使用各自的初始网格姿态。删除第一项后，下一项接替动画位置。

按 `F2` 打开编辑器，瞄准方块，确认 `Aim UID` 非零。输入模型相对路径，调节缩放和 X、Y、Z 偏移，再点 `Bind to Aim`。面板显示已用名额和目标绑定状态。`Read Aim` 可把当前目标的路径、缩放和偏移读入编辑框，`Remove at Aim` 只移除所瞄准的绑定。单模型场景延续旧操作，在没有瞄准方块时仍可移除唯一绑定。默认预设从 `feedback/` 查找文件，使用 `--scene` 时从场景目录查找。

每个模型及阴影跟随对应刚体的平移和旋转。局部偏移以米为单位，独立于缩放。射线、质量、摩擦、焊点与破坏使用原来的碰撞体。物体碎裂时只释放对应网格，改由碎片接替绘制。重建同一蓝图时从缓存恢复模型。重新载入文件、撤销及重做时会校验整组资源，失败保留当前模型和历史。`breach --asset FILE` 保留独立预览行为，无法与已有绑定的场景同时使用。

保存的引用必须位于**目标场景所在目录**或它的普通子目录中。路径最长 240 字节，使用 ASCII 字母、数字、下划线、短横线、点和正斜杠，不允许以点开头的路径段、符号链接、绝对路径或 URL。模型文件名以 `.glb` 或 `.gltf` 结尾，最大 16 MiB，须内嵌网格数据。支持范围见 [glTF 说明](gltf.md)。

跨目录另存时先把所有保留的模型按相同相对路径复制到目标目录。CLI 会验证目标文件可解码且能生成三角形，失败时返回 `asset_missing_or_invalid_at_destination` 并保留原文件。资源丢失时仍可用 `list` 查看引用，再用 `edit --uid N --asset none` 移除。

## KXSCENE 2、3 和 4

保存时根据绑定数量选择兼容的版本。删除绑定后会自动降回相应版本。

| 绑定数 | 文件头 | `list` 的 `scene` 和 `edit` 的 `before`、`after` |
| --- | --- | --- |
| 0 | `KXSCENE 2 id blocks welds next_uid` | 无模型字段 |
| 1 | `KXSCENE 3 id blocks welds next_uid` | `visual` 对象 |
| 2 至 16 | `KXSCENE 4 id blocks welds next_uid count` | `visuals` 数组，顺序与文件一致 |

每个模型对应一行 `A <uid> <scale> <file> [x y z]`。可省略末尾三个偏移量，默认均为零。加载器会在读完全部方块后按 UID 解析，对方块记录顺序没有要求。空引用、未知或重复 UID、地面锚点、非法缩放与绑定数量不匹配都会使加载失败。JSON 中每项包含 `uid`、`file`、`scale` 和 `offset`。上例的两项记录如下。

```text
A 124 2 models/inspection_arm.gltf 0 -0.72 0
A 126 3 models/parcel.gltf 0 -0.168 0
```

每行一个记录，以空白分隔。允许空行和以 `#` 开头的整行注释。位置用米，角度用弧度，浮点数按可还原的十进制格式保存。下面的示例有两个方块和一个焊点。

```text
KXSCENE 2 0 2 1 44
C 0 6 22 -1.5708 -0.14
V -11.5 0.2 13.5 -0.62
E 0 20261220 0.42 1
B 8 0 0 0 2 0.5 2 0 0 0 255 255 255 255
B 43 0 1 0 0.5 0.5 0.5 1 1 1 180 140 120 255
W 8 43
```

| 记录 | 字段及约定 |
| --- | --- |
| `KXSCENE 2` | 场景编号、方块数、焊点数、下一个可用 UID。预设编号 0、1、2 分别对应瞭望塔、高架桥、巨墙 |
| `C` | 镜头 x、y、z、偏航角、俯仰角 |
| `V` | 车辆出生点 x、y、z、偏航角 |
| `E` | 天气编号 0 至 2、u64 种子、太阳高度、正数焊接强度 |
| `B` | 唯一正整数 UID、中心 x/y/z、半尺寸 x/y/z、材质、动态位、承重位、RGBA 四个 0 至 255 的整数。两种标志只接受 0 或 1 |
| `W` | 两个方块的 UID，允许先写焊点再写方块，也允许重排方块 |

文件首行须为版本头，`C`、`V`、`E` 各一行。UID 必须小于头部的下一个 UID。格式上限为 4 MiB、每行 512 字节、3,800 个方块、16,384 个焊点。重复 UID、未知端点、自连接、重复焊点、两个静态物体间的焊点、非有限数以及记录数量不符都会使加载失败。

读取旧版 `KXSCENE 1 <场景编号>` 时，加载器把毫米坐标换算为米，补回索引 0 的地面，按原始索引解析焊点，并分配 UID。旧文件没有记录的颜色默认为白色，镜头、车辆和环境采用对应预设值。下次保存会写成第 2 版。

## 材质与景观

点击重载材质时若缺少 `feedback/materials.kmat`，游戏会先创建该文件。编辑后再次点击重载。每行格式为 `M id r g b rough metal bump sss`。可以仅更新部分材质，重复编号或无效数值会拒绝整次修改。粗糙度与金属度以相对预设的差值叠加到程序化材质上。导入 glTF 资产使用独立的材质路径。

相机附近的树木、草和岩石按 64 米网格缓存，进入两格范围时加载，超出三格后移除。28、68、140 米处分档，切换保留 2 米滞回。远处逐级降低草的密度，最远档隐藏岩石并用低多边形树冠替代松树网格。HUD 可查看驻留与提交的实例数，以及最近 60 帧按最近秩计算的 p95。动态建筑、物理地形和车辆仍驻留在本地场景，景观仅覆盖预设地图。

## 验证

```sh
k run games/breach/tests/scene_tests.k --stdlib .
k run games/breach/tests/scenery_tests.k --stdlib .
make build/material_gpu_tests build/scene_visual_tests
./build/material_gpu_tests
./build/scene_visual_tests
make build/scene build/breach
python3 games/breach/tests/scene_tool_test.py ./build/scene ./build/breach
```

材质测试固定镜头和光照后分别改变粗糙度与金属度，再恢复默认值并比较像素。绑定测试调用编辑器使用的同一组处理函数，验证无窗口面板渲染、保存重载、撤销重做、资源故障恢复、碰撞体、动态姿态、碎裂和重置。多模型测试还会依次破坏三个宿主，并检查剩余模型、材质、资源句柄和无模型回退。场景工具测试覆盖三种预设、路径校验、跨目录另存、格式降级，以及 0、1、2 和 16 个绑定的游戏预览。省略最后一个 `./build/breach` 参数可单独运行离线编辑测试。
