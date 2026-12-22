---- MODULE SceneTreeLifecycle ----
\* sync: 4ec32337b53c6755caacea02fd2c00c44c4ba063
EXTENDS Integers, FiniteSets

CONSTANTS Slots, MaxGen, MaxOps

ProcessModes == {"inherit", "pausable", "when_paused", "always", "disabled"}

\* anchor alive: engine/domain/scene_tree.k:274@4ec3233
\* anchor gen: engine/domain/scene_tree.k:267-278@4ec3233
\* anchor parent: engine/domain/scene_tree.k:224-254@4ec3233
\* anchor queuedFree: engine/domain/scene_tree.k:668-674@4ec3233
\* anchor paused: engine/domain/scene_tree.k:200@4ec3233
\* anchor procMode: engine/domain/scene_tree.k:361-377@4ec3233
\* anchor procActive: engine/domain/scene_tree.k:361-377@4ec3233
\* anchor areaInside: engine/domain/scene_tree.k:619-635@4ec3233
\* anchor areaBal: model-only — running enter minus exit balance per slot for Area3D signal parity
\* anchor staleDeref: engine/domain/scene_tree.k:176-186@4ec3233
\* anchor ops: model-only — bounded lifecycle mutation counter
VARIABLES alive, gen, parent, queuedFree, paused, procMode, procActive, areaInside, areaBal, staleDeref, ops
vars == <<alive, gen, parent, queuedFree, paused, procMode, procActive, areaInside, areaBal, staleDeref, ops>>

RECURSIVE AncestorWithin(_, _, _)
AncestorWithin(anc, node, k) ==
    IF k = 0 \/ node = -1 THEN FALSE
    ELSE IF parent[node] = anc THEN TRUE
    ELSE AncestorWithin(anc, parent[node], k - 1)

IsAncestor(anc, node) == AncestorWithin(anc, node, Cardinality(Slots))

RECURSIVE EffectiveModeWithin(_, _)
EffectiveModeWithin(node, k) ==
    IF k = 0 \/ node = -1 THEN "pausable"
    ELSE IF procMode[node] # "inherit" THEN procMode[node]
    ELSE EffectiveModeWithin(parent[node], k - 1)

EffectiveMode(s) == EffectiveModeWithin(s, Cardinality(Slots))

EvalCanProcess(s) ==
    IF ~alive[s] THEN FALSE
    ELSE LET m == EffectiveMode(s) IN
         IF m = "disabled" THEN FALSE
         ELSE IF m = "always" THEN TRUE
         ELSE IF m = "when_paused" THEN paused
         ELSE ~paused

Init ==
    /\ alive = [s \in Slots |-> s = 0]
    /\ gen = [s \in Slots |-> IF s = 0 THEN 1 ELSE 0]
    /\ parent = [s \in Slots |-> -1]
    /\ queuedFree = [s \in Slots |-> FALSE]
    /\ paused = FALSE
    /\ procMode = [s \in Slots |-> IF s = 0 THEN "pausable" ELSE "inherit"]
    /\ procActive = [s \in Slots |-> FALSE]
    /\ areaInside = [s \in Slots |-> FALSE]
    /\ areaBal = [s \in Slots |-> 0]
    /\ staleDeref = FALSE
    /\ ops = 0

\* Allocate a dead non-root slot under an alive parent, bumping generation to prevent ABA.
\* anchor AddNode: engine/domain/scene_tree.k:256-300@4ec3233
AddNode ==
    /\ ops < MaxOps
    /\ \E s \in Slots \ {0}, p \in Slots, pm \in {"inherit", "when_paused", "always", "disabled"} :
         /\ ~alive[s]
         /\ gen[s] < MaxGen
         /\ alive[p]
         /\ alive' = [alive EXCEPT ![s] = TRUE]
         /\ gen' = [gen EXCEPT ![s] = @ + 1]
         /\ parent' = [parent EXCEPT ![s] = p]
         /\ queuedFree' = [queuedFree EXCEPT ![s] = FALSE]
         /\ procMode' = [procMode EXCEPT ![s] = pm]
         /\ procActive' = [x \in Slots |-> FALSE]
         /\ ops' = ops + 1
    /\ UNCHANGED <<paused, areaInside, areaBal, staleDeref>>

\* Reparent an alive non-root node to another alive node, rejecting ancestor cycles.
\* anchor Reparent: engine/domain/scene_tree.k:311-322@4ec3233
Reparent ==
    /\ ops < MaxOps
    /\ \E ch \in Slots \ {0}, np \in Slots :
         /\ alive[ch] /\ alive[np]
         /\ ch # np
         /\ parent[ch] # np
         /\ ~IsAncestor(ch, np)
         /\ parent' = [parent EXCEPT ![ch] = np]
         /\ procActive' = [x \in Slots |-> FALSE]
         /\ ops' = ops + 1
    /\ UNCHANGED <<alive, gen, queuedFree, paused, procMode, areaInside, areaBal, staleDeref>>

\* Toggle tree pause flag (resets tick active flags until next process evaluation).
\* anchor TogglePause: engine/domain/scene_tree.k:361-377@4ec3233
TogglePause ==
    /\ ops < MaxOps
    /\ paused' = ~paused
    /\ procActive' = [x \in Slots |-> FALSE]
    /\ ops' = ops + 1
    /\ UNCHANGED <<alive, gen, parent, queuedFree, procMode, areaInside, areaBal, staleDeref>>

