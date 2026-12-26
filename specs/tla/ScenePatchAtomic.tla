-------------------------- MODULE ScenePatchAtomic --------------------------
EXTENDS Integers, FiniteSets

CONSTANTS Nodes
VARIABLES committed, draft, destructive, phase

vars == <<committed, draft, destructive, phase>>

Init ==
    /\ committed = Nodes
    /\ draft = Nodes
    /\ destructive = FALSE
    /\ phase = "idle"

BeginEdit ==
    /\ phase = "idle"
    /\ phase' = "editing"
    /\ draft' = committed
    /\ destructive' = FALSE
    /\ committed' = committed

DropNode(n) ==
    /\ phase = "editing"
    /\ n \in draft
    /\ LET nd == draft \ {n} IN
        /\ draft' = nd
        /\ destructive' = (Cardinality(nd) * 2 < Cardinality(committed))
        /\ committed' = committed
        /\ phase' = "editing"

CommitSafe ==
    /\ phase = "editing"
    /\ ~destructive
    /\ phase' = "committed"
    /\ committed' = draft
    /\ draft' = draft
    /\ destructive' = destructive

RollbackDraft ==
    /\ phase = "editing"
    /\ phase' = "idle"
    /\ draft' = committed
    /\ destructive' = FALSE
    /\ committed' = committed

RestoreBase ==
    /\ phase = "committed"
    /\ phase' = "idle"
    /\ committed' = Nodes
    /\ draft' = Nodes
    /\ destructive' = FALSE

Next ==
    \/ BeginEdit
    \/ \E n \in Nodes : DropNode(n)
    \/ CommitSafe
    \/ RollbackDraft
    \/ RestoreBase

TypeOK ==
    /\ committed \subseteq Nodes
    /\ draft \subseteq Nodes
    /\ destructive \in BOOLEAN
    /\ phase \in {"idle", "editing", "committed"}

PatchSafetyInv ==
    /\ (phase = "committed" => ~destructive)
    /\ (phase = "idle" => draft = committed)

Spec == Init /\ [][Next]_vars
=============================================================================
