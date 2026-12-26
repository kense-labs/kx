------------------------ MODULE GameplayCueRefCount ------------------------
EXTENDS Integers

CONSTANTS MaxRef
VARIABLES refCount, active, activeSpawns

vars == <<refCount, active, activeSpawns>>

Init ==
    /\ refCount = 0
    /\ active = FALSE
    /\ activeSpawns = 0

AddCue ==
    /\ refCount < MaxRef
    /\ refCount' = refCount + 1
    /\ active' = TRUE
    /\ activeSpawns' = IF ~active THEN activeSpawns + 1 ELSE activeSpawns

RemoveCue ==
    /\ refCount > 0
    /\ LET nxt == refCount - 1 IN
        /\ refCount' = nxt
        /\ active' = (nxt > 0)
        /\ activeSpawns' = IF nxt = 0 THEN activeSpawns - 1 ELSE activeSpawns

Next ==
    \/ AddCue
    \/ RemoveCue

TypeOK ==
    /\ refCount \in (-1)..MaxRef
    /\ active \in BOOLEAN
    /\ activeSpawns \in (-1)..2

CueSafetyInv ==
    /\ refCount >= 0
    /\ (active <=> refCount > 0)
    /\ activeSpawns = (IF active THEN 1 ELSE 0)

Spec == Init /\ [][Next]_vars
=============================================================================
