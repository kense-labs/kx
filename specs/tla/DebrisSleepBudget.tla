------------------------- MODULE DebrisSleepBudget -------------------------
EXTENDS Integers, FiniteSets

CONSTANTS Debris, MaxAwake
VARIABLES state, awakeCount

vars == <<state, awakeCount>>

Init ==
    /\ state = [d \in Debris |-> "free"]
    /\ awakeCount = 0

SpawnDebris(d) ==
    /\ d \in Debris
    /\ state[d] = "free"
    /\ awakeCount < MaxAwake
    /\ state' = [state EXCEPT ![d] = "awake"]
    /\ awakeCount' = awakeCount + 1

EnterSleep(d) ==
    /\ d \in Debris
    /\ state[d] = "awake"
    /\ state' = [state EXCEPT ![d] = "sleeping"]
    /\ awakeCount' = awakeCount - 1

WakeBlast(d) ==
    /\ d \in Debris
    /\ state[d] = "sleeping"
    /\ awakeCount < MaxAwake
    /\ state' = [state EXCEPT ![d] = "awake"]
    /\ awakeCount' = awakeCount + 1

Recycle(d) ==
    /\ d \in Debris
    /\ state[d] = "sleeping"
    /\ state' = [state EXCEPT ![d] = "free"]
    /\ UNCHANGED awakeCount

Next ==
    \/ \E d \in Debris : SpawnDebris(d)
    \/ \E d \in Debris : EnterSleep(d)
    \/ \E d \in Debris : WakeBlast(d)
    \/ \E d \in Debris : Recycle(d)

TypeOK ==
    /\ state \in [Debris -> {"free", "awake", "sleeping"}]
    /\ awakeCount \in 0..Cardinality(Debris)

BudgetInv ==
    /\ awakeCount <= MaxAwake
    /\ awakeCount = Cardinality({d \in Debris : state[d] = "awake"})

Spec == Init /\ [][Next]_vars
=============================================================================
