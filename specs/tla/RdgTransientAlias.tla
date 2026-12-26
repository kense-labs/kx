------------------------ MODULE RdgTransientAlias ------------------------
EXTENDS Naturals, FiniteSets

CONSTANTS Resources, Slots
VARIABLES alive, owner

vars == <<alive, owner>>

Init ==
    /\ alive = {}
    /\ owner = [s \in Slots |-> 0]

AllocRes(r, s) ==
    /\ r \in Resources
    /\ s \in Slots
    /\ r \notin alive
    /\ owner[s] = 0
    /\ alive' = alive \union {r}
    /\ owner' = [owner EXCEPT ![s] = r]

ReleaseRes(r, s) ==
    /\ r \in alive
    /\ s \in Slots
    /\ owner[s] = r
    /\ alive' = alive \ {r}
    /\ owner' = [owner EXCEPT ![s] = 0]

Next ==
    \/ \E r \in Resources, s \in Slots : AllocRes(r, s)
    \/ \E r \in Resources, s \in Slots : ReleaseRes(r, s)

TypeOK ==
    /\ alive \subseteq Resources
    /\ owner \in [Slots -> Resources \union {0}]

NoAliasingRace ==
    /\ \A s1, s2 \in Slots : (s1 # s2 /\ owner[s1] # 0) => owner[s1] # owner[s2]
    /\ \A s \in Slots : owner[s] # 0 => owner[s] \in alive
    /\ \A r \in alive : \E s \in Slots : owner[s] = r

Spec == Init /\ [][Next]_vars
=============================================================================
