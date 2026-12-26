------------------------- MODULE NetSecureSession --------------------------
EXTENDS Naturals, FiniteSets

CONSTANTS MaxSeq, WinSize
VARIABLES state, epoch, maxSeen, seen

vars == <<state, epoch, maxSeen, seen>>

Init ==
    /\ state = "active"
    /\ epoch = 1
    /\ maxSeen = 0
    /\ seen = {}

AcceptPacket(s) ==
    /\ state = "active"
    /\ s \in 1..MaxSeq
    /\ s \notin seen
    /\ (s > maxSeen \/ (maxSeen - s < WinSize))
    /\ seen' = seen \union {s}
    /\ maxSeen' = IF s > maxSeen THEN s ELSE maxSeen
    /\ UNCHANGED <<state, epoch>>

BeginTravel ==
    /\ state = "active"
    /\ epoch < 2
    /\ state' = "traveling"
    /\ epoch' = epoch + 1
    /\ maxSeen' = 0
    /\ seen' = {}

FinishTravel ==
    /\ state = "traveling"
    /\ state' = "active"
    /\ UNCHANGED <<epoch, maxSeen, seen>>

Reconnect ==
    /\ state = "active"
    /\ state' = "active"
    /\ epoch' = 1
    /\ maxSeen' = 0
    /\ seen' = {}

Next ==
    \/ \E s \in 1..MaxSeq : AcceptPacket(s)
    \/ BeginTravel
    \/ FinishTravel
    \/ Reconnect

TypeOK ==
    /\ state \in {"active", "traveling"}
    /\ epoch \in 1..2
    /\ maxSeen \in 0..MaxSeq
    /\ seen \subseteq (1..MaxSeq)

NoReplayAccepted ==
    /\ \A x \in seen : x <= maxSeen
    /\ (state = "traveling") => (seen = {} /\ maxSeen = 0)

Spec == Init /\ [][Next]_vars
=============================================================================
