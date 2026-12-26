---------------------------- MODULE AiAuditGate ----------------------------
EXTENDS Integers

CONSTANTS MaxErrors
VARIABLES phase, errCount

vars == <<phase, errCount>>

Init ==
    /\ phase = "editing"
    /\ errCount = 0

IntroduceBug ==
    /\ phase = "editing"
    /\ errCount < MaxErrors
    /\ errCount' = errCount + 1
    /\ phase' = "editing"

FixBug ==
    /\ phase = "editing"
    /\ errCount > 0
    /\ errCount' = errCount - 1
    /\ phase' = "editing"

CommitTx ==
    /\ phase = "editing"
    /\ errCount = 0
    /\ phase' = "committed"
    /\ errCount' = errCount

RollbackTx ==
    /\ phase = "editing"
    /\ errCount > 0
    /\ phase' = "rolled_back"
    /\ errCount' = 0

ResetSession ==
    /\ phase \in {"committed", "rolled_back"}
    /\ phase' = "editing"
    /\ errCount' = 0

Next == IntroduceBug \/ FixBug \/ CommitTx \/ RollbackTx \/ ResetSession

TypeOK ==
    /\ phase \in {"editing", "committed", "rolled_back"}
    /\ errCount \in 0..MaxErrors

AuditGateInv ==
    (phase = "committed") => (errCount = 0)

Spec == Init /\ [][Next]_vars
=============================================================================
