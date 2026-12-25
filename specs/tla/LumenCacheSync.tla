---- MODULE LumenCacheSync ----
EXTENDS Naturals

CONSTANTS MaxEpoch, MaxOps

VARIABLES sceneEpoch, sdfEpoch, radEpoch, traceEpoch, ops
vars == <<sceneEpoch, sdfEpoch, radEpoch, traceEpoch, ops>>

Init ==
    /\ sceneEpoch = 1
    /\ sdfEpoch = 1
    /\ radEpoch = 1
    /\ traceEpoch = 1
    /\ ops = 0

MoveClipmapOrScene ==
    /\ ops < MaxOps
    /\ sceneEpoch < MaxEpoch
    /\ sceneEpoch' = sceneEpoch + 1
    /\ ops' = ops + 1
    /\ UNCHANGED <<sdfEpoch, radEpoch, traceEpoch>>

BuildSdfAndRadiance ==
    /\ ops < MaxOps
    /\ sdfEpoch < sceneEpoch
    /\ sdfEpoch' = sceneEpoch
    /\ radEpoch' = sceneEpoch
    /\ ops' = ops + 1
    /\ UNCHANGED <<sceneEpoch, traceEpoch>>

TraceLumenGI ==
    /\ ops < MaxOps
    /\ sdfEpoch = sceneEpoch
    /\ radEpoch = sdfEpoch
    /\ traceEpoch' = sdfEpoch
    /\ ops' = ops + 1
    /\ UNCHANGED <<sceneEpoch, sdfEpoch, radEpoch>>

Next ==
    \/ MoveClipmapOrScene
    \/ BuildSdfAndRadiance
    \/ TraceLumenGI
    \/ (ops = MaxOps /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

SdfRadSynchronized == sdfEpoch = radEpoch
TraceNeverExceedsBuild == traceEpoch <= sdfEpoch /\ sdfEpoch <= sceneEpoch
====
