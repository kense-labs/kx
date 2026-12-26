------------------------- MODULE TriMeshRefitSafety -------------------------
EXTENDS Integers, FiniteSets

CONSTANTS Verts
VARIABLES dirty, boundsSynced, deformed, lastQueryValid

vars == <<dirty, boundsSynced, deformed, lastQueryValid>>

Init ==
    /\ dirty = FALSE
    /\ boundsSynced = TRUE
    /\ deformed = {}
    /\ lastQueryValid = TRUE

DeformVert(v) ==
    /\ v \in Verts
    /\ dirty' = TRUE
    /\ boundsSynced' = FALSE
    /\ deformed' = deformed \union {v}
    /\ UNCHANGED lastQueryValid

RefitBvh ==
    /\ dirty = TRUE
    /\ dirty' = FALSE
    /\ boundsSynced' = TRUE
    /\ UNCHANGED <<deformed, lastQueryValid>>

QueryRaycast ==
    /\ ~dirty
    /\ lastQueryValid' = boundsSynced
    /\ UNCHANGED <<dirty, boundsSynced, deformed>>

ResetMesh ==
    /\ deformed # {}
    /\ dirty' = FALSE
    /\ boundsSynced' = TRUE
    /\ deformed' = {}
    /\ lastQueryValid' = TRUE

Next ==
    \/ \E v \in Verts : DeformVert(v)
    \/ RefitBvh
    \/ QueryRaycast
    \/ ResetMesh

TypeOK ==
    /\ dirty \in BOOLEAN
    /\ boundsSynced \in BOOLEAN
    /\ deformed \subseteq Verts
    /\ lastQueryValid \in BOOLEAN

RefitSafetyInv ==
    /\ (~dirty => boundsSynced)
    /\ (dirty => ~boundsSynced)
    /\ lastQueryValid

Spec == Init /\ [][Next]_vars
=============================================================================
