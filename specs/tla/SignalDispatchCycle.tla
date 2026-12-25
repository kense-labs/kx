---- MODULE SignalDispatchCycle ----
EXTENDS Naturals, FiniteSets

CONSTANTS
    MaxConns,
    MaxDepth,
    MaxDeferred

VARIABLES
    alive,
    oneShot,
    fired,
    emitDepth,
    defCount,
    deadDelivered

vars == <<alive, oneShot, fired, emitDepth, defCount, deadDelivered>>

Slots == 1..MaxConns

Init ==
    /\ alive = [s \in Slots |-> FALSE]
    /\ oneShot = [s \in Slots |-> FALSE]
    /\ fired = [s \in Slots |-> 0]
    /\ emitDepth = 0
    /\ defCount = 0
    /\ deadDelivered = FALSE

Connect(s, os) ==
    /\ ~alive[s]
    /\ alive' = [alive EXCEPT ![s] = TRUE]
    /\ oneShot' = [oneShot EXCEPT ![s] = os]
    /\ fired' = [fired EXCEPT ![s] = 0]
    /\ UNCHANGED <<emitDepth, defCount, deadDelivered>>

Disconnect(s) ==
    /\ alive[s]
    /\ alive' = [alive EXCEPT ![s] = FALSE]
    /\ UNCHANGED <<oneShot, fired, emitDepth, defCount, deadDelivered>>

EmitImmediate(s) ==
    /\ emitDepth < MaxDepth
    /\ alive[s]
    /\ fired[s] < 3
    /\ emitDepth' = emitDepth + 1
    /\ fired' = [fired EXCEPT ![s] = @ + 1]
    /\ alive' = IF oneShot[s] THEN [alive EXCEPT ![s] = FALSE] ELSE alive
    /\ deadDelivered' = ~alive[s]
    /\ UNCHANGED <<oneShot, defCount>>

FinishEmit ==
    /\ emitDepth > 0
    /\ emitDepth' = emitDepth - 1
    /\ UNCHANGED <<alive, oneShot, fired, defCount, deadDelivered>>

QueueDeferred(s) ==
    /\ emitDepth < MaxDepth
    /\ alive[s]
    /\ defCount < MaxDeferred
    /\ defCount' = defCount + 1
    /\ UNCHANGED <<alive, oneShot, fired, emitDepth, deadDelivered>>

FlushDeferred ==
    /\ emitDepth < MaxDepth
    /\ defCount > 0
    /\ defCount' = 0
    /\ UNCHANGED <<alive, oneShot, fired, emitDepth, deadDelivered>>

Next ==
    \/ \E s \in Slots, os \in BOOLEAN : Connect(s, os)
    \/ \E s \in Slots : Disconnect(s)
    \/ \E s \in Slots : EmitImmediate(s)
    \/ FinishEmit
    \/ \E s \in Slots : QueueDeferred(s)
    \/ FlushDeferred

Spec == Init /\ [][Next]_vars

BoundedEmitDepth == emitDepth <= MaxDepth
DeferredQueueBounded == defCount <= MaxDeferred
OneShotNeverDoubleFires == \A s \in Slots : oneShot[s] => fired[s] <= 1
DeadConnNeverDelivered == ~deadDelivered

====
