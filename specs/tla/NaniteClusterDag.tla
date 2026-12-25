---- MODULE NaniteClusterDag ----
EXTENDS Naturals

CONSTANTS MaxThresh, MidErr, MaxOps

VARIABLES thresh, childSel, parentSel, swQueued, hwDrawn, ops
vars == <<thresh, childSel, parentSel, swQueued, hwDrawn, ops>>

Init ==
    /\ thresh = 0
    /\ childSel = TRUE
    /\ parentSel = FALSE
    /\ swQueued = 0
    /\ hwDrawn = 1
    /\ ops = 0

UpdateCut(t) ==
    /\ ops < MaxOps
    /\ t \in 0..MaxThresh
    /\ thresh' = t
    /\ childSel' = (t < MidErr)
    /\ parentSel' = (t >= MidErr)
    /\ swQueued' = IF t >= MidErr THEN 1 ELSE 0
    /\ hwDrawn' = IF t < MidErr THEN 1 ELSE 0
    /\ ops' = ops + 1

Next ==
    \/ \E t \in 0..MaxThresh : UpdateCut(t)
    \/ (ops = MaxOps /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

\* Watertightness: parent and child NEVER overlap and NEVER leave a crack/hole!
NoOverlap == ~(childSel /\ parentSel)
NoCrack   == childSel \/ parentSel
RouteConsistent == (swQueued + hwDrawn) = 1
====
