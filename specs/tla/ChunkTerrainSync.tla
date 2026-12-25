---- MODULE ChunkTerrainSync ----
EXTENDS Naturals, FiniteSets

CONSTANTS Chunks, MaxVer

Subsystems == {"render", "physics", "nav", "ai"}

VARIABLES chunkVer, dirty, subVer
vars == <<chunkVer, dirty, subVer>>

Init ==
    /\ chunkVer = [c \in Chunks |-> 0]
    /\ dirty = [c \in Chunks |-> {}]
    /\ subVer = [c \in Chunks |-> [s \in Subsystems |-> 0]]

DeformChunk(c) ==
    /\ chunkVer[c] < MaxVer
    /\ chunkVer' = [chunkVer EXCEPT ![c] = @ + 1]
    /\ dirty' = [dirty EXCEPT ![c] = Subsystems]
    /\ UNCHANGED subVer

ConsumeDirty(c, s) ==
    /\ s \in dirty[c]
    /\ dirty' = [dirty EXCEPT ![c] = @ \ {s}]
    /\ subVer' = [subVer EXCEPT ![c][s] = chunkVer[c]]
    /\ UNCHANGED chunkVer

Next ==
    \/ \E c \in Chunks : DeformChunk(c)
    \/ \E c \in Chunks, s \in Subsystems : ConsumeDirty(c, s)
    \/ ((\A c \in Chunks : chunkVer[c] = MaxVer /\ dirty[c] = {}) /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

\* Safety Invariants
CleanImpliesSynchronized ==
    \A c \in Chunks, s \in Subsystems : ~(s \in dirty[c]) => (subVer[c][s] = chunkVer[c])

SubsystemNeverAhead ==
    \A c \in Chunks, s \in Subsystems : subVer[c][s] <= chunkVer[c]

DirtySubsetValid ==
    \A c \in Chunks : dirty[c] \subseteq Subsystems
====
