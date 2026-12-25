---- MODULE TaskGraphBarrier ----
EXTENDS Naturals, FiniteSets

CONSTANTS Workers, MaxWaves

\* Each worker runs in wave `curWave` with disjoint chunk ownership; barrier advances curWave only when all done.
VARIABLES curWave, state, waveDone, activeCount
vars == <<curWave, state, waveDone, activeCount>>

Init ==
    /\ curWave = 0
    /\ state = [w \in Workers |-> "idle"]
    /\ waveDone = [w \in Workers |-> FALSE]
    /\ activeCount = 0

SpawnWorker(w) ==
    /\ curWave < MaxWaves
    /\ state[w] = "idle"
    /\ ~waveDone[w]
    /\ state' = [state EXCEPT ![w] = "running"]
    /\ activeCount' = activeCount + 1
    /\ UNCHANGED <<curWave, waveDone>>

FinishWorker(w) ==
    /\ state[w] = "running"
    /\ state' = [state EXCEPT ![w] = "idle"]
    /\ waveDone' = [waveDone EXCEPT ![w] = TRUE]
    /\ activeCount' = activeCount - 1
    /\ UNCHANGED curWave

AdvanceWaveBarrier ==
    /\ curWave < MaxWaves
    /\ activeCount = 0
    /\ \A w \in Workers : waveDone[w]
    /\ curWave' = curWave + 1
    /\ waveDone' = [w \in Workers |-> FALSE]
    /\ UNCHANGED <<state, activeCount>>

Next ==
    \/ \E w \in Workers : SpawnWorker(w)
    \/ \E w \in Workers : FinishWorker(w)
    \/ AdvanceWaveBarrier
    \/ (curWave = MaxWaves /\ activeCount = 0 /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

\* Safety Invariants
ActiveCountMatchesRunning ==
    activeCount = Cardinality({w \in Workers : state[w] = "running"})

NoRunningWhenFinished ==
    (curWave = MaxWaves) => (activeCount = 0)

BoundedWave ==
    curWave >= 0 /\ curWave <= MaxWaves

WorkerDoneNotRunning ==
    \A w \in Workers : waveDone[w] => (state[w] = "idle")
====
