------------------------ MODULE MovieQueueLifecycle ------------------------
EXTENDS Integers

CONSTANTS WarmupReq, TotalFrames
VARIABLES state, warmupDone, emittedFrames

vars == <<state, warmupDone, emittedFrames>>

Init ==
    /\ state = "queued"
    /\ warmupDone = 0
    /\ emittedFrames = 0

StartWarmup ==
    /\ state = "queued"
    /\ state' = "warmup"
    /\ UNCHANGED <<warmupDone, emittedFrames>>

StepWarmup ==
    /\ state = "warmup"
    /\ warmupDone < WarmupReq
    /\ warmupDone' = warmupDone + 1
    /\ state' = IF warmupDone + 1 = WarmupReq THEN "rendering" ELSE "warmup"
    /\ UNCHANGED emittedFrames

EmitFrame ==
    /\ state = "rendering"
    /\ emittedFrames < TotalFrames
    /\ emittedFrames' = emittedFrames + 1
    /\ state' = IF emittedFrames + 1 = TotalFrames THEN "done" ELSE "rendering"
    /\ UNCHANGED warmupDone

CancelJob ==
    /\ state \in {"queued", "warmup", "rendering"}
    /\ state' = "cancelled"
    /\ UNCHANGED <<warmupDone, emittedFrames>>

ResetJob ==
    /\ state \in {"done", "cancelled"}
    /\ state' = "queued"
    /\ warmupDone' = 0
    /\ emittedFrames' = 0

Next ==
    \/ StartWarmup
    \/ StepWarmup
    \/ EmitFrame
    \/ CancelJob
    \/ ResetJob

TypeOK ==
    /\ state \in {"queued", "warmup", "rendering", "done", "cancelled"}
    /\ warmupDone \in 0..WarmupReq
    /\ emittedFrames \in 0..TotalFrames

QueueSafetyInv ==
    /\ (emittedFrames > 0 => warmupDone >= WarmupReq)
    /\ (state = "done" => emittedFrames = TotalFrames)

Spec == Init /\ [][Next]_vars
=============================================================================
