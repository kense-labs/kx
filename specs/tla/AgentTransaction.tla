---- MODULE AgentTransaction ----
EXTENDS Naturals

CONSTANTS MaxOps, Vals

\* TX states matching engine/domain/agent_protocol.k: 0=IDLE, 1=DRY_RUNNING, 2=COMMITTED, 3=ROLLED_BACK
VARIABLES txState, worldVal, branchVal, hasBranch, ops
vars == <<txState, worldVal, branchVal, hasBranch, ops>>

Init ==
    /\ txState = 0
    /\ worldVal = 1
    /\ branchVal = 0
    /\ hasBranch = FALSE
    /\ ops = 0

TxBegin ==
    /\ ops < MaxOps
    /\ txState \in {0, 2, 3}
    /\ txState' = 1
    /\ branchVal' = worldVal
    /\ hasBranch' = TRUE
    /\ ops' = ops + 1
    /\ UNCHANGED worldVal

MutateWorld(v) ==
    /\ ops < MaxOps
    /\ v \in Vals
    /\ worldVal' = v
    /\ ops' = ops + 1
    /\ UNCHANGED <<txState, branchVal, hasBranch>>

TxCommit ==
    /\ ops < MaxOps
    /\ txState = 1
    /\ txState' = 2
    /\ branchVal' = 0
    /\ hasBranch' = FALSE
    /\ ops' = ops + 1
    /\ UNCHANGED worldVal

TxRollback ==
    /\ ops < MaxOps
    /\ txState = 1
    /\ hasBranch
    /\ txState' = 3
    /\ worldVal' = branchVal
    /\ branchVal' = 0
    /\ hasBranch' = FALSE
    /\ ops' = ops + 1

Next ==
    \/ TxBegin
    \/ \E v \in Vals : MutateWorld(v)
    \/ TxCommit
    \/ TxRollback
    \/ (ops = MaxOps /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

\* Safety Invariants
ValidTxState == txState \in {0, 1, 2, 3}

BranchMatchesDryRun == (txState = 1) <=> hasBranch

BranchValValidWhenActive == hasBranch => (branchVal \in Vals)

WorldValAlwaysValid == worldVal \in Vals
====
