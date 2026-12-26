---------------------- MODULE ClothTearConstraint ---------------------------
\* Anchored to: engine/domain/verlet_sim.k (cloth_link_active, step).
\* Proves torn cloth distance constraints stay permanently inactive during a simulation
\* step and the solver NEVER evaluates more links than remain unbroken!
EXTENDS Integers, FiniteSets

CONSTANTS Links

VARIABLES
    broken,       \* subset of Links torn by excessive strain
    solvedCount,  \* number of constraints solved in current frame
    stepDone      \* TRUE once frame PBD solve finished

vars == <<broken, solvedCount, stepDone>>

TypeOK ==
    /\ broken \subseteq Links
    /\ solvedCount \in 0..Cardinality(Links)
    /\ stepDone \in BOOLEAN

SolvedNeverExceedsActive ==
    solvedCount <= Cardinality(Links \ broken)

Init ==
    /\ broken = {}
    /\ solvedCount = 0
    /\ stepDone = FALSE

TearLink(l) ==
    /\ ~stepDone
    /\ l \in Links \ broken
    /\ broken' = broken \cup {l}
    /\ solvedCount' = 0
    /\ UNCHANGED stepDone

SolveActive ==
    /\ ~stepDone
    /\ solvedCount' = Cardinality(Links \ broken)
    /\ stepDone' = TRUE
    /\ UNCHANGED broken

NextFrame ==
    /\ stepDone
    /\ solvedCount' = 0
    /\ stepDone' = FALSE
    /\ UNCHANGED broken

ResetCloth ==
    /\ stepDone
    /\ broken # {}
    /\ broken' = {}
    /\ solvedCount' = 0
    /\ stepDone' = FALSE

Next ==
    \/ \E l \in Links : TearLink(l)
    \/ SolveActive
    \/ NextFrame
    \/ ResetCloth

Spec == Init /\ [][Next]_vars
=============================================================================
