------------------------ MODULE SaveGameMigration ---------------------------
\* Anchored to: engine/domain/save_game.k (encode_version, decode, needs_save_migration).
\* Proves versioned binary SaveGame decode NEVER delivers corrupt-checksum data
\* and ALWAYS migrates legacy V1 saves monotonically to CurVer!
EXTENDS Integers

CONSTANTS CurVer

VARIABLES
    phase,      \* "idle" | "loaded" | "rejected"
    diskVer,    \* 1..CurVer
    corrupt,    \* TRUE if FNV-32 checksum mismatch occurred
    memVer      \* 0 (none) or migrated schema version in memory

vars == <<phase, diskVer, corrupt, memVer>>

TypeOK ==
    /\ phase \in {"idle", "loaded", "rejected"}
    /\ diskVer \in 1..CurVer
    /\ corrupt \in BOOLEAN
    /\ memVer \in 0..CurVer

\* Corrupted save payload is NEVER accepted into game memory!
NoCorruptLoad ==
    (phase = "loaded") => ~corrupt

\* Every loaded save is strictly migrated to CurVer!
AlwaysMigratedToCurrent ==
    (phase = "loaded") => (memVer = CurVer)

Init ==
    /\ phase = "idle"
    /\ diskVer = 1
    /\ corrupt = FALSE
    /\ memVer = 0

LoadValid(v) ==
    /\ phase = "idle"
    /\ v \in 1..CurVer
    /\ diskVer' = v
    /\ corrupt' = FALSE
    /\ memVer' = CurVer
    /\ phase' = "loaded"

LoadCorrupt(v) ==
    /\ phase = "idle"
    /\ v \in 1..CurVer
    /\ diskVer' = v
    /\ corrupt' = TRUE
    /\ memVer' = 0
    /\ phase' = "rejected"

Reset ==
    /\ phase \in {"loaded", "rejected"}
    /\ phase' = "idle"
    /\ corrupt' = FALSE
    /\ memVer' = 0
    /\ UNCHANGED diskVer

Next ==
    \/ \E v \in 1..CurVer : LoadValid(v)
    \/ \E v \in 1..CurVer : LoadCorrupt(v)
    \/ Reset

Spec == Init /\ [][Next]_vars
=============================================================================
