# 逐段复核 TLA+ 的源码引用

**这份人工审查无法直接证明源码与模型一致。** 归档规格取自 `0bbeacdc`，历史行号对应 `10ef572`。第一次运行 [audit_sources.py](audit_sources.py) 时，50 个源码引用中有 37 段原位相同、5 段内容改变、8 段整段移位。本次逐条查看后两组，连同它们所在的函数体及调用点。八处移位引用实际都只引用了函数声明行。下表中的行号供定位，未改动验证门槛、归档规格或锚点。

## 五个内容改变的行段

[ResourceLifecycle](../specs/tla/ResourceLifecycle.tla) 在初态就把三个子系统分别计为 1。合理的映射是“有一组由该子系统负责的存活资源”。例如 GPU 的 69 个基础句柄不能直接代入 `BoundedHandles`。还需独立追踪每一代资源的分配、销毁和所有权转移，单个存活标志看不到丢失的句柄或重复释放。

| 模型引用 | 文件及行段，历史 → 复核位置 | 变化与待验证义务 |
| --- | --- | --- |
| gpuHandles | [render3d.k](../engine/application/render3d.k) 2819–2925 → 3194–3314 | 关闭先卸载单模型及多模型，再释放基础资源并清除球体批次状态。计数加入单模型 3 个缓冲区、多模型 1 个共享实例缓冲区及每槽 2 个缓冲区，最多 16 槽。满载可比基线多 36 个。还要验证替换时新旧缓冲区短暂共存、部分分配失败及共享流在最后一槽移除时只释放一次。 |
| physHandles | [physics3d.k](../engine/application/physics3d.k) 99–154 → 137–198 | world、碎片凸包、地形高度场销毁条件未变。关停新增清空待爆炸、待碎裂和车轮采样队列，并清零步数、步余量及耗时。还需验证没有下一代世界收到上一代事件，及原生世界销毁能回收所有子体、关节与形状。 |
| audioHandles | [audio_mix.k](../engine/application/audio_mix.k) 176–214 → 202–246 | 雨滴、雨刷使音效由 7 增至 9。首次打开重置随机数和计数器，声部保留独立音调。计数只统计打开状态与非零音效 ID，不统计 32 个声部。待验证部分合成失败、停止全部声部后释放失败、后端设备关闭。 |
| ServerStep | [net_udp.k](../engine/domain/net_udp.k) 189–204 → step_entity | 两个负坐标进入摘要时改为显式按位转换。TLA 每条有效指令只累加 1，实际执行限幅、阻尼、位置积分、计时及摘要更新。U3 核对单步，包括 tick 回绕，并确认没有更新 ack_seq。模型的 epoch 和序号过滤及确认推进在调用者，仍需验证组合后的收包顺序与重放。 |
| ServerSendSnap | [net_udp.k](../engine/domain/net_udp.k) 156–169 → encode_snapshot | 位置与速度的四个字段按低 32 位写入，解码时按有符号值恢复。U2 核对 56 字节往返，限有符号 32 位状态。模型把发送视为插入一份快照，未刻画字节、包头 ack 和载荷 ack_seq 的区别、失败发送或包重复。调用者仍需维持两种确认值之间的约定。 |

## 八个只移位的声明

下表仍用上表中的三个应用层文件。凡标注正文相同，均另取函数声明至结束花括号与历史版本逐行对比。

