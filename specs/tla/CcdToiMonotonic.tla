-------------------------- MODULE CcdToiMonotonic --------------------------
EXTENDS Integers

CONSTANTS WallPos, StartPos, MaxStep
VARIABLES pos, stepT, halted

vars == <<pos, stepT, halted>>

Init ==
    /\ pos = StartPos
    /\ stepT = 0
    /\ halted = FALSE

SweepMove ==
    /\ ~halted
    /\ stepT < MaxStep
    /\ pos > WallPos + 1
    /\ pos' = pos - 1
    /\ stepT' = stepT + 1
    /\ halted' = FALSE

SweepHitHalt ==
    /\ ~halted
    /\ stepT < MaxStep
    /\ pos = WallPos + 1
    /\ pos' = WallPos
    /\ stepT' = stepT + 1
    /\ halted' = TRUE

ReboundStep ==
    /\ halted
    /\ stepT < MaxStep
    /\ pos' = pos + 1
    /\ stepT' = stepT + 1
    /\ halted' = FALSE

ResetBody ==
    /\ stepT = MaxStep
    /\ pos' = StartPos
    /\ stepT' = 0
    /\ halted' = FALSE

Next == SweepMove \/ SweepHitHalt \/ ReboundStep \/ ResetBody

TypeOK ==
    /\ pos \in 0..StartPos
    /\ stepT \in 0..MaxStep
    /\ halted \in BOOLEAN

NoTunnelInv ==
    pos >= WallPos

Spec == Init /\ [][Next]_vars
=============================================================================
