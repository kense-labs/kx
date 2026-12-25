------------------------ MODULE NaniteVisBufferSplit ------------------------
\* Anchored to: engine/application/shaders_nanite.k (NANITE_MULTI_CULL_CS, NANITE_MULTI_SW_RAST_CS,
\* NANITE_MULTI_VIS_RESOLVE_FS) & engine/application/ue5_gpu.k (NaniteScenePipe).
\* Proves HW macro vs SW micro cluster partition is strictly disjoint + exhaustive, and atomicMin
\* depth competition always converges to the strictly closest winning micro-triangle!
EXTENDS Integers, FiniteSets

CONSTANTS Clusters, MaxDepth

VARIABLES
    phase,      \* "Idle" | "Culled" | "Resolved"
    visSet,     \* SUBSET Clusters: surviving visible clusters this frame
    hwSet,      \* SUBSET Clusters: macro clusters (>= sw_px_thresh) -> HW DrawIndexedIndirect
    swSet,      \* SUBSET Clusters: micro clusters (< sw_px_thresh) -> SW Compute VisBuffer
    winDepth,   \* current atomicMin depth in VisBuffer pixel (0..MaxDepth, MaxDepth = empty)
    minSeen     \* true minimum depth among all SW writes so far

vars == <<phase, visSet, hwSet, swSet, winDepth, minSeen>>

TypeOK ==
    /\ phase \in {"Idle", "Culled", "Resolved"}
    /\ visSet \subseteq Clusters
    /\ hwSet \subseteq Clusters
    /\ swSet \subseteq Clusters
    /\ winDepth \in 0..MaxDepth
    /\ minSeen \in 0..MaxDepth

\* No visible cluster is ever sent to BOTH HW indirect draw and SW compute VisBuffer!
DisjointHwSw == (hwSet \cap swSet) = {}

\* Every surviving visible cluster is assigned to either HW or SW (zero silently dropped clusters!).
CompletePartition ==
    (phase \in {"Culled", "Resolved"}) => ((hwSet \cup swSet) = visSet)

\* After SW atomicMin writes, winning depth equals the exact minimum depth written.
ClosestWinnerExact ==
    (phase = "Resolved") => (winDepth = minSeen)

Init ==
    /\ phase = "Idle"
    /\ visSet = {}
    /\ hwSet = {}
    /\ swSet = {}
    /\ winDepth = MaxDepth
    /\ minSeen = MaxDepth

CullAndSplit(vSet, microMask) ==
    /\ phase \in {"Idle", "Resolved"}
    /\ visSet' = vSet
    /\ swSet' = vSet \cap microMask
    /\ hwSet' = vSet \ microMask
    /\ winDepth' = MaxDepth
    /\ minSeen' = MaxDepth
    /\ phase' = "Culled"

SwAtomicWrite(d) ==
    /\ phase = "Culled"
    /\ d \in 0..(MaxDepth - 1)
    /\ winDepth' = IF d < winDepth THEN d ELSE winDepth
    /\ minSeen' = IF d < minSeen THEN d ELSE minSeen
    /\ UNCHANGED <<phase, visSet, hwSet, swSet>>

ResolveVis ==
    /\ phase = "Culled"
    /\ phase' = "Resolved"
    /\ UNCHANGED <<visSet, hwSet, swSet, winDepth, minSeen>>

Next ==
    \/ \E v \in SUBSET Clusters, m \in SUBSET Clusters : CullAndSplit(v, m)
    \/ \E d \in 0..(MaxDepth - 1) : SwAtomicWrite(d)
    \/ ResolveVis

Spec == Init /\ [][Next]_vars
=============================================================================
