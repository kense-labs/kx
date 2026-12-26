----------------------- MODULE StateTreeTransition --------------------------
\* Anchored to: engine/domain/state_tree.k (select_target_state, tick).
\* Proves UE5 StateTree hierarchical evaluation only activates eligible states
\* and strictly enforces Exit-Before-Enter transition lifecycle ordering!
EXTENDS Integers

CONSTANTS States

VARIABLES
    phase,      \* "idle" | "exiting" | "entering"
    active,     \* 0 (none) or current state in States
    target,     \* 0 or next state in States
    eligible,   \* subset of States passing enter-condition gate
    exitedOld   \* TRUE once previous active state has executed Exit

vars == <<phase, active, target, eligible, exitedOld>>

TypeOK ==
    /\ phase \in {"idle", "exiting", "entering"}
    /\ active \in States \cup {0}
    /\ target \in States \cup {0}
    /\ eligible \subseteq States
    /\ exitedOld \in BOOLEAN

\* Active state ALWAYS satisfies current condition mask!
ActiveMeetsCondition ==
    (phase = "idle" /\ active # 0) => (active \in eligible)

\* Entering a new state ONLY happens after any previous active state exited!
ExitStrictlyBeforeEnter ==
    (phase = "entering") => (exitedOld /\ active = 0)

Init ==
    /\ phase = "idle"
    /\ active = 0
    /\ target = 0
    /\ eligible = {}
    /\ exitedOld = TRUE

BeginTransition(E, tgt) ==
    /\ phase = "idle"
    /\ E \subseteq States
    /\ tgt \in E
    /\ tgt # active
    /\ eligible' = E
    /\ target' = tgt
    /\ exitedOld' = (active = 0)
    /\ phase' = IF active # 0 THEN "exiting" ELSE "entering"
    /\ UNCHANGED active

ExitOldState ==
    /\ phase = "exiting"
    /\ active # 0
    /\ active' = 0
    /\ exitedOld' = TRUE
    /\ phase' = "entering"
    /\ UNCHANGED <<target, eligible>>

EnterNewState ==
    /\ phase = "entering"
    /\ exitedOld = TRUE
    /\ target \in eligible
    /\ active' = target
    /\ phase' = "idle"
    /\ UNCHANGED <<target, eligible, exitedOld>>

DeactivateAll ==
    /\ phase = "idle"
    /\ active # 0
    /\ active' = 0
    /\ target' = 0
    /\ eligible' = {}
    /\ exitedOld' = TRUE
    /\ UNCHANGED phase

Next ==
    \/ \E E \in SUBSET States, tgt \in States : BeginTransition(E, tgt)
    \/ ExitOldState
    \/ EnterNewState
    \/ DeactivateAll

Spec == Init /\ [][Next]_vars
=============================================================================