| 模型动作 | 子系统与声明行，历史 → 复核位置 | 函数体比较及局限 |
| --- | --- | --- |
| InitSubsystems | GPU 2925 → 3314 | 已就绪则先关闭。新增球体与圆柱共用顶点、索引及实例缓冲区的分段，句柄数量不随球体增加。待验证初始化中途失败而 ready 仍为假时的清理。 |
| InitSubsystems | 物理 99 → 137 | 正文相同，先关闭再建世界及凸包。关闭已新增队列清理。待验证仅一个原生对象创建成功的恢复路径。 |
| InitSubsystems | 音频 176 → 202 | 已打开时直接返回成功，未重新分配。只有首次打开后才创建九个音效。打开失败返回 false，模型只表示成功后的状态。 |
| ResizeOrReset | GPU 2578 → 2733 | ensure_targets 正文相同，无效尺寸或同尺寸且主色纹理存在则返回，否则先释放 8 张旧纹理再建立新纹理。部分创建失败后，同尺寸重试只检查主色纹理。 |
| ResizeOrReset | 物理 157 → 201 | sync_terrain_collider 正文相同，先销毁地形形状再销毁高度场，可复用地形刚体。需证明以 crater_count 作版本号足以判定变化，创建失败不会遗留无效引用。 |
| ShutdownGame | GPU 2819 → 3194 | 新增前述卸载，release_buf 等对非零 ID 释放后清零。应核对每个分配过的底层对象，而非只数仍能遍历到的 ID。 |
| ShutdownGame | 物理 128 → 166 | 释放顺序仍为高度场、凸包、世界，另重置队列和时钟。与地形重建的次序不同，需依赖后端的形状数据复制或生命周期契约。 |
| ShutdownGame | 音频 200 → 232 | close 正文相同，但循环上界变为 9。关闭前 stop_all，清理后重入直接返回。release_sound 的返回值被丢弃，句柄清零不能排除后端拒绝释放。 |

## 两处 UDP 引用之外的差异

[UdpReconciliation](../specs/tla/UdpReconciliation.tla) 的配置是最多 3 个输入序号、2 个待确认输入和 2 个 epoch。实现的待确认容量为 64。U1 核对有符号输入及限幅，U2、U3 的范围见[独立检查](independent-checks.md)。这些性质不能推导完整会话收敛。模型用固定增量代替运动，不能区分输入顺序引起的阻尼及摘要差异。

[回环测试](../games/breach/tests/udp_sync_e2e_tests.k) 在第 54–56 行实现了 ServerStep 剩余的过滤和确认推进。实际 [Breach 房间](../games/breach/interfaces/udp_room.k) 由观察者自己在 movement 中发布位置快照，ingest 过滤对端、epoch、序号并校正远端标记。begin_epoch 已显式将 next_seq 设为 1，收输入时还会按消息赋值。下面的差异发生在通用 Predictor 直接接收新 epoch 快照时，不能据此断言游戏遇到了同样的故障。

## 跨 epoch 的反例与修复

修复前的 `net_udp.k` 散列以 `aceee9e9919a` 开头。预测两条负 X 输入，服务器只收到第一条。客户端解码第一份快照，重放第二条，再拒绝倒退的确认。此时新 epoch 携带确认号 0 到达。旧实现清空队列却保留下一序号 **3**，模型要求 **1**。这个反例只用 2 个待处理输入，落在模型容量以内，和实现容量更大无关。此前检查位置、队列和摘要的回环测试可正常通过。

修改后同一断言通过。将这次修改也计入，**50 个引用中有 34 个原位相同、8 个内容改变、8 个移位**。19 个受检文件仍有 9 个不同，唯一的游戏路径是 `games/breach/bin/breach_server.k`。回环测试文件不在其中。32 份归档验证输入仍相同。新增三个改变的引用如下。

| 模型动作 | net_udp.k 历史 → 复核位置 | 修正及限制 |
| --- | --- | --- |
| PredictInput | 207–223 → 214–231，另见 208–211 | 序号用完进入本地 0 状态，返回空指令，不再推进状态或队列。调用方必须跳过发送。模型靠 MaxSeq 禁用预测，没有这个返回值。 |
| ServerResetEpoch | 229–236 → 237–246 | 历史引用实际指向客户端处理新 epoch 的分支。这个分支现在还重置下一序号及确认位图。它无法证明服务器确实递增 epoch 并清零权威状态，需另行对应服务器调用点及重置消息。 |
| ClientReconcile | 227–256 → 235–266 | 新 epoch 采用 ack_seq 的后继，清确认位图。相同 epoch 仍拒绝倒退的确认，允许相等确认并重放。最大 u32 的后继以本地 0 表示，模型自然数加法和配置未涉及这个边界。不能由该修正推导序号耗尽后一定收到新 epoch。 |

## 可重复检查

以下命令须在仓库根目录运行，先准备 K 0.9.0、原生图形后端和已有的 KRun 游戏依赖。源码审计在存在差异时返回 1，详见[审计说明](../docs/source-audit.md)。单独运行审计，以免脚本在后续测试前退出。

