------------------------- MODULE RepGraphBudgetInv -------------------------
EXTENDS Integers, FiniteSets

CONSTANTS Actors, MaxBudget
VARIABLES kind, sent

vars == <<kind, sent>>

Init ==
    /\ kind = [a \in Actors |-> "spatial"]
    /\ sent = {}

SendActor(a) ==
    /\ a \in Actors
    /\ a \notin sent
    /\ kind[a] # "dormant"
    /\ Cardinality(sent) < MaxBudget
    /\ sent' = sent \union {a}
    /\ UNCHANGED kind

SetDormant(a) ==
    /\ a \in Actors
    /\ a \notin sent
    /\ kind[a] # "dormant"
    /\ kind' = [kind EXCEPT ![a] = "dormant"]
    /\ UNCHANGED sent

SetActive(a) ==
    /\ a \in Actors
    /\ kind[a] = "dormant"
    /\ kind' = [kind EXCEPT ![a] = "always"]
    /\ UNCHANGED sent

NextTick ==
    /\ sent # {}
    /\ sent' = {}
    /\ UNCHANGED kind

Next ==
    \/ \E a \in Actors : SendActor(a)
    \/ \E a \in Actors : SetDormant(a)
    \/ \E a \in Actors : SetActive(a)
    \/ NextTick

TypeOK ==
    /\ kind \in [Actors -> {"always", "spatial", "dormant"}]
    /\ sent \subseteq Actors

RepSafetyInv ==
    /\ Cardinality(sent) <= MaxBudget
    /\ \A a \in sent : kind[a] # "dormant"

Spec == Init /\ [][Next]_vars
=============================================================================
