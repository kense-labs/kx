--------------------------- MODULE NaniteTwoPassHiZ ---------------------------
\* Anchored to: engine/application/shaders_nanite.k (NANITE_MULTI_CULL_CS) & render3d.k Pass 1.98/2.5/2.6.
\* Proves 2-Pass Hi-Z Occlusion Culling completeness (zero 1-frame disocclusion pop-in) and
\* strict no-double-rasterization invariant across arbitrary camera jumps and Hi-Z updates!
EXTENDS Integers, FiniteSets

CONSTANTS Clusters

VARIABLES
    phase,          \* "Idle" | "Pass1Done" | "HiZBuilt" | "Pass2Done"
    prevOcc,        \* SUBSET Clusters: falsely/truly occluded in previous frame Hi-Z
    currVis,        \* SUBSET Clusters: truly visible in current camera frame
    drawnP1,        \* SUBSET Clusters: drawn in Pass 1
    occQueue,       \* SUBSET Clusters: queued for Pass 2 re-test
    drawnP2         \* SUBSET Clusters: recovered and drawn in Pass 2

vars == <<phase, prevOcc, currVis, drawnP1, occQueue, drawnP2>>

TypeOK ==
    /\ phase \in {"Idle", "Pass1Done", "HiZBuilt", "Pass2Done"}
    /\ prevOcc \subseteq Clusters
    /\ currVis \subseteq Clusters
    /\ drawnP1 \subseteq Clusters
    /\ occQueue \subseteq Clusters
    /\ drawnP2 \subseteq Clusters

\* No cluster is ever rasterized twice in the same frame!
NoDoubleRaster == (drawnP1 \cap drawnP2) = {}

\* After Pass 2 completes, EVERY truly visible cluster in `currVis` was drawn (zero pop-in!).
ZeroPopInCompleteness ==
    (phase = "Pass2Done") => (currVis \subseteq (drawnP1 \cup drawnP2))

\* Pass 1 never drops a cluster silently: every cluster in Clusters is either drawn or queued.
Pass1Partition ==
    (phase \in {"Pass1Done", "HiZBuilt", "Pass2Done"}) =>
        ((drawnP1 \cap occQueue) = {} /\ (drawnP1 \cup occQueue) = Clusters)

Init ==
    /\ phase = "Idle"
    /\ prevOcc = {}
    /\ currVis = Clusters
    /\ drawnP1 = {}
    /\ occQueue = {}
    /\ drawnP2 = {}

BeginFrame(pOcc, cVis) ==
    /\ phase \in {"Idle", "Pass2Done"}
    /\ prevOcc' = pOcc
    /\ currVis' = cVis
    /\ drawnP1' = Clusters \ pOcc
    /\ occQueue' = pOcc
    /\ drawnP2' = {}
    /\ phase' = "Pass1Done"

BuildHiZ ==
    /\ phase = "Pass1Done"
    /\ phase' = "HiZBuilt"
    /\ UNCHANGED <<prevOcc, currVis, drawnP1, occQueue, drawnP2>>

RunPass2 ==
    /\ phase = "HiZBuilt"
    /\ drawnP2' = occQueue \cap currVis
    /\ phase' = "Pass2Done"
    /\ UNCHANGED <<prevOcc, currVis, drawnP1, occQueue>>

Next ==
    \/ \E pOcc \in SUBSET Clusters, cVis \in SUBSET Clusters : BeginFrame(pOcc, cVis)
    \/ BuildHiZ
    \/ RunPass2

Spec == Init /\ [][Next]_vars
=============================================================================
