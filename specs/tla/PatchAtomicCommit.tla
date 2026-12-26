-------------------------- MODULE PatchAtomicCommit --------------------------
EXTENDS Integers

CONSTANTS NeedChunks
VARIABLES phase, activeVer, lkgVer, targetVer, verified, corrupt

vars == <<phase, activeVer, lkgVer, targetVer, verified, corrupt>>

Init ==
    /\ phase = "idle"
    /\ activeVer = 1
    /\ lkgVer = 1
    /\ targetVer = 1
    /\ verified = 0
    /\ corrupt = FALSE

BeginStage ==
    /\ phase = "idle"
    /\ activeVer < 3
    /\ phase' = "staging"
    /\ targetVer' = activeVer + 1
    /\ verified' = 0
    /\ corrupt' = FALSE
    /\ UNCHANGED <<activeVer, lkgVer>>

VerifyChunkOk ==
    /\ phase = "staging"
    /\ ~corrupt
    /\ verified < NeedChunks
    /\ verified' = verified + 1
    /\ UNCHANGED <<phase, activeVer, lkgVer, targetVer, corrupt>>

DetectCorrupt ==
    /\ phase = "staging"
    /\ ~corrupt
    /\ corrupt' = TRUE
    /\ UNCHANGED <<phase, activeVer, lkgVer, targetVer, verified>>

CommitPatch ==
    /\ phase = "staging"
    /\ ~corrupt /\ verified = NeedChunks
    /\ phase' = "committed"
    /\ activeVer' = targetVer
    /\ lkgVer' = targetVer
    /\ UNCHANGED <<targetVer, verified, corrupt>>

RollbackPatch ==
    /\ phase = "staging"
    /\ (corrupt \/ verified < NeedChunks)
    /\ phase' = "idle"
    /\ activeVer' = lkgVer
    /\ verified' = 0
    /\ corrupt' = FALSE
    /\ UNCHANGED <<lkgVer, targetVer>>

FinishCycle ==
    /\ phase = "committed"
    /\ phase' = "idle"
    /\ activeVer' = IF activeVer = 3 THEN 1 ELSE activeVer
    /\ lkgVer' = IF activeVer = 3 THEN 1 ELSE lkgVer
    /\ targetVer' = IF activeVer = 3 THEN 1 ELSE targetVer
    /\ verified' = 0
    /\ corrupt' = FALSE

Next ==
    \/ BeginStage
    \/ VerifyChunkOk
    \/ DetectCorrupt
    \/ CommitPatch
    \/ RollbackPatch
    \/ FinishCycle

TypeOK ==
    /\ phase \in {"idle", "staging", "committed"}
    /\ activeVer \in 1..3
    /\ lkgVer \in 1..3
    /\ targetVer \in 1..3
    /\ verified \in 0..NeedChunks
    /\ corrupt \in BOOLEAN

AtomicSafetyInv ==
    /\ (phase = "committed" => (~corrupt /\ verified = NeedChunks /\ activeVer = targetVer))
    /\ (phase = "staging" => activeVer = lkgVer)
    /\ (phase = "idle" => activeVer = lkgVer)

Spec == Init /\ [][Next]_vars
=============================================================================
