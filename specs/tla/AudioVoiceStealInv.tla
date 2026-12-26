------------------------ MODULE AudioVoiceStealInv -------------------------
EXTENDS Integers, FiniteSets

CONSTANTS Voices, MaxVoices
VARIABLES active, activeCount

vars == <<active, activeCount>>

Init ==
    /\ active = {}
    /\ activeCount = 0

PlayFree(v) ==
    /\ v \in Voices
    /\ v \notin active
    /\ activeCount < MaxVoices
    /\ active' = active \union {v}
    /\ activeCount' = activeCount + 1

StealVoice(v, old) ==
    /\ v \in Voices
    /\ v \notin active
    /\ old \in active
    /\ activeCount = MaxVoices
    /\ active' = (active \ {old}) \union {v}
    /\ UNCHANGED activeCount

StopVoice(v) ==
    /\ v \in active
    /\ active' = active \ {v}
    /\ activeCount' = activeCount - 1

Next ==
    \/ \E v \in Voices : PlayFree(v)
    \/ \E v \in Voices, old \in Voices : StealVoice(v, old)
    \/ \E v \in Voices : StopVoice(v)

TypeOK ==
    /\ active \subseteq Voices
    /\ activeCount \in 0..Cardinality(Voices)

VoiceLimitInv ==
    /\ activeCount <= MaxVoices
    /\ activeCount = Cardinality(active)

Spec == Init /\ [][Next]_vars
=============================================================================
