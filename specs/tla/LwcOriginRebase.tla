-------------------------- MODULE LwcOriginRebase ---------------------------
\* Anchored to: engine/domain/world_stream.k (needs_origin_rebase / camera_relative_f32)
\* & engine/interfaces/world_runtime.k (lwc_rebase_instances).
\* Proves atomic floating-origin rebasing across Render + Physics + Streaming subsystems so
\* world-space positions never suffer cross-subsystem origin tearing and camera local offset stays bounded!
EXTENDS Integers

CONSTANTS MaxCoord, Thresh

VARIABLES
    camWorld,       \* f64-modeled integer world coordinate
    renderOrigin,   \* current origin applied to GPU render instances
    physOrigin,     \* current origin applied to Box3D physics island
    streamOrigin,   \* current origin applied to World Partition streamer
    rebasedCount    \* total atomic rebases executed

vars == <<camWorld, renderOrigin, physOrigin, streamOrigin, rebasedCount>>

Abs(x) == IF x < 0 THEN -x ELSE x

TypeOK ==
    /\ camWorld \in 0..MaxCoord
    /\ renderOrigin \in 0..MaxCoord
    /\ physOrigin \in 0..MaxCoord
    /\ streamOrigin \in 0..MaxCoord
    /\ rebasedCount \in 0..20

\* Render, Physics, and World Partition ALWAYS share the exact same atomic floating origin (zero tearing!)
AtomicOriginSync ==
    /\ renderOrigin = physOrigin
    /\ physOrigin = streamOrigin

\* After every camera step + rebase guard, camera local coordinate never drifts beyond Thresh!
LocalOffsetBounded == Abs(camWorld - renderOrigin) <= Thresh

Init ==
    /\ camWorld = 0
    /\ renderOrigin = 0
    /\ physOrigin = 0
    /\ streamOrigin = 0
    /\ rebasedCount = 0

MoveCamera(nextCam) ==
    /\ nextCam \in 0..MaxCoord
    /\ camWorld' = nextCam
    /\ IF Abs(nextCam - renderOrigin) > Thresh
       THEN /\ renderOrigin' = nextCam
            /\ physOrigin' = nextCam
            /\ streamOrigin' = nextCam
            /\ rebasedCount' = IF rebasedCount < 20 THEN rebasedCount + 1 ELSE 20
       ELSE UNCHANGED <<renderOrigin, physOrigin, streamOrigin, rebasedCount>>

Next == \E nc \in 0..MaxCoord : MoveCamera(nc)

Spec == Init /\ [][Next]_vars
=============================================================================
