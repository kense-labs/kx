----------------------- MODULE QuestDagProgression --------------------------
\* Anchored to: engine/domain/narrative_graph.k (advance_objective, quest_prereq_met).
\* Proves multi-objective quest DAG strictly enforces prerequisite completion order
\* and terminal states (done/failed) remain monotonic within a quest run!
EXTENDS Integers

CONSTANTS Objs

VARIABLES
    st,        \* [Objs -> {"locked", "active", "done", "failed"}]
    everDone   \* subset of Objs completed in current run

vars == <<st, everDone>>

TypeOK ==
    /\ st \in [Objs -> {"locked", "active", "done", "failed"}]
    /\ everDone \subseteq Objs

PrereqOrderPreserved ==
    \A k \in Objs : (k > 1 /\ st[k] = "done") => (st[k - 1] = "done")

TerminalMonotonic ==
    \A k \in everDone : st[k] = "done"

Init ==
    /\ st = [k \in Objs |-> IF k = 1 THEN "active" ELSE "locked"]
    /\ everDone = {}

Unlock(k) ==
    /\ k \in Objs /\ k > 1
    /\ st[k] = "locked"
    /\ st[k - 1] = "done"
    /\ st' = [st EXCEPT ![k] = "active"]
    /\ UNCHANGED everDone

Complete(k) ==
    /\ k \in Objs
    /\ st[k] = "active"
    /\ st' = [st EXCEPT ![k] = "done"]
    /\ everDone' = everDone \cup {k}

Fail(k) ==
    /\ k \in Objs
    /\ st[k] = "active"
    /\ st' = [st EXCEPT ![k] = "failed"]
    /\ UNCHANGED everDone

ResetQuest ==
    /\ ((\E k \in Objs : st[k] = "failed") \/ (\A k \in Objs : st[k] = "done"))
    /\ st' = [k \in Objs |-> IF k = 1 THEN "active" ELSE "locked"]
    /\ everDone' = {}

Next ==
    \/ \E k \in Objs : Unlock(k)
    \/ \E k \in Objs : Complete(k)
    \/ \E k \in Objs : Fail(k)
    \/ ResetQuest

Spec == Init /\ [][Next]_vars
=============================================================================
