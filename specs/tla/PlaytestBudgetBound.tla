------------------------ MODULE PlaytestBudgetBound ------------------------
EXTENDS Integers

CONSTANTS MaxTicks
VARIABLES ticks, broken, done, passed

vars == <<ticks, broken, done, passed>>

Init ==
    /\ ticks = 0
    /\ broken = 0
    /\ done = FALSE
    /\ passed = FALSE

StepOk ==
    /\ ~done
    /\ ticks < MaxTicks
    /\ ticks' = ticks + 1
    /\ UNCHANGED <<broken, done, passed>>

StepFault ==
    /\ ~done
    /\ ticks < MaxTicks
    /\ broken = 0
    /\ ticks' = ticks + 1
    /\ broken' = 1
    /\ done' = TRUE
    /\ passed' = FALSE

FinishRun ==
    /\ ~done
    /\ ticks > 0
    /\ done' = TRUE
    /\ passed' = (broken = 0)
    /\ UNCHANGED <<ticks, broken>>

Restart ==
    /\ done
    /\ ticks' = 0
    /\ broken' = 0
    /\ done' = FALSE
    /\ passed' = FALSE

Next == StepOk \/ StepFault \/ FinishRun \/ Restart

TypeOK ==
    /\ ticks \in 0..(MaxTicks + 1)
    /\ broken \in 0..1
    /\ done \in BOOLEAN
    /\ passed \in BOOLEAN

BudgetSafetyInv ==
    /\ ticks <= MaxTicks
    /\ (passed => (done /\ broken = 0 /\ ticks > 0))

Spec == Init /\ [][Next]_vars
=============================================================================
