---- MODULE InterestReplication ----
EXTENDS Naturals

CONSTANTS
    EntityCount,
    Budget,
    MaxTicks

VARIABLES
    tick,
    prio,
    usedBytes,
    sentThisTick,
    budgetViolated

vars == <<tick, prio, usedBytes, sentThisTick, budgetViolated>>

Entities == 1..EntityCount
Cost == 1

Init ==
    /\ tick = 0
    /\ prio = [e \in Entities |-> 1]
    /\ usedBytes = 0
    /\ sentThisTick = [e \in Entities |-> FALSE]
    /\ budgetViolated = FALSE

SendHighest(e) ==
    /\ tick < MaxTicks
    /\ ~sentThisTick[e]
    /\ usedBytes + Cost <= Budget
    /\ \A other \in Entities : (~sentThisTick[other]) => (prio[e] >= prio[other])
    /\ usedBytes' = usedBytes + Cost
    /\ sentThisTick' = [sentThisTick EXCEPT ![e] = TRUE]
    /\ prio' = [prio EXCEPT ![e] = 0]
    /\ UNCHANGED <<tick, budgetViolated>>

EndTick ==
    /\ tick < MaxTicks
    /\ (usedBytes + Cost > Budget \/ \A e \in Entities : sentThisTick[e])
    /\ tick' = tick + 1
    /\ usedBytes' = 0
    /\ sentThisTick' = [e \in Entities |-> FALSE]
    /\ prio' = [e \in Entities |-> prio[e] + 1]
    /\ UNCHANGED <<budgetViolated>>

Done ==
    /\ tick = MaxTicks
    /\ UNCHANGED vars

Next ==
    \/ \E e \in Entities : SendHighest(e)
    \/ EndTick
    \/ Done

Spec == Init /\ [][Next]_vars

PacketWithinBudget == usedBytes <= Budget /\ ~budgetViolated
SentEntityZeroPrio == \A e \in Entities : sentThisTick[e] => prio[e] = 0
StarvationFreeBound == \A e \in Entities : prio[e] <= EntityCount + 1

====
