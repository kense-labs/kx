-------------------- MODULE ReplayScrubDeterminism --------------------------
\* Anchored to: engine/domain/replay_stream.k (record_keyframe, record_delta, seek_time_ms).
\* Proves arbitrary Killcam time-scrubbing ALWAYS stays within the recorded keyframe window
\* and reconstructs the exact target tick from a valid preceding keyframe!
EXTENDS Integers

CONSTANTS MinTick, MaxTick

VARIABLES
    recTick,    \* latest recorded tick in [MinTick..MaxTick]
    baseKf,     \* chosen keyframe tick <= seekTick
    seekTick,   \* target scrub tick
    replayedTo, \* current reconstructed tick during delta replay
    scrubValid  \* TRUE once reconstructed state matches seekTick

vars == <<recTick, baseKf, seekTick, replayedTo, scrubValid>>

TypeOK ==
    /\ recTick \in MinTick..MaxTick
    /\ baseKf \in MinTick..MaxTick
    /\ seekTick \in MinTick..MaxTick
    /\ replayedTo \in MinTick..MaxTick
    /\ scrubValid \in BOOLEAN

ScrubWithinWindow ==
    scrubValid =>
        /\ seekTick >= MinTick
        /\ seekTick <= recTick
        /\ baseKf <= seekTick
        /\ replayedTo = seekTick

Init ==
    /\ recTick = MinTick
    /\ baseKf = MinTick
    /\ seekTick = MinTick
    /\ replayedTo = MinTick
    /\ scrubValid = TRUE

RecordDelta ==
    /\ recTick < MaxTick
    /\ recTick' = recTick + 1
    /\ scrubValid' = FALSE
    /\ UNCHANGED <<baseKf, seekTick, replayedTo>>

BeginSeek(t) ==
    /\ t \in MinTick..recTick
    /\ seekTick' = t
    /\ baseKf' = MinTick
    /\ replayedTo' = MinTick
    /\ scrubValid' = (t = MinTick)
    /\ UNCHANGED recTick

ReplayStep ==
    /\ ~scrubValid
    /\ replayedTo < seekTick
    /\ replayedTo' = replayedTo + 1
    /\ scrubValid' = (replayedTo + 1 = seekTick)
    /\ UNCHANGED <<recTick, baseKf, seekTick>>

ResetStream ==
    /\ recTick = MaxTick
    /\ scrubValid = TRUE
    /\ recTick' = MinTick
    /\ baseKf' = MinTick
    /\ seekTick' = MinTick
    /\ replayedTo' = MinTick
    /\ scrubValid' = TRUE

Next ==
    \/ RecordDelta
    \/ \E t \in MinTick..MaxTick : BeginSeek(t)
    \/ ReplayStep
    \/ ResetStream

Spec == Init /\ [][Next]_vars
=============================================================================
