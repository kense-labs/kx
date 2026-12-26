-------------------------- MODULE MontageNotifyOrder --------------------------
EXTENDS Integers

CONSTANTS MaxTick, NotifyTick
VARIABLES prevT, curT, fired, fireCount

vars == <<prevT, curT, fired, fireCount>>

Init ==
    /\ prevT = 0
    /\ curT = 0
    /\ fired = FALSE
    /\ fireCount = 0

StepAdvance ==
    /\ curT < MaxTick
    /\ LET nxt == curT + 1 IN
        /\ prevT' = curT
        /\ curT' = nxt
        /\ IF (~fired /\ NotifyTick <= nxt)
           THEN /\ fired' = TRUE
                /\ fireCount' = fireCount + 1
           ELSE /\ fired' = fired
                /\ fireCount' = fireCount

Restart ==
    /\ curT = MaxTick
    /\ prevT' = 0
    /\ curT' = 0
    /\ fired' = FALSE
    /\ fireCount' = 0

Next == StepAdvance \/ Restart

TypeOK ==
    /\ prevT \in 0..MaxTick
    /\ curT \in 0..MaxTick
    /\ fired \in BOOLEAN
    /\ fireCount \in 0..2

NotifyOnceInWindow ==
    /\ fireCount <= 1
    /\ (curT < NotifyTick => (~fired /\ fireCount = 0))
    /\ (curT >= NotifyTick => (fired /\ fireCount = 1))

Spec == Init /\ [][Next]_vars
=============================================================================
