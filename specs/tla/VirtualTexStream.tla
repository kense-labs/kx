---- MODULE VirtualTexStream ----
EXTENDS Naturals

CONSTANTS MaxBudget, MaxFrames, MaxSlots

VARIABLES frame, uploadsThisFrame, residentCount, totalEvictions
vars == <<frame, uploadsThisFrame, residentCount, totalEvictions>>

Init ==
    /\ frame = 1
    /\ uploadsThisFrame = 0
    /\ residentCount = 0
    /\ totalEvictions = 0

UploadTile ==
    /\ frame <= MaxFrames
    /\ uploadsThisFrame < MaxBudget
    /\ uploadsThisFrame' = uploadsThisFrame + 1
    /\ IF residentCount < MaxSlots
       THEN /\ residentCount' = residentCount + 1
            /\ totalEvictions' = totalEvictions
       ELSE /\ residentCount' = MaxSlots
            /\ totalEvictions' = totalEvictions + 1
    /\ UNCHANGED frame

NextFrame ==
    /\ frame < MaxFrames
    /\ frame' = frame + 1
    /\ uploadsThisFrame' = 0
    /\ UNCHANGED <<residentCount, totalEvictions>>

Next ==
    \/ UploadTile
    \/ NextFrame
    \/ (frame = MaxFrames /\ uploadsThisFrame = MaxBudget /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

UploadBudgetEnforced == uploadsThisFrame <= MaxBudget
ResidentBounded == residentCount <= MaxSlots
====
