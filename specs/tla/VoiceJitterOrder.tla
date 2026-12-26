-------------------------- MODULE VoiceJitterOrder --------------------------
EXTENDS Integers, FiniteSets

CONSTANTS MaxSeq, Cap
VARIABLES buf, playSeq, lastPlayed

vars == <<buf, playSeq, lastPlayed>>

Init ==
    /\ buf = {}
    /\ playSeq = 1
    /\ lastPlayed = 0

RecvPacket(s) ==
    /\ s \in 1..MaxSeq
    /\ s >= playSeq /\ s < playSeq + Cap
    /\ s \notin buf
    /\ buf' = buf \cup {s}
    /\ playSeq' = playSeq
    /\ lastPlayed' = lastPlayed

PopOrdered ==
    /\ playSeq <= MaxSeq
    /\ playSeq \in buf
    /\ buf' = buf \ {playSeq}
    /\ lastPlayed' = playSeq
    /\ playSeq' = playSeq + 1

PopPlc ==
    /\ playSeq <= MaxSeq
    /\ playSeq \notin buf
    /\ buf' = buf
    /\ lastPlayed' = playSeq
    /\ playSeq' = playSeq + 1

ResetStream ==
    /\ playSeq > MaxSeq
    /\ buf' = {}
    /\ playSeq' = 1
    /\ lastPlayed' = 0

Next ==
    \/ \E s \in 1..MaxSeq : RecvPacket(s)
    \/ PopOrdered
    \/ PopPlc
    \/ ResetStream

TypeOK ==
    /\ buf \subseteq (1..MaxSeq)
    /\ playSeq \in 1..(MaxSeq + 1)
    /\ lastPlayed \in 0..MaxSeq

OrderedWindowInv ==
    /\ Cardinality(buf) <= Cap
    /\ \A x \in buf : (x >= playSeq /\ x < playSeq + Cap)
    /\ lastPlayed = playSeq - 1

Spec == Init /\ [][Next]_vars
=============================================================================
