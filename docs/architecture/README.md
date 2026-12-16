# KX architecture atlas

[KX](../../README.md) · [English](README.md) · [简体中文](README.zh-CN.md) · [DDD + ECS](../architecture.md)

The top of each sheet groups related responsibilities. Read each numbered workflow from left to right. Blue outlines mark outputs, dashed boxes mark constraints.

| Module | Source | Vector |
| --- | --- | --- |
| [01 · 2D pipeline](#m01) | [interfaces/engine.k](../../engine/interfaces/engine.k) | [SVG](01-engine.svg) |
| [02 · Plugin registration](#m02) | [application/plugins.k](../../engine/application/plugins.k) | [SVG](02-plugins.svg) |
| [03 · Scheduler](#m03) | [application/app.k](../../engine/application/app.k) | [SVG](03-app.svg) |
| [04 · Software rendering](#m04) | [application/sprite.k](../../engine/application/sprite.k) | [SVG](04-sprite.svg) |
| [05 · Entity component system](#m05) | [domain/ecs.k](../../engine/domain/ecs.k) | [SVG](05-ecs.svg) |
| [06 · Motion and collisions](#m06) | [domain/spatial.k](../../engine/domain/spatial.k) | [SVG](06-spatial.svg) |
| [07 · Clip playback](#m07) | [domain/animation.k](../../engine/domain/animation.k) | [SVG](07-animation.svg) |
| [08 · Presentation time](#m08) | [domain/timing.k](../../engine/domain/timing.k) | [SVG](08-timing.svg) |
| [09 · Input and replay](#m09) | [domain/input.k](../../engine/domain/input.k) | [SVG](09-input.svg) |
| [10 · World snapshots](#m10) | [domain/snapshot.k](../../engine/domain/snapshot.k) | [SVG](10-snapshot.svg) |
| [11 · Session lifecycle](#m11) | [domain/session.k](../../engine/domain/session.k) | [SVG](11-session.svg) |
| [12 · Tabular Q-learning](#m12) | [domain/learning.k](../../engine/domain/learning.k) | [SVG](12-learning.svg) |
| [13 · Network and subprocess I/O](#m13) | [infrastructure/transport.k](../../engine/infrastructure/transport.k) | [SVG](13-transport.svg) |

## Engine architecture

![Engine architecture](architecture.svg)

## Frame lifecycle

![Frame lifecycle](frame.svg)

## Record and verify

![Record and verify](workflow.svg)

<a id="m01"></a>

## 01 · 2D pipeline

[interfaces/engine.k](../../engine/interfaces/engine.k) · [SVG](01-engine.svg)

![2D pipeline · The caller owns all four roots. Custom systems receive the worlds without a renderer handle.](01-engine.svg)

<a id="m02"></a>

## 02 · Plugin registration

[application/plugins.k](../../engine/application/plugins.k) · [SVG](02-plugins.svg)

![Plugin registration · Duplicate plugin keys and registration after compilation return false. Sprite registration lives in sprite.k.](02-plugins.svg)

<a id="m03"></a>

## 03 · Scheduler

[application/app.k](../../engine/application/app.k) · [SVG](03-app.svg)

![Scheduler · Systems run serially. Dependencies must stay within a stage. Ties follow registration order.](03-app.svg)

<a id="m04"></a>

## 04 · Software rendering

[application/sprite.k](../../engine/application/sprite.k) · [SVG](04-sprite.svg)

![Software rendering · The renderer skips invalid textures, invalid frames and zero scales. The host presents the pixels.](04-sprite.svg)

<a id="m05"></a>

## 05 · Entity component system

[domain/ecs.k](../../engine/domain/ecs.k) · [SVG](05-ecs.svg)

![Entity component system · Entity 0 holds resources. Each world has 32 component keys. Positive IDs stay unique until reset.](05-ecs.svg)

<a id="m06"></a>

## 06 · Motion and collisions

[domain/spatial.k](../../engine/domain/spatial.k) · [SVG](06-spatial.svg)

![Motion and collisions · The sweep assumes initially separate boxes. It does not resolve rotation or dynamic body impulses.](06-spatial.svg)

<a id="m07"></a>

## 07 · Clip playback

[domain/animation.k](../../engine/domain/animation.k) · [SVG](07-animation.svg)

![Clip playback · A clip advances once per fixed step. Frame counts and ticks per frame must be positive at play time.](07-animation.svg)

<a id="m08"></a>

## 08 · Presentation time

[domain/timing.k](../../engine/domain/timing.k) · [SVG](08-timing.svg)

![Presentation time · These functions map timestamps. They do not pause the simulation or mutate the ECS world.](08-timing.svg)

<a id="m09"></a>

## 09 · Input and replay

[domain/input.k](../../engine/domain/input.k) · [SVG](09-input.svg)

![Input and replay · A host records each frame explicitly. Expired or overwritten ticks cannot be read from history.](09-input.svg)

<a id="m10"></a>

## 10 · World snapshots

[domain/snapshot.k](../../engine/domain/snapshot.k) · [SVG](10-snapshot.svg)

![World snapshots · Save external typed columns, messages, scheduler state and input history separately.](10-snapshot.svg)

<a id="m11"></a>

## 11 · Session lifecycle

[domain/session.k](../../engine/domain/session.k) · [SVG](11-session.svg)

![Session lifecycle · The default step is 50 ms. A seat leaving or timing out returns the room to LOBBY.](11-session.svg)

<a id="m12"></a>

## 12 · Tabular Q-learning

[domain/learning.k](../../engine/domain/learning.k) · [SVG](12-learning.svg)

![Tabular Q-learning · The host defines observations, actions and rewards. Learning rate and discount are both 1.](12-learning.svg)

<a id="m13"></a>

## 13 · Network and subprocess I/O

[infrastructure/transport.k](../../engine/infrastructure/transport.k) · [SVG](13-transport.svg)

![Network and subprocess I/O · One request per connection. A kernel call succeeds only with exit status 0 and nonempty output.](13-transport.svg)
