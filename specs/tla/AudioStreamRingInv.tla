------------------------- MODULE AudioStreamRingInv -------------------------
EXTENDS Integers

CONSTANTS Cap
VARIABLES readPos, writePos, count, underruns

vars == <<readPos, writePos, count, underruns>>

Init ==
    /\ readPos = 0
    /\ writePos = 0
    /\ count = 0
    /\ underruns = 0

PushSample ==
    /\ count < Cap
    /\ writePos' = (writePos + 1) % Cap
    /\ count' = count + 1
    /\ UNCHANGED <<readPos, underruns>>

PullSample ==
    /\ count > 0
    /\ readPos' = (readPos + 1) % Cap
    /\ count' = count - 1
    /\ UNCHANGED <<writePos, underruns>>

PullUnderrun ==
    /\ count = 0
    /\ underruns' = IF underruns < 2 THEN underruns + 1 ELSE underruns
    /\ UNCHANGED <<readPos, writePos, count>>

Next ==
    \/ PushSample
    \/ PullSample
    \/ PullUnderrun

TypeOK ==
    /\ readPos \in 0..(Cap - 1)
    /\ writePos \in 0..(Cap - 1)
    /\ count \in (-1)..Cap
    /\ underruns \in 0..2

RingBufferInv ==
    /\ count >= 0
    /\ count <= Cap
    /\ writePos = (readPos + count) % Cap

Spec == Init /\ [][Next]_vars
=============================================================================
