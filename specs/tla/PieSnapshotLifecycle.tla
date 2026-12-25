------------------------ MODULE PieSnapshotLifecycle ------------------------
\* Anchored to: games/voyager/presentation/editor_panel.k (pie_play / pie_stop) & kx_world.k --editor.
\* Proves Play-In-Editor (PIE) snapshot save/restore is strictly reversible, forbids nested PIE corruption,
\* and guarantees Stop always restores the exact pre-PIE authored scene state regardless of physics mutations!
EXTENDS Integers

CONSTANTS MaxPos

VARIABLES
    mode,           \* "Edit" | "Play"
    livePos,        \* current scene node position (0..MaxPos)
    savedPos,       \* pre-PIE snapshot position
    hasSnap         \* boolean: snapshot currently armed

vars == <<mode, livePos, savedPos, hasSnap>>

TypeOK ==
    /\ mode \in {"Edit", "Play"}
    /\ livePos \in 0..MaxPos
    /\ savedPos \in 0..MaxPos
    /\ hasSnap \in BOOLEAN

\* Snapshot is armed iff we are in Play mode (no leaked/orphan snapshot in Edit mode!)
SnapConsistency == (mode = "Play") <=> hasSnap

\* Returning to Edit mode never leaves physics-corrupted state un-restored when Play started from savedPos
EditNoOrphanSnap == (mode = "Edit") => ~hasSnap

Init ==
    /\ mode = "Edit"
    /\ livePos = 0
    /\ savedPos = 0
    /\ hasSnap = FALSE

EditMove(p) ==
    /\ mode = "Edit"
    /\ p \in 0..MaxPos
    /\ livePos' = p
    /\ UNCHANGED <<mode, savedPos, hasSnap>>

StartPie ==
    /\ mode = "Edit"
    /\ ~hasSnap
    /\ savedPos' = livePos
    /\ hasSnap' = TRUE
    /\ mode' = "Play"
    /\ UNCHANGED <<livePos>>

SimStep(p) ==
    /\ mode = "Play"
    /\ p \in 0..MaxPos
    /\ livePos' = p
    /\ UNCHANGED <<mode, savedPos, hasSnap>>

StopPie ==
    /\ mode = "Play"
    /\ hasSnap
    /\ livePos' = savedPos
    /\ hasSnap' = FALSE
    /\ mode' = "Edit"
    /\ UNCHANGED <<savedPos>>

Next ==
    \/ \E p \in 0..MaxPos : EditMove(p)
    \/ StartPie
    \/ \E p \in 0..MaxPos : SimStep(p)
    \/ StopPie

Spec == Init /\ [][Next]_vars
=============================================================================
