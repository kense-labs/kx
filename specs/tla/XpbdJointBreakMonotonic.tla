------------------------ MODULE XpbdJointBreakMonotonic ------------------------
EXTENDS Integers, FiniteSets

CONSTANTS Joints
VARIABLES broken, solvedCount, phase

vars == <<broken, solvedCount, phase>>

Init ==
    /\ broken = {}
    /\ solvedCount = 0
    /\ phase = "idle"

OverstressBreak(j) ==
    /\ phase = "idle"
    /\ j \in Joints \ broken
    /\ broken' = broken \cup {j}
    /\ solvedCount' = 0
    /\ phase' = "idle"

BeginSolve ==
    /\ phase = "idle"
    /\ phase' = "solved"
    /\ broken' = broken
    /\ solvedCount' = Cardinality(Joints \ broken)

FinishStep ==
    /\ phase = "solved"
    /\ phase' = "idle"
    /\ broken' = broken
    /\ solvedCount' = 0

Next ==
    \/ \E j \in Joints : OverstressBreak(j)
    \/ BeginSolve
    \/ FinishStep

TypeOK ==
    /\ broken \subseteq Joints
    /\ solvedCount \in 0..Cardinality(Joints)
    /\ phase \in {"idle", "solved"}

BrokenNeverSolved ==
    (phase = "solved") => (solvedCount = Cardinality(Joints \ broken))

Spec == Init /\ [][Next]_vars
=============================================================================
