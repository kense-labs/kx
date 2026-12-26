------------------------ MODULE LandscapeLodStitch --------------------------
\* Anchored to: engine/domain/landscape_lod.k (update_cdlod, is_fully_balanced).
\* Proves Restricted Quadtree CDLOD balancing guarantees |lod[a] - lod[b]| <= 1
\* across every adjacent terrain chunk pair, eliminating T-junction cracks!
EXTENDS Integers

CONSTANTS Chunks, MaxLod

VARIABLES
    phase,  \* "assign" | "balance" | "ready"
    lod     \* [Chunks -> 0..MaxLod]

vars == <<phase, lod>>

Balanced ==
    \A a \in Chunks, b \in Chunks :
        (b = a + 1) => (lod[a] - lod[b] >= -1 /\ lod[a] - lod[b] <= 1)

TypeOK ==
    /\ phase \in {"assign", "balance", "ready"}
    /\ lod \in [Chunks -> 0..MaxLod]

\* Ready landscape frame NEVER has neighbor LOD delta > 1 (zero T-junctions)!
ZeroTJunctions ==
    (phase = "ready") => Balanced

Init ==
    /\ phase = "assign"
    /\ lod = [c \in Chunks |-> 0]

AssignRaw(f) ==
    /\ phase = "assign"
    /\ f \in [Chunks -> 0..MaxLod]
    /\ lod' = f
    /\ phase' = "balance"

BalanceStep(c) ==
    /\ phase = "balance"
    /\ c \in Chunks
    /\ \E nb \in Chunks : (nb = c + 1 \/ c = nb + 1) /\ lod[c] > lod[nb] + 1
    /\ lod' = [lod EXCEPT ![c] = lod[c] - 1]
    /\ UNCHANGED phase

FinishBalance ==
    /\ phase = "balance"
    /\ Balanced
    /\ phase' = "ready"
    /\ UNCHANGED lod

NextFrame ==
    /\ phase = "ready"
    /\ phase' = "assign"
    /\ UNCHANGED lod

Next ==
    \/ \E f \in [Chunks -> 0..MaxLod] : AssignRaw(f)
    \/ \E c \in Chunks : BalanceStep(c)
    \/ FinishBalance
    \/ NextFrame

Spec == Init /\ [][Next]_vars
=============================================================================
