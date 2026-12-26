------------------------ MODULE AssetResidencyBudget ------------------------
EXTENDS Integers, FiniteSets

CONSTANTS Pages, MaxVram
VARIABLES resident, pinned, usedVram

vars == <<resident, pinned, usedVram>>

Init ==
    /\ resident = {}
    /\ pinned = {}
    /\ usedVram = 0

LoadPage(p) ==
    /\ p \in Pages
    /\ p \notin resident
    /\ usedVram + 1 <= MaxVram
    /\ resident' = resident \union {p}
    /\ usedVram' = usedVram + 1
    /\ UNCHANGED pinned

PinPage(p) ==
    /\ p \in resident
    /\ p \notin pinned
    /\ pinned' = pinned \union {p}
    /\ UNCHANGED <<resident, usedVram>>

UnpinPage(p) ==
    /\ p \in pinned
    /\ pinned' = pinned \ {p}
    /\ UNCHANGED <<resident, usedVram>>

EvictPage(p) ==
    /\ p \in resident
    /\ p \notin pinned
    /\ resident' = resident \ {p}
    /\ usedVram' = usedVram - 1
    /\ UNCHANGED pinned

Next ==
    \/ \E p \in Pages : LoadPage(p)
    \/ \E p \in Pages : PinPage(p)
    \/ \E p \in Pages : UnpinPage(p)
    \/ \E p \in Pages : EvictPage(p)

TypeOK ==
    /\ resident \subseteq Pages
    /\ pinned \subseteq Pages
    /\ usedVram \in 0..(MaxVram + 1)

ResidencySafetyInv ==
    /\ usedVram <= MaxVram
    /\ usedVram = Cardinality(resident)
    /\ pinned \subseteq resident

Spec == Init /\ [][Next]_vars
=============================================================================
