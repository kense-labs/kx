---- MODULE WfcPropagation ----
EXTENDS Naturals, FiniteSets

CONSTANTS
    Cells,
    MaxDomain

VARIABLES
    domSize,
    collapsed,
    contradiction,
    done

vars == <<domSize, collapsed, contradiction, done>>

CellIds == 1..Cells

Init ==
    /\ domSize = [c \in CellIds |-> MaxDomain]
    /\ collapsed = [c \in CellIds |-> FALSE]
    /\ contradiction = FALSE
    /\ done = FALSE

CollapseCell(c) ==
    /\ ~done
    /\ ~contradiction
    /\ ~collapsed[c]
    /\ domSize[c] >= 1
    /\ domSize' = [domSize EXCEPT ![c] = 1]
    /\ collapsed' = [collapsed EXCEPT ![c] = TRUE]
    /\ UNCHANGED <<contradiction, done>>

PropagateShrink(c) ==
    /\ ~done
    /\ ~contradiction
    /\ ~collapsed[c]
    /\ domSize[c] > 1
    /\ domSize' = [domSize EXCEPT ![c] = @ - 1]
    /\ UNCHANGED <<collapsed, contradiction, done>>

HitContradiction(c) ==
    /\ ~done
    /\ ~contradiction
    /\ ~collapsed[c]
    /\ domSize[c] >= 1
    /\ domSize' = [domSize EXCEPT ![c] = 0]
    /\ contradiction' = TRUE
    /\ UNCHANGED <<collapsed, done>>

Finish ==
    /\ ~done
    /\ ~contradiction
    /\ \A c \in CellIds : collapsed[c]
    /\ done' = TRUE
    /\ UNCHANGED <<domSize, collapsed, contradiction>>

Terminal ==
    /\ (done \/ contradiction)
    /\ UNCHANGED vars

Next ==
    \/ \E c \in CellIds : CollapseCell(c)
    \/ \E c \in CellIds : PropagateShrink(c)
    \/ \E c \in CellIds : HitContradiction(c)
    \/ Finish
    \/ Terminal

Spec == Init /\ [][Next]_vars

CollapsedHasSingletonDomain == \A c \in CellIds : collapsed[c] => domSize[c] = 1
DoneImpliesNoContradiction == done => (~contradiction /\ \A c \in CellIds : collapsed[c])
ZeroDomainImpliesContradiction == (\E c \in CellIds : domSize[c] = 0) => contradiction

====
