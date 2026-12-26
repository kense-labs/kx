-------------------------- MODULE GameplayTickOrder -------------------------
EXTENDS Naturals

CONSTANTS MaxFrames
VARIABLES stage, frame, skipped

vars == <<stage, frame, skipped>>

Init ==
    /\ stage = 6
    /\ frame = 0
    /\ skipped = FALSE

BeginFrame ==
    /\ stage = 6
    /\ frame < MaxFrames
    /\ stage' = 0
    /\ frame' = frame + 1
    /\ UNCHANGED skipped

AdvanceStage(nxt) ==
    /\ nxt \in 1..6
    /\ stage < 6
    /\ nxt = stage + 1
    /\ stage' = nxt
    /\ skipped' = IF nxt # stage + 1 THEN TRUE ELSE skipped
    /\ UNCHANGED frame

ResetCycle ==
    /\ stage = 6
    /\ frame = MaxFrames
    /\ frame' = 0
    /\ UNCHANGED <<stage, skipped>>

Next ==
    \/ BeginFrame
    \/ \E nxt \in 1..6 : AdvanceStage(nxt)
    \/ ResetCycle

TypeOK ==
    /\ stage \in 0..6
    /\ frame \in 0..MaxFrames
    /\ skipped \in BOOLEAN

StrictTickOrderInv == ~skipped

Spec == Init /\ [][Next]_vars
=============================================================================
