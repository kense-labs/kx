---- MODULE RollbackNetcode ----
EXTENDS Integers

CONSTANTS
    MaxFrame,
    MaxWindow

VARIABLES
    curFrame,
    confirmed,
    remoteConfirmed,
    mispredicted,
    rollbackCount,
    invalidRollback

vars == <<curFrame, confirmed, remoteConfirmed, mispredicted, rollbackCount, invalidRollback>>

Frames == 0..MaxFrame

Init ==
    /\ curFrame = 0
    /\ confirmed = -1
    /\ remoteConfirmed = [f \in Frames |-> FALSE]
    /\ mispredicted = [f \in Frames |-> FALSE]
    /\ rollbackCount = 0
    /\ invalidRollback = FALSE

AdvanceLocal ==
    /\ curFrame <= MaxFrame
    /\ curFrame - (confirmed + 1) < MaxWindow
    /\ curFrame' = curFrame + 1
    /\ UNCHANGED <<confirmed, remoteConfirmed, mispredicted, rollbackCount, invalidRollback>>

ReceiveRemoteMatch(f) ==
    /\ f \in Frames
    /\ f < curFrame
    /\ ~remoteConfirmed[f]
    /\ curFrame - f <= MaxWindow
    /\ remoteConfirmed' = [remoteConfirmed EXCEPT ![f] = TRUE]
    /\ UNCHANGED <<curFrame, confirmed, mispredicted, rollbackCount, invalidRollback>>

ReceiveRemoteMispredict(f) ==
    /\ f \in Frames
    /\ f < curFrame
    /\ ~remoteConfirmed[f]
    /\ curFrame - f <= MaxWindow
    /\ rollbackCount < 4
    /\ remoteConfirmed' = [remoteConfirmed EXCEPT ![f] = TRUE]
    /\ mispredicted' = [mispredicted EXCEPT ![f] = TRUE]
    /\ rollbackCount' = rollbackCount + 1
    /\ invalidRollback' = (curFrame - f > MaxWindow)
    /\ UNCHANGED <<curFrame, confirmed>>

AdvanceConfirmed ==
    /\ confirmed + 1 < curFrame
    /\ confirmed + 1 <= MaxFrame
    /\ remoteConfirmed[confirmed + 1]
    /\ confirmed' = confirmed + 1
    /\ UNCHANGED <<curFrame, remoteConfirmed, mispredicted, rollbackCount, invalidRollback>>

Done ==
    /\ curFrame = MaxFrame + 1
    /\ confirmed = MaxFrame
    /\ UNCHANGED vars

Next ==
    \/ AdvanceLocal
    \/ \E f \in Frames : ReceiveRemoteMatch(f)
    \/ \E f \in Frames : ReceiveRemoteMispredict(f)
    \/ AdvanceConfirmed
    \/ Done

Spec == Init /\ [][Next]_vars

ConfirmedNeverExceedsCurrent == confirmed < curFrame
WindowNeverExceeded == curFrame - (confirmed + 1) <= MaxWindow
ConfirmedFramesActuallyReceived == \A f \in Frames : (f <= confirmed) => remoteConfirmed[f]
NoInvalidRollback == ~invalidRollback

====
