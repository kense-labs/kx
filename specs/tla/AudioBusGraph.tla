---- MODULE AudioBusGraph ----
EXTENDS Naturals

CONSTANTS MaxOps

VARIABLES locked, callbackActive, soundLive, voicePlaying, tornRead, ops
vars == <<locked, callbackActive, soundLive, voicePlaying, tornRead, ops>>

Init ==
    /\ locked = FALSE
    /\ callbackActive = FALSE
    /\ soundLive = TRUE
    /\ voicePlaying = TRUE
    /\ tornRead = FALSE
    /\ ops = 0

CallbackBegin ==
    /\ ops < MaxOps
    /\ ~locked
    /\ ~callbackActive
    /\ locked' = TRUE
    /\ callbackActive' = TRUE
    /\ tornRead' = (voicePlaying /\ ~soundLive)
    /\ ops' = ops + 1
    /\ UNCHANGED <<soundLive, voicePlaying>>

CallbackEnd ==
    /\ ops < MaxOps
    /\ callbackActive
    /\ locked' = FALSE
    /\ callbackActive' = FALSE
    /\ ops' = ops + 1
    /\ UNCHANGED <<soundLive, voicePlaying, tornRead>>

MainReleaseSound ==
    /\ ops < MaxOps
    /\ ~locked
    /\ soundLive
    /\ voicePlaying' = FALSE
    /\ soundLive' = FALSE
    /\ ops' = ops + 1
    /\ UNCHANGED <<locked, callbackActive, tornRead>>

MainRespawnSound ==
    /\ ops < MaxOps
    /\ ~locked
    /\ ~soundLive
    /\ soundLive' = TRUE
    /\ voicePlaying' = TRUE
    /\ ops' = ops + 1
    /\ UNCHANGED <<locked, callbackActive, tornRead>>

Next ==
    \/ CallbackBegin
    \/ CallbackEnd
    \/ MainReleaseSound
    \/ MainRespawnSound
    \/ (ops = MaxOps /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

NoUseAfterFree == ~tornRead
PlayingRequiresLiveSound == voicePlaying => soundLive
====
