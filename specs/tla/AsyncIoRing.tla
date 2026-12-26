---------------------------- MODULE AsyncIoRing -----------------------------
EXTENDS Naturals, FiniteSets

CONSTANTS Slots, MaxInFlight
VARIABLES st, inFlight, badUse

vars == <<st, inFlight, badUse>>

Init ==
    /\ st = [s \in Slots |-> "free"]
    /\ inFlight = 0
    /\ badUse = FALSE

Submit(s) ==
    /\ s \in Slots
    /\ st[s] = "free"
    /\ st' = [st EXCEPT ![s] = "queued"]
    /\ UNCHANGED <<inFlight, badUse>>

Dispatch(s) ==
    /\ s \in Slots
    /\ st[s] = "queued"
    /\ inFlight < MaxInFlight
    /\ st' = [st EXCEPT ![s] = "inflight"]
    /\ inFlight' = inFlight + 1
    /\ UNCHANGED badUse

Complete(s) ==
    /\ s \in Slots
    /\ st[s] = "inflight"
    /\ inFlight > 0
    /\ st' = [st EXCEPT ![s] = "ready"]
    /\ inFlight' = inFlight - 1
    /\ UNCHANGED badUse

Cancel(s) ==
    /\ s \in Slots
    /\ st[s] = "queued"
    /\ st' = [st EXCEPT ![s] = "cancelled"]
    /\ UNCHANGED <<inFlight, badUse>>

ConsumeReady(s) ==
    /\ s \in Slots
    /\ st[s] = "ready"
    /\ st' = [st EXCEPT ![s] = "free"]
    /\ badUse' = IF st[s] = "cancelled" THEN TRUE ELSE badUse
    /\ UNCHANGED inFlight

ReclaimCancelled(s) ==
    /\ s \in Slots
    /\ st[s] = "cancelled"
    /\ st' = [st EXCEPT ![s] = "free"]
    /\ UNCHANGED <<inFlight, badUse>>

Next ==
    \/ \E s \in Slots : Submit(s)
    \/ \E s \in Slots : Dispatch(s)
    \/ \E s \in Slots : Complete(s)
    \/ \E s \in Slots : Cancel(s)
    \/ \E s \in Slots : ConsumeReady(s)
    \/ \E s \in Slots : ReclaimCancelled(s)

TypeOK ==
    /\ st \in [Slots -> {"free", "queued", "inflight", "ready", "cancelled"}]
    /\ inFlight \in 0..MaxInFlight
    /\ badUse \in BOOLEAN

BoundedInFlightInv ==
    /\ inFlight = Cardinality({s \in Slots : st[s] = "inflight"})
    /\ inFlight <= MaxInFlight
    /\ ~badUse

Spec == Init /\ [][Next]_vars
=============================================================================