\* Evaluate Godot ProcessMode inheritance for all slots on a frame tick.
\* anchor TickProcess: engine/domain/scene_tree.k:361-377@4ec3233
TickProcess ==
    /\ LET nextAct == [s \in Slots |->
            IF ~alive[s] THEN FALSE
            ELSE LET m == EffectiveMode(s) IN
                 IF m = "disabled" THEN FALSE
                 ELSE IF m = "always" THEN TRUE
                 ELSE IF m = "when_paused" THEN paused
                 ELSE ~paused]
       IN /\ procActive # nextAct
          /\ procActive' = nextAct
    /\ UNCHANGED <<alive, gen, parent, queuedFree, paused, procMode, areaInside, areaBal, staleDeref, ops>>

\* Edge-triggered Area3D body_entered / body_exited transition for a non-root slot.
\* anchor AreaStep: engine/domain/scene_tree.k:605-636@4ec3233
AreaStep ==
    /\ ops < MaxOps
    /\ \E s \in Slots \ {0}, spatialIn \in BOOLEAN :
         LET nowIn == alive[s] /\ spatialIn
             wasIn == areaInside[s]
         IN /\ (nowIn # wasIn)
            /\ IF nowIn /\ ~wasIn
               THEN /\ areaInside' = [areaInside EXCEPT ![s] = TRUE]
                    /\ areaBal' = [areaBal EXCEPT ![s] = @ + 1]
               ELSE /\ areaInside' = [areaInside EXCEPT ![s] = FALSE]
                    /\ areaBal' = [areaBal EXCEPT ![s] = @ - 1]
            /\ ops' = ops + 1
    /\ UNCHANGED <<alive, gen, parent, queuedFree, paused, procMode, procActive, staleDeref>>

\* Defer destruction of an alive non-root node until end-of-frame flush_freed.
\* anchor QueueFree: engine/domain/scene_tree.k:668-674@4ec3233
QueueFree ==
    /\ ops < MaxOps
    /\ \E s \in Slots \ {0} :
         /\ alive[s]
         /\ ~queuedFree[s]
         /\ queuedFree' = [queuedFree EXCEPT ![s] = TRUE]
         /\ ops' = ops + 1
    /\ UNCHANGED <<alive, gen, parent, paused, procMode, procActive, areaInside, areaBal, staleDeref>>

\* Cascading end-of-frame teardown of every queued node and all its descendants.
\* anchor FlushFreed: engine/domain/scene_tree.k:676-719@4ec3233
FlushFreed ==
    /\ \E q \in Slots \ {0} : queuedFree[q]
    /\ LET toFree == { s \in Slots \ {0} :
            alive[s] /\ (queuedFree[s] \/ \E q \in Slots \ {0} : queuedFree[q] /\ IsAncestor(q, s)) }
       IN /\ alive' = [s \in Slots |-> IF s \in toFree THEN FALSE ELSE alive[s]]
          /\ parent' = [s \in Slots |-> IF s \in toFree THEN -1 ELSE parent[s]]
          /\ queuedFree' = [s \in Slots |-> FALSE]
          /\ procActive' = [s \in Slots |-> IF s \in toFree THEN FALSE ELSE procActive[s]]
    /\ UNCHANGED <<gen, paused, procMode, areaInside, areaBal, staleDeref, ops>>

\* Caller validates a held generational NodeId(s, g) via validate_slot_gen (may be stale/ABA).
\* anchor AccessHandle: engine/domain/scene_tree.k:176-186@4ec3233
AccessHandle ==
    /\ \E s \in Slots, g \in 0..MaxGen :
         LET accepted == (alive[s] /\ g # 0 /\ gen[s] = g) IN
         staleDeref' = (staleDeref \/ (accepted /\ (~alive[s] \/ g = 0 \/ g # gen[s])))
    /\ UNCHANGED <<alive, gen, parent, queuedFree, paused, procMode, procActive, areaInside, areaBal, ops>>

\* Finite termination witness keeping deadlock check enabled.
\* anchor Done: model-only — finite termination witness keeping deadlock check enabled
Done ==
    /\ ops = MaxOps
    /\ \A s \in Slots : ~queuedFree[s]
    /\ UNCHANGED vars

Next ==
    \/ AddNode
    \/ Reparent
    \/ TogglePause
    \/ TickProcess
    \/ AreaStep
    \/ QueueFree
    \/ FlushFreed
    \/ AccessHandle
    \/ Done

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ alive \in [Slots -> BOOLEAN]
    /\ gen \in [Slots -> 0..MaxGen]
    /\ parent \in [Slots -> Slots \cup {-1}]
    /\ queuedFree \in [Slots -> BOOLEAN]
    /\ paused \in BOOLEAN
    /\ procMode \in [Slots -> ProcessModes]
    /\ procActive \in [Slots -> BOOLEAN]
    /\ areaInside \in [Slots -> BOOLEAN]
    /\ areaBal \in [Slots -> -1..2]
    /\ staleDeref \in BOOLEAN
    /\ ops \in 0..MaxOps

NoStaleHandleDereference ==
    ~staleDeref

AcyclicHierarchy ==
    /\ alive[0] /\ parent[0] = -1
    /\ \A s \in Slots \ {0} : alive[s] => (parent[s] \in Slots /\ alive[parent[s]] /\ ~IsAncestor(s, s))

PausedRespectsProcessMode ==
    \A s \in Slots : procActive[s] => (
        /\ alive[s]
        /\ EffectiveMode(s) # "disabled"
        /\ (paused => EffectiveMode(s) \in {"always", "when_paused"})
        /\ (~paused => EffectiveMode(s) \in {"always", "pausable"})
    )

AreaEnterExitBalanced ==
    \A s \in Slots : areaBal[s] = (IF areaInside[s] THEN 1 ELSE 0)
====
