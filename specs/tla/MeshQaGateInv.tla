--------------------------- MODULE MeshQaGateInv ----------------------------
EXTENDS Integers

CONSTANTS MaxDefects
VARIABLES state, nonManifold, uvReady

vars == <<state, nonManifold, uvReady>>

Init ==
    /\ state = "editing"
    /\ nonManifold = 1
    /\ uvReady = FALSE

UnwrapUv ==
    /\ state = "editing"
    /\ ~uvReady
    /\ uvReady' = TRUE
    /\ UNCHANGED <<state, nonManifold>>

FixEdge ==
    /\ state = "editing"
    /\ nonManifold > 0
    /\ nonManifold' = nonManifold - 1
    /\ UNCHANGED <<state, uvReady>>

BreakEdge ==
    /\ state = "editing"
    /\ nonManifold < MaxDefects
    /\ nonManifold' = nonManifold + 1
    /\ UNCHANGED <<state, uvReady>>

StartAudit ==
    /\ state = "editing"
    /\ state' = "auditing"
    /\ UNCHANGED <<nonManifold, uvReady>>

PublishAsset ==
    /\ state = "auditing"
    /\ nonManifold = 0
    /\ uvReady
    /\ state' = "published"
    /\ UNCHANGED <<nonManifold, uvReady>>

RejectAsset ==
    /\ state = "auditing"
    /\ (nonManifold > 0 \/ ~uvReady)
    /\ state' = "rejected"
    /\ UNCHANGED <<nonManifold, uvReady>>

ReopenEdit ==
    /\ state \in {"published", "rejected"}
    /\ state' = "editing"
    /\ UNCHANGED <<nonManifold, uvReady>>

Next ==
    \/ UnwrapUv
    \/ FixEdge
    \/ BreakEdge
    \/ StartAudit
    \/ PublishAsset
    \/ RejectAsset
    \/ ReopenEdit

TypeOK ==
    /\ state \in {"editing", "auditing", "published", "rejected"}
    /\ nonManifold \in 0..MaxDefects
    /\ uvReady \in BOOLEAN

QaGateInv ==
    state = "published" => (nonManifold = 0 /\ uvReady)

Spec == Init /\ [][Next]_vars
=============================================================================
