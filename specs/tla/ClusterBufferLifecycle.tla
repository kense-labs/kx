---- MODULE ClusterBufferLifecycle ----
EXTENDS Naturals, FiniteSets

CONSTANTS MaxSubViewports, MaxOps

\* Models Renderer3D baseline cluster handles (2: cluster_buf + cluster_comp) + dynamic SubViewport pairs (color+depth)
VARIABLES ready, clusterHandles, subvp, ops
vars == <<ready, clusterHandles, subvp, ops>>

Init ==
    /\ ready = FALSE
    /\ clusterHandles = 0
    /\ subvp = 0
    /\ ops = 0

InitRenderer ==
    /\ ops < MaxOps
    /\ ~ready
    /\ ready' = TRUE
    /\ clusterHandles' = 2
    /\ subvp' = 0
    /\ ops' = ops + 1

CreateSubViewport ==
    /\ ops < MaxOps
    /\ ready
    /\ subvp < MaxSubViewports
    /\ subvp' = subvp + 1
    /\ ops' = ops + 1
    /\ UNCHANGED <<ready, clusterHandles>>

ReleaseSubViewport ==
    /\ ops < MaxOps
    /\ ready
    /\ subvp > 0
    /\ subvp' = subvp - 1
    /\ ops' = ops + 1
    /\ UNCHANGED <<ready, clusterHandles>>

ShutdownRenderer ==
    /\ ops < MaxOps
    /\ ready
    /\ ready' = FALSE
    /\ clusterHandles' = 0
    /\ subvp' = 0
    /\ ops' = ops + 1

Next ==
    \/ InitRenderer
    \/ CreateSubViewport
    \/ ReleaseSubViewport
    \/ ShutdownRenderer
    \/ (ops = MaxOps /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

TotalHandles == clusterHandles + 2 * subvp

\* Safety Invariants
ZeroLeaksWhenShutdown ==
    (~ready) => (TotalHandles = 0)

BoundedHandles ==
    TotalHandles <= 2 + 2 * MaxSubViewports

HandlesMatchState ==
    ready => (clusterHandles = 2 /\ subvp >= 0 /\ subvp <= MaxSubViewports)
====
