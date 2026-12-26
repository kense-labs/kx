------------------------ MODULE FootLockHysteresis --------------------------
\* Anchored to: engine/domain/pose_warp.k (step_foot_lock, foot_within_reach_mm).
\* Proves character world-space foot locking NEVER holds a foot locked beyond max leg IK reach!
EXTENDS Integers

CONSTANTS MaxReach, MaxDist

VARIABLES
    locked,   \* TRUE while foot is pinned in world space
    dist,     \* current hip-to-pinned-foot distance (0..MaxDist)
    planted   \* TRUE when locomotion curve indicates foot is planted

vars == <<locked, dist, planted>>

TypeOK ==
    /\ locked \in BOOLEAN
    /\ dist \in 0..MaxDist
    /\ planted \in BOOLEAN

LockedAlwaysWithinReach ==
    locked => (dist <= MaxReach)

Init ==
    /\ locked = FALSE
    /\ dist = 0
    /\ planted = TRUE

PlantLock ==
    /\ ~locked
    /\ planted
    /\ dist <= MaxReach
    /\ locked' = TRUE
    /\ UNCHANGED <<dist, planted>>

StepHipAway ==
    /\ dist < MaxDist
    /\ dist' = dist + 1
    /\ locked' = IF dist + 1 > MaxReach THEN FALSE ELSE locked
    /\ UNCHANGED planted

StepHipCloser ==
    /\ dist > 0
    /\ dist' = dist - 1
    /\ UNCHANGED <<locked, planted>>

TogglePlant ==
    /\ planted' = ~planted
    /\ locked' = IF planted THEN FALSE ELSE locked
    /\ UNCHANGED dist

Next ==
    \/ PlantLock
    \/ StepHipAway
    \/ StepHipCloser
    \/ TogglePlant

Spec == Init /\ [][Next]_vars
=============================================================================
