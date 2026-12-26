------------------------- MODULE ControlRigOrderInv -------------------------
EXTENDS Integers

CONSTANTS NumOps
VARIABLES pc, poseCommitted, evalDone

vars == <<pc, poseCommitted, evalDone>>

Init ==
    /\ pc = 0
    /\ poseCommitted = FALSE
    /\ evalDone = FALSE

StepOp ==
    /\ ~poseCommitted
    /\ pc < NumOps
    /\ pc' = pc + 1
    /\ UNCHANGED <<poseCommitted, evalDone>>

CommitPose ==
    /\ ~poseCommitted
    /\ pc = NumOps
    /\ poseCommitted' = TRUE
    /\ evalDone' = (pc = NumOps)
    /\ UNCHANGED pc

BeginNextFrame ==
    /\ poseCommitted
    /\ pc' = 0
    /\ poseCommitted' = FALSE
    /\ evalDone' = FALSE

Next ==
    \/ StepOp
    \/ CommitPose
    \/ BeginNextFrame

TypeOK ==
    /\ pc \in 0..NumOps
    /\ poseCommitted \in BOOLEAN
    /\ evalDone \in BOOLEAN

OrderInv ==
    /\ pc <= NumOps
    /\ (poseCommitted => (pc = NumOps /\ evalDone))

Spec == Init /\ [][Next]_vars
=============================================================================
