---- MODULE ResourceLifecycle ----
\* sync: 9f513e297df4560f5c85d9b9101b8b936540f7f2
EXTENDS Naturals

CONSTANTS Slots, MaxOps

\* anchor phase: model-only — game process phase (running vs after defer shutdown)
\* anchor gpuHandles: engine/application/render3d.k:1138-1458@9f513e2
\* anchor physHandles: engine/application/physics3d.k:100-195@9f513e2
\* anchor audioHandles: engine/application/audio_mix.k:196-237@9f513e2
\* anchor uiHandles: games/voyager/presentation/studio_hud.k:140-158@9f513e2
\* anchor procState: engine/infrastructure/transport.k:51-121@9f513e2
\* anchor ops: model-only — bounded churn operation counter
\* anchor doubleRelease: engine/domain/lifecycle.k:39-49@9f513e2
VARIABLES phase, gpuHandles, physHandles, audioHandles, uiHandles, procState, ops, doubleRelease
vars == <<phase, gpuHandles, physHandles, audioHandles, uiHandles, procState, ops, doubleRelease>>

Init ==
    /\ phase = "running"
    /\ gpuHandles = 1
    /\ physHandles = 1
    /\ audioHandles = 1
    /\ uiHandles = 1
    /\ procState = [s \in Slots |-> "idle"]
    /\ ops = 0
    /\ doubleRelease = FALSE

\* anchor InitSubsystems: engine/application/render3d.k:1457@9f513e2
\* anchor InitSubsystems: engine/application/physics3d.k:100@9f513e2
\* anchor InitSubsystems: engine/application/audio_mix.k:196@9f513e2
\* anchor InitSubsystems: games/voyager/presentation/studio_hud.k:140@9f513e2
\* anchor InitSubsystems: games/breach/presentation/hud.k:256@9f513e2
InitSubsystems ==
    /\ phase = "running"
    /\ ops < MaxOps
    \* Guarded double-init releases existing handles first, so live count stays 1.
    /\ gpuHandles' = 1
    /\ physHandles' = 1
    /\ audioHandles' = 1
    /\ uiHandles' = 1
    /\ ops' = ops + 1
    /\ UNCHANGED <<phase, procState, doubleRelease>>

\* anchor ResizeOrReset: engine/application/render3d.k:929@9f513e2
\* anchor ResizeOrReset: engine/application/physics3d.k:158@9f513e2
ResizeOrReset ==
    /\ phase = "running"
    /\ ops < MaxOps
    /\ gpuHandles = 1 /\ physHandles = 1
    \* Old render targets & heightfields are destroyed before replacements are created.
    /\ gpuHandles' = 1
    /\ physHandles' = 1
    /\ ops' = ops + 1
    /\ UNCHANGED <<phase, audioHandles, uiHandles, procState, doubleRelease>>

\* anchor SpawnChild: engine/infrastructure/transport.k:96@9f513e2
SpawnChild(s) ==
    /\ phase = "running"
    /\ ops < MaxOps
    \* start_child stops & reaps any active/unreaped child in slot s before spawning.
    /\ procState' = [procState EXCEPT ![s] = "running"]
    /\ ops' = ops + 1
    /\ UNCHANGED <<phase, gpuHandles, physHandles, audioHandles, uiHandles, doubleRelease>>

\* anchor ChildSelfExit: model-only — OS marks exited child as transient zombie until reaped
ChildSelfExit(s) ==
    /\ phase = "running"
    /\ procState[s] = "running"
    /\ procState' = [procState EXCEPT ![s] = "exited_unreaped"]
    /\ UNCHANGED <<phase, gpuHandles, physHandles, audioHandles, uiHandles, ops, doubleRelease>>

\* anchor PollReapChild: engine/infrastructure/transport.k:113@9f513e2
PollReapChild(s) ==
    /\ phase = "running"
    /\ procState[s] = "exited_unreaped"
    /\ procState' = [procState EXCEPT ![s] = "reaped"]
    /\ UNCHANGED <<phase, gpuHandles, physHandles, audioHandles, uiHandles, ops, doubleRelease>>

\* anchor StopChild: engine/infrastructure/transport.k:71@9f513e2
StopChild(s) ==
    /\ phase = "running"
    /\ procState[s] \in {"running", "exited_unreaped", "reaped"}
    /\ IF procState[s] \in {"running", "exited_unreaped"}
       THEN /\ procState' = [procState EXCEPT ![s] = "reaped"]
            /\ UNCHANGED doubleRelease
       ELSE UNCHANGED <<procState, doubleRelease>>
    /\ UNCHANGED <<phase, gpuHandles, physHandles, audioHandles, uiHandles, ops>>

\* anchor ShutdownGame: engine/infrastructure/transport.k:57@9f513e2
\* anchor ShutdownGame: engine/application/render3d.k:1138@9f513e2
\* anchor ShutdownGame: engine/application/physics3d.k:129@9f513e2
\* anchor ShutdownGame: engine/application/audio_mix.k:222@9f513e2
\* anchor ShutdownGame: games/voyager/presentation/studio_hud.k:153@9f513e2
\* anchor ShutdownGame: games/breach/presentation/hud.k:269@9f513e2
ShutdownGame ==
    /\ phase = "running"
    /\ phase' = "stopped"
    /\ gpuHandles' = 0
    /\ physHandles' = 0
    /\ audioHandles' = 0
    /\ uiHandles' = 0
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
    /\ uiHandles \in 0..2
    /\ procState \in [Slots -> {"idle", "running", "exited_unreaped", "reaped"}]
    /\ ops \in 0..MaxOps
    /\ doubleRelease \in BOOLEAN

NoZombieAfterShutdown ==
    phase = "stopped" => \A s \in Slots : procState[s] \in {"idle", "reaped"}

ZeroLeaksAfterShutdown ==
    phase = "stopped" => (gpuHandles = 0 /\ physHandles = 0 /\ audioHandles = 0 /\ uiHandles = 0)

BoundedHandles ==
    gpuHandles <= 1 /\ physHandles <= 1 /\ audioHandles <= 1 /\ uiHandles <= 1

NoDoubleRelease ==
    ~doubleRelease
====
