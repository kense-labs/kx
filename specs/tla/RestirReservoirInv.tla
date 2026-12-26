------------------------ MODULE RestirReservoirInv ------------------------
EXTENDS Integers

CONSTANTS Lights, MaxHistM
VARIABLES sel, m, wsum

vars == <<sel, m, wsum>>

Init ==
    /\ sel = 0
    /\ m = 0
    /\ wsum = 0

SampleCand(l) ==
    /\ l \in Lights
    /\ m < MaxHistM
    /\ wsum < 12
    /\ sel' = l
    /\ m' = m + 1
    /\ wsum' = wsum + 1

TemporalReuse(l) ==
    /\ l \in Lights
    /\ m > 0
    /\ wsum < 12
    /\ LET nm == IF m + 2 > MaxHistM THEN MaxHistM ELSE m + 2 IN
        /\ sel' = l
        /\ m' = nm
        /\ wsum' = wsum + 1

ResetFrame ==
    /\ m > 0
    /\ sel' = 0
    /\ m' = 0
    /\ wsum' = 0

Next ==
    \/ \E l \in Lights : SampleCand(l) \/ TemporalReuse(l)
    \/ ResetFrame

TypeOK ==
    /\ sel \in (Lights \cup {0})
    /\ m \in 0..(MaxHistM + 2)
    /\ wsum \in 0..12

ReservoirSafetyInv ==
    /\ m <= MaxHistM
    /\ (m = 0 => sel = 0)
    /\ (m > 0 => sel \in Lights)

Spec == Init /\ [][Next]_vars
=============================================================================