```sh
python3 -B verification/audit_sources.py
```

```sh
source build/env.sh
mkdir -p build/active/proof
out=$(mktemp -d "$PWD/build/active/proof/review.XXXXXX")
export TMPDIR="$out"
for src in games/breach/tests/udp_sync_e2e_tests.k games/breach/tests/udp_room_tests.k engine/tests/multi_asset_tests.k
do
    k build "$src" --stdlib . -o "$out/test" && "$out/test" || exit 1
done
k build games/breach/tests/resource_leak_tests.k --stdlib . -o "$out/resource" &&
    "$out/resource" "$PWD/build/breach_server" "$KRUN" "$PWD/build/aarch64/breach_kernel"
```

最后一条沿用本次 arm64 工作区的服务器和内核路径。本次实际运行中，增强后的回环测试覆盖重启、晚加入、旧快照、最大序号及 30 步中丢失 3 个输入。房间测试通过乱序、重传、重复、负坐标和重置。多模型测试覆盖失败替换、满槽和清理。资源测试记录 GPU 在四次变尺寸及重复初始化后从 69 清到 0，物理十次重建后从 4 清到 0，离线音频从 10 清到 0。这些是程序计数与断言，不能替代后端对象追踪。

以下独立小程序是同一份跨 epoch 复现。保存为上文的 `$out/anchors.k`，执行 `k build "$out/anchors.k" --stdlib . -o "$out/anchors" && "$out/anchors"`。原实现打印 `actual=3 model=1` 并以 1 退出，修正后打印 `actual=1 model=1` 并以 0 退出。内含音频重复打开、物理重复初始化与双重关闭检查。

```k
import std;
import engine.domain.net_udp;
import engine.application.audio_mix;
import engine.application.physics3d;

fn main() {
    var mix = audio_mix::Mixer { .. };
    var world = physics3d::World3D { .. };
    for cycle in 2 {
        assert(audio_mix::init(mix, true));
        let drop = mix.sounds[audio_mix::SFX_DROP].id;
        assert(audio_mix::init(mix, true) && drop != 0 && drop == mix.sounds[audio_mix::SFX_DROP].id);
        assert(audio_mix::live_handles(mix) == 10);
        physics3d::init(world, 128, 1);
        world.ticks = 7;
        world.tick_fraction = 0.5;
        physics3d::init(world, 128, 1);
        assert(world.ticks == 0 && world.tick_fraction == 0 && physics3d::live_handles(world) == 2);
        for i in 2 {
            audio_mix::close(mix);
            physics3d::shutdown(world);
            assert(audio_mix::live_handles(mix) == 0 && physics3d::live_handles(world) == 0);
        }
    }
    print("ok audio and physics");
    var p = net_udp::Predictor { .. };
    let first = net_udp::predict_input(p, -12000, 800, 0);
    let _ = net_udp::predict_input(p, -4200, -1700, 1);
    assert(p.pending.len == 2);
    let predicted = p.state;
    var s = net_udp::EntityState { .. };
    net_udp::step_entity(s, first);
    s.ack_seq = first.seq;
    var wire: u8[>..] = [];
    net_udp::encode_snapshot(1, 1, 0, s, wire);
    var h = net_udp::Header { .. };
    var a = net_udp::EntityState { .. };
    assert(net_udp::decode_snapshot(wire, h, a) && a.pos_x_mm < 0);
    assert(net_udp::reconcile(p, a) && p.pending.len == 1 && p.pending[0].seq == 2);
    assert(p.state.tick == 2 && p.state.digest == predicted.digest && p.state.pos_x_mm == predicted.pos_x_mm);
    assert(!net_udp::reconcile(p, net_udp::EntityState { .. }));
    print("ok signed replay");
    let reset = net_udp::EntityState { epoch: 2, .. };
    assert(net_udp::reconcile(p, reset) && p.pending.len == 0 && p.last_ack == 0);
    assert(!net_udp::reconcile(p, a));
    print("epoch 2: actual=", p.next_seq, " model=", reset.ack_seq + 1);
    assert(p.next_seq == reset.ack_seq + 1);
}
```
