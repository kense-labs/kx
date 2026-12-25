---- MODULE AnimStateMachine ----
EXTENDS Naturals

CONSTANTS
    StateCount,
    MaxBlendSteps

VARIABLES
    activeState,
    targetState,
    inTransition,
    isAtomic,
    blendStep,
    atomicInterrupted

vars == <<activeState, targetState, inTransition, isAtomic, blendStep, atomicInterrupted>>

States == 0..(StateCount - 1)

Init ==
    /\ activeState = 0
    /\ targetState = 0
    /\ inTransition = FALSE
    /\ isAtomic = FALSE
    /\ blendStep = 0
    /\ atomicInterrupted = FALSE

StartTransition(toS, atom) ==
    /\ ~inTransition
    /\ toS \in States
    /\ toS # activeState
    /\ targetState' = toS
    /\ inTransition' = TRUE
    /\ isAtomic' = atom
    /\ blendStep' = 0
    /\ UNCHANGED <<activeState, atomicInterrupted>>

InterruptTransition(toS, atom) ==
    /\ inTransition
    /\ ~isAtomic
    /\ toS \in States
    /\ toS # activeState
    /\ toS # targetState
    /\ targetState' = toS
    /\ isAtomic' = atom
    /\ blendStep' = 0
    /\ atomicInterrupted' = isAtomic
    /\ UNCHANGED <<activeState, inTransition>>

StepTransition ==
    /\ inTransition
    /\ blendStep < MaxBlendSteps
    /\ blendStep' = blendStep + 1
    /\ UNCHANGED <<activeState, targetState, inTransition, isAtomic, atomicInterrupted>>

CompleteTransition ==
    /\ inTransition
    /\ blendStep = MaxBlendSteps
    /\ activeState' = targetState
    /\ inTransition' = FALSE
    /\ isAtomic' = FALSE
    /\ blendStep' = 0
    /\ UNCHANGED <<targetState, atomicInterrupted>>

Next ==
    \/ \E s \in States, a \in BOOLEAN : StartTransition(s, a)
    \/ \E s \in States, a \in BOOLEAN : InterruptTransition(s, a)
    \/ StepTransition
    \/ CompleteTransition

Spec == Init /\ [][Next]_vars

ActiveStateValid == activeState \in States
TargetValidWhenTransitioning == inTransition => (targetState \in States /\ targetState # activeState)
BlendProgressBounded == blendStep <= MaxBlendSteps
AtomicNeverInterrupted == ~atomicInterrupted

====
