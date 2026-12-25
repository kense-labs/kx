---- MODULE ResourceLruEviction ----
EXTENDS Naturals, FiniteSets

CONSTANTS Slots, MaxRef, Budget, MaxOps

VARIABLES alive, refCnt, gen, ops
vars == <<alive, refCnt, gen, ops>>

Init ==
    /\ alive = [s \in Slots |-> FALSE]
    /\ refCnt = [s \in Slots |-> 0]
    /\ gen = [s \in Slots |-> 1]
    /\ ops = 0

LiveCount == Cardinality({s \in Slots : alive[s]})

InternSlot(s) ==
    /\ ops < MaxOps
    /\ ~alive[s]
    /\ alive' = [alive EXCEPT ![s] = TRUE]
    /\ refCnt' = [refCnt EXCEPT ![s] = 1]
    /\ gen' = [gen EXCEPT ![s] = @ + 1]
    /\ ops' = ops + 1

AcquireSlot(s) ==
    /\ ops < MaxOps
    /\ alive[s]
    /\ refCnt[s] < MaxRef
    /\ refCnt' = [refCnt EXCEPT ![s] = @ + 1]
    /\ ops' = ops + 1
    /\ UNCHANGED <<alive, gen>>

ReleaseSlot(s) ==
    /\ ops < MaxOps
    /\ alive[s]
    /\ refCnt[s] > 0
    /\ refCnt' = [refCnt EXCEPT ![s] = @ - 1]
    /\ ops' = ops + 1
    /\ UNCHANGED <<alive, gen>>

EvictSlot(s) ==
    /\ ops < MaxOps
    /\ alive[s]
    /\ refCnt[s] = 0
    /\ LiveCount > Budget
    /\ alive' = [alive EXCEPT ![s] = FALSE]
    /\ ops' = ops + 1
    /\ UNCHANGED <<refCnt, gen>>

Next ==
    \/ \E s \in Slots : InternSlot(s)
    \/ \E s \in Slots : AcquireSlot(s)
    \/ \E s \in Slots : ReleaseSlot(s)
    \/ \E s \in Slots : EvictSlot(s)
    \/ (ops = MaxOps /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

\* Safety Invariants
DeadSlotZeroRefs ==
    \A s \in Slots : (~alive[s]) => (refCnt[s] = 0)

RefCountBounded ==
    \A s \in Slots : refCnt[s] >= 0 /\ refCnt[s] <= MaxRef

GenMonotonic ==
    \A s \in Slots : gen[s] >= 1
====
