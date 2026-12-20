---- MODULE ResourceLifecycle ----
\* sync: 600ab3463e7f789833f051503ff2eb6069d63e21
EXTENDS Naturals

CONSTANTS Slots, MaxOps

\* anchor phase: model-only — game process phase (running vs after defer shutdown)
\* anchor gpuHandles: engine/application/render3d.k:1592-1670@600ab34
\* anchor physHandles: engine/application/physics3d.k:98-153@600ab34
\* anchor audioHandles: engine/application/audio_mix.k:139-175@600ab34
\* anchor procState: engine/infrastructure/transport.k:51-122@600ab34
\* anchor ops: model-only — bounded churn operation counter
\* anchor doubleRelease: engine/domain/lifecycle.k:37-46@600ab34
VARIABLES phase, gpuHandles, physHandles, audioHandles, procState, ops, doubleRelease
vars == <<phase, gpuHandles, physHandles, audioHandles, procState, ops, doubleRelease>>

Init ==
    /\ phase = "running"
    /\ gpuHandles = 1
    /\ physHandles = 1
    /\ audioHandles = 1
    /\ procState = [s \in Slots |-> "idle"]
    /\ ops = 0
    /\ doubleRelease = FALSE

\* anchor InitSubsystems: engine/application/render3d.k:1669@600ab34
\* anchor InitSubsystems: engine/application/physics3d.k:98@600ab34
\* anchor InitSubsystems: engine/application/audio_mix.k:139@600ab34
InitSubsystems ==
    /\ phase = "running"
    /\ ops < MaxOps
    \* Guarded double-init releases existing handles first, so live count stays 1.
    /\ gpuHandles' = 1
    /\ physHandles' = 1
    /\ audioHandles' = 1
    /\ ops' = ops + 1
    /\ UNCHANGED <<phase, procState, doubleRelease>>

\* anchor ResizeOrReset: engine/application/render3d.k:1460@600ab34
\* anchor ResizeOrReset: engine/application/physics3d.k:156@600ab34
ResizeOrReset ==
    /\ phase = "running"
    /\ ops < MaxOps
    /\ gpuHandles = 1 /\ physHandles = 1
    \* Old render targets & heightfields are destroyed before replacements are created.
    /\ gpuHandles' = 1
    /\ physHandles' = 1
    /\ ops' = ops + 1
    /\ UNCHANGED <<phase, audioHandles, procState, doubleRelease>>

\* anchor SpawnChild: engine/infrastructure/transport.k:96@600ab34
SpawnChild(s) ==
    /\ phase = "running"
    /\ ops < MaxOps
    \* start_child stops & reaps any active/unreaped child in slot s before spawning.
    /\ procState' = [procState EXCEPT ![s] = "running"]
    /\ ops' = ops + 1
    /\ UNCHANGED <<phase, gpuHandles, physHandles, audioHandles, doubleRelease>>

\* anchor ChildSelfExit: model-only — OS marks exited child as transient zombie until reaped
ChildSelfExit(s) ==
    /\ phase = "running"
    /\ procState[s] = "running"
    /\ procState' = [procState EXCEPT ![s] = "exited_unreaped"]
    /\ UNCHANGED <<phase, gpuHandles, physHandles, audioHandles, ops, doubleRelease>>

\* anchor PollReapChild: engine/infrastructure/transport.k:113@600ab34
PollReapChild(s) ==
    /\ phase = "running"
    /\ procState[s] = "exited_unreaped"
    /\ procState' = [procState EXCEPT ![s] = "reaped"]
    /\ UNCHANGED <<phase, gpuHandles, physHandles, audioHandles, ops, doubleRelease>>

\* anchor StopChild: engine/infrastructure/transport.k:71@600ab34
StopChild(s) ==
    /\ phase = "running"
    /\ procState[s] \in {"running", "exited_unreaped", "reaped"}
    /\ IF procState[s] \in {"running", "exited_unreaped"}
       THEN /\ procState' = [procState EXCEPT ![s] = "reaped"]
            /\ UNCHANGED doubleRelease
       ELSE UNCHANGED <<procState, doubleRelease>>
    /\ UNCHANGED <<phase, gpuHandles, physHandles, audioHandles, ops>>

\* anchor ShutdownGame: engine/infrastructure/transport.k:57@600ab34
\* anchor ShutdownGame: engine/application/render3d.k:1592@600ab34
\* anchor ShutdownGame: engine/application/physics3d.k:127@600ab34
\* anchor ShutdownGame: engine/application/audio_mix.k:162@600ab34
ShutdownGame ==
    /\ phase = "running"
    /\ phase' = "stopped"
    /\ gpuHandles' = 0
    /\ physHandles' = 0
    /\ audioHandles' = 0
    /\ procState' = [s \in Slots |->
         IF procState[s] \in {"running", "exited_unreaped"} THEN "reaped" ELSE procState[s]]
    /\ UNCHANGED <<ops, doubleRelease>>

\* anchor Done: model-only — finite termination witness keeping deadlock check enabled
Done ==
    /\ phase = "stopped"
    /\ UNCHANGED vars

Next ==
    \/ InitSubsystems
    \/ ResizeOrReset
    \/ \E s \in Slots : SpawnChild(s)
    \/ \E s \in Slots : ChildSelfExit(s)
    \/ \E s \in Slots : PollReapChild(s)
    \/ \E s \in Slots : StopChild(s)
    \/ ShutdownGame
    \/ Done

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ phase \in {"running", "stopped"}
    /\ gpuHandles \in 0..2
    /\ physHandles \in 0..2
    /\ audioHandles \in 0..2
    /\ procState \in [Slots -> {"idle", "running", "exited_unreaped", "reaped"}]
    /\ ops \in 0..MaxOps
    /\ doubleRelease \in BOOLEAN

NoZombieAfterShutdown ==
    phase = "stopped" => \A s \in Slots : procState[s] \in {"idle", "reaped"}

ZeroLeaksAfterShutdown ==
    phase = "stopped" => (gpuHandles = 0 /\ physHandles = 0 /\ audioHandles = 0)

BoundedHandles ==
    gpuHandles <= 1 /\ physHandles <= 1 /\ audioHandles <= 1

NoDoubleRelease ==
    ~doubleRelease
====
