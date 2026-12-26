----------------------- MODULE StreamSourceUnionInv ------------------------
EXTENDS FiniteSets

CONSTANTS Sources, Cells
VARIABLES fullCov, cellState

vars == <<fullCov, cellState>>

Init ==
    /\ fullCov = [s \in Sources |-> {}]
    /\ cellState = [c \in Cells |-> "unloaded"]

CoverCell(s, c) ==
    /\ s \in Sources
    /\ c \in Cells
    /\ c \notin fullCov[s]
    /\ fullCov' = [fullCov EXCEPT ![s] = @ \union {c}]
    /\ cellState' = [cellState EXCEPT ![c] = "full"]

UncoverCell(s, c) ==
    /\ s \in Sources
    /\ c \in fullCov[s]
    /\ LET ncov == [fullCov EXCEPT ![s] = @ \ {c}] IN
        /\ fullCov' = ncov
        /\ cellState' = [cellState EXCEPT ![c] = IF \E s2 \in Sources : c \in ncov[s2] THEN "full" ELSE "unloaded"]

Next ==
    \/ \E s \in Sources, c \in Cells : CoverCell(s, c)
    \/ \E s \in Sources, c \in Cells : UncoverCell(s, c)

TypeOK ==
    /\ fullCov \in [Sources -> SUBSET Cells]
    /\ cellState \in [Cells -> {"unloaded", "full"}]

UnionSafetyInv ==
    \A c \in Cells : ((\E s \in Sources : c \in fullCov[s]) <=> cellState[c] = "full")

Spec == Init /\ [][Next]_vars
=============================================================================
