-------------------------- MODULE RdgAsyncBarrier --------------------------
EXTENDS Naturals, FiniteSets

CONSTANTS Res, MaxSteps
VARIABLES ownerQ, state, fenced, step, hazard

Queues == {"gfx", "async"}
vars == <<ownerQ, state, fenced, step, hazard>>

Init ==
    /\ ownerQ = [r \in Res |-> "none"]
    /\ state  = [r \in Res |-> "undef"]
    /\ fenced = [r \in Res |-> FALSE]
    /\ step   = 0
    /\ hazard = FALSE

WritePass(r, q) ==
    /\ step < MaxSteps
    /\ r \in Res /\ q \in Queues
    /\ (ownerQ[r] = "none" \/ ownerQ[r] = q \/ fenced[r])
    /\ ownerQ' = [ownerQ EXCEPT ![r] = q]
    /\ state'  = [state  EXCEPT ![r] = "write"]
    /\ fenced' = [fenced EXCEPT ![r] = FALSE]
    /\ step'   = step + 1
    /\ hazard' = IF (ownerQ[r] # "none" /\ ownerQ[r] # q /\ ~fenced[r]) THEN TRUE ELSE hazard

ReadPass(r, q) ==
    /\ step < MaxSteps
    /\ r \in Res /\ q \in Queues
    /\ state[r] # "undef"
    /\ (ownerQ[r] = q \/ fenced[r])
    /\ ownerQ' = [ownerQ EXCEPT ![r] = q]
    /\ state'  = [state  EXCEPT ![r] = "read"]
    /\ fenced' = [fenced EXCEPT ![r] = FALSE]
    /\ step'   = step + 1
    /\ hazard' = IF (ownerQ[r] # q /\ ~fenced[r]) THEN TRUE ELSE hazard

InsertCrossQueueFence(r) ==
    /\ r \in Res
    /\ ownerQ[r] # "none"
    /\ ~fenced[r]
    /\ fenced' = [fenced EXCEPT ![r] = TRUE]
    /\ UNCHANGED <<ownerQ, state, step, hazard>>

ResetFrame ==
    /\ step = MaxSteps
    /\ ownerQ' = [r \in Res |-> "none"]
    /\ state'  = [r \in Res |-> "undef"]
    /\ fenced' = [r \in Res |-> FALSE]
    /\ step'   = 0
    /\ UNCHANGED hazard

Next ==
    \/ \E r \in Res, q \in Queues : WritePass(r, q)
    \/ \E r \in Res, q \in Queues : ReadPass(r, q)
    \/ \E r \in Res : InsertCrossQueueFence(r)
    \/ ResetFrame

TypeOK ==
    /\ ownerQ \in [Res -> {"none", "gfx", "async"}]
    /\ state  \in [Res -> {"undef", "write", "read"}]
    /\ fenced \in [Res -> BOOLEAN]
    /\ step   \in 0..MaxSteps
    /\ hazard \in BOOLEAN

NoCrossQueueHazard == ~hazard

Spec == Init /\ [][Next]_vars
=============================================================================
