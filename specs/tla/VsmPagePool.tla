---- MODULE VsmPagePool ----
EXTENDS Naturals, FiniteSets

CONSTANTS PhysPages, VirtKeys, MaxOps

VARIABLES owner, dirty, ops
vars == <<owner, dirty, ops>>

Init ==
    /\ owner = [p \in PhysPages |-> 0]
    /\ dirty = [p \in PhysPages |-> FALSE]
    /\ ops = 0

AllocPage(p, vk) ==
    /\ ops < MaxOps
    /\ vk \in VirtKeys
    /\ \A q \in PhysPages : owner[q] # vk
    /\ owner' = [owner EXCEPT ![p] = vk]
    /\ dirty' = [dirty EXCEPT ![p] = TRUE]
    /\ ops' = ops + 1

RenderClean(p) ==
    /\ ops < MaxOps
    /\ owner[p] # 0
    /\ dirty[p]
    /\ dirty' = [dirty EXCEPT ![p] = FALSE]
    /\ ops' = ops + 1
    /\ UNCHANGED owner

InvalidatePage(p) ==
    /\ ops < MaxOps
    /\ owner[p] # 0
    /\ ~dirty[p]
    /\ dirty' = [dirty EXCEPT ![p] = TRUE]
    /\ ops' = ops + 1
    /\ UNCHANGED owner

EvictPage(p) ==
    /\ ops < MaxOps
    /\ owner[p] # 0
    /\ owner' = [owner EXCEPT ![p] = 0]
    /\ dirty' = [dirty EXCEPT ![p] = FALSE]
    /\ ops' = ops + 1

Next ==
    \/ \E p \in PhysPages, vk \in VirtKeys : AllocPage(p, vk)
    \/ \E p \in PhysPages : RenderClean(p)
    \/ \E p \in PhysPages : InvalidatePage(p)
    \/ \E p \in PhysPages : EvictPage(p)
    \/ (ops = MaxOps /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

\* No two distinct physical shadow pages ever alias the same virtual page key!
UniqueVirtOwner ==
    \A p1, p2 \in PhysPages :
        (p1 # p2 /\ owner[p1] # 0) => (owner[p1] # owner[p2])

FreePageNotDirty ==
    \A p \in PhysPages : (owner[p] = 0) => (~dirty[p])
====
