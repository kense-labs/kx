---- MODULE AudioBusRouting ----
\* sync: 4ec32337b53c6755caacea02fd2c00c44c4ba063
EXTENDS Integers, FiniteSets

CONSTANTS Buses, MaxOps

\* anchor sendIdx: engine/domain/audio_bus.k:100-157@4ec3233
\* anchor muted: engine/domain/audio_bus.k:123-126@4ec3233
\* anchor solo: engine/domain/audio_bus.k:128-132@4ec3233
\* anchor audible: engine/domain/audio_bus.k:188-205@4ec3233
\* anchor ops: model-only — bounded mixer mutation counter
VARIABLES sendIdx, muted, solo, audible, ops
vars == <<sendIdx, muted, solo, audible, ops>>

RECURSIVE ReachesWith(_, _, _, _)
ReachesWith(cur, target, sTable, k) ==
    IF cur = target THEN TRUE
    ELSE IF k = 0 \/ cur < 0 \/ cur \notin Buses THEN FALSE
    ELSE ReachesWith(sTable[cur], target, sTable, k - 1)

Reaches(a, b) == ReachesWith(a, b, sendIdx, Cardinality(Buses))

RECURSIVE ChainMutedWith(_, _, _, _)
ChainMutedWith(cur, sTable, mTable, k) ==
    IF k = 0 \/ cur < 0 \/ cur \notin Buses THEN FALSE
    ELSE IF mTable[cur] THEN TRUE
    ELSE ChainMutedWith(sTable[cur], sTable, mTable, k - 1)

RECURSIVE ChainSoloWith(_, _, _, _)
ChainSoloWith(cur, sTable, slTable, k) ==
    IF k = 0 \/ cur < 0 \/ cur \notin Buses THEN FALSE
    ELSE IF slTable[cur] THEN TRUE
    ELSE ChainSoloWith(sTable[cur], sTable, slTable, k - 1)

EvalAudible(b, sTable, mTable, slTable) ==
    LET anyS == \E x \in Buses : slTable[x]
        cMute == ChainMutedWith(b, sTable, mTable, Cardinality(Buses))
        cSolo == ChainSoloWith(b, sTable, slTable, Cardinality(Buses))
    IN ~cMute /\ (~anyS \/ cSolo)

Init ==
    /\ sendIdx = [b \in Buses |-> IF b = 0 THEN -1 ELSE 0]
    /\ muted = [b \in Buses |-> FALSE]
    /\ solo = [b \in Buses |-> FALSE]
    /\ audible = [b \in Buses |-> TRUE]
    /\ ops = 0

\* Re-route non-Master bus idx -> target when can_route_bus accepts (no cycles, Master stays sink).
\* anchor SetBusSend: engine/domain/audio_bus.k:136-157@4ec3233
SetBusSend ==
    /\ ops < MaxOps
    /\ \E idx \in Buses, target \in Buses :
         /\ idx # 0
         /\ target # idx
         /\ target # sendIdx[idx]
         /\ ~Reaches(target, idx)
         /\ LET nextSend == [sendIdx EXCEPT ![idx] = target] IN
            /\ sendIdx' = nextSend
            /\ audible' = [b \in Buses |-> EvalAudible(b, nextSend, muted, solo)]
         /\ ops' = ops + 1
    /\ UNCHANGED <<muted, solo>>

\* Toggle mute flag on any bus and refresh effective chain audibility.
\* anchor ToggleMute: engine/domain/audio_bus.k:123-126@4ec3233
\* anchor ToggleMute: engine/domain/audio_bus.k:188-205@4ec3233
ToggleMute ==
    /\ ops < MaxOps
    /\ \E b \in Buses :
         LET nextMuted == [muted EXCEPT ![b] = ~@] IN
         /\ muted' = nextMuted
         /\ audible' = [x \in Buses |-> EvalAudible(x, sendIdx, nextMuted, solo)]
         /\ ops' = ops + 1
    /\ UNCHANGED <<sendIdx, solo>>

\* Toggle solo flag on any bus and refresh global solo + effective chain audibility.
\* anchor ToggleSolo: engine/domain/audio_bus.k:128-132@4ec3233
\* anchor ToggleSolo: engine/domain/audio_bus.k:188-205@4ec3233
ToggleSolo ==
    /\ ops < MaxOps
    /\ \E b \in Buses :
         LET nextSolo == [solo EXCEPT ![b] = ~@] IN
         /\ solo' = nextSolo
         /\ audible' = [x \in Buses |-> EvalAudible(x, sendIdx, muted, nextSolo)]
         /\ ops' = ops + 1
    /\ UNCHANGED <<sendIdx, muted>>

\* Finite termination witness keeping deadlock check enabled.
\* anchor Done: model-only — finite termination witness keeping deadlock check enabled
Done ==
    /\ ops = MaxOps
    /\ UNCHANGED vars

Next == SetBusSend \/ ToggleMute \/ ToggleSolo \/ Done

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ sendIdx \in [Buses -> Buses \cup {-1}]
    /\ muted \in [Buses -> BOOLEAN]
    /\ solo \in [Buses -> BOOLEAN]
    /\ audible \in [Buses -> BOOLEAN]
    /\ ops \in 0..MaxOps

SendGraphAcyclic ==
    \A b \in Buses : ~ReachesWith(sendIdx[b], b, sendIdx, Cardinality(Buses))

MasterSinkOnly ==
    /\ sendIdx[0] = -1
    /\ \A b \in Buses \ {0} : sendIdx[b] \in Buses /\ sendIdx[b] # b /\ Reaches(b, 0)

SoloExcludesNonSolo ==
    LET anyS == \E x \in Buses : solo[x] IN
    \A b \in Buses : audible[b] => (
        /\ ~ChainMutedWith(b, sendIdx, muted, Cardinality(Buses))
        /\ (anyS => ChainSoloWith(b, sendIdx, solo, Cardinality(Buses)))
    )
====
