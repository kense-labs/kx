------------------------ MODULE FroxelTemporalSync --------------------------
\* Anchored to: engine/application/render3d.k (froxel_prev, froxel_has_hist)
\* & engine/application/shaders_env.k (FROXEL_SCATTER_CS temporal reprojection).
\* Proves ping-pong 3D Volumetric Froxel reprojection NEVER reads uninitialized
\* or invalidated history on frame 0 / camera teleport / viewport resize, and
\* strictly alternates read/write buffers without aliasing.
EXTENDS Integers

CONSTANTS MaxFrames

VARIABLES
    frame,          \* 0..MaxFrames
    phase,          \* "scatter" | "commit"
    hasHist,        \* froxel_has_hist flag passed to shader
    prevValid,      \* whether froxel_prev actually holds initialized history
    readBuf,        \* ping-pong read buffer index (0 or 1)
    writeBuf,       \* ping-pong write buffer index (0 or 1)
    usedTemporal,   \* whether scatter blended history on current frame
    badRead         \* TRUE if shader sampled uninitialized/stale history!

vars == <<frame, phase, hasHist, prevValid, readBuf, writeBuf, usedTemporal, badRead>>

TypeOK ==
    /\ frame \in 0..MaxFrames
    /\ phase \in {"scatter", "commit"}
    /\ hasHist \in BOOLEAN
    /\ prevValid \in BOOLEAN
    /\ readBuf \in {0, 1}
    /\ writeBuf \in {0, 1}
    /\ usedTemporal \in BOOLEAN
    /\ badRead \in BOOLEAN

\* Shader NEVER blends from uninitialized or invalidated froxel history!
NoUninitializedRead ==
    ~badRead

\* Read and write ping-pong targets NEVER alias!
NoReadWriteAlias ==
    readBuf # writeBuf

\* Frame 0 NEVER enables temporal reprojection!
FrameZeroNoTemporal ==
    (frame = 0 /\ phase = "scatter") => (~hasHist /\ ~usedTemporal)

Init ==
    /\ frame = 0
    /\ phase = "scatter"
    /\ hasHist = FALSE
    /\ prevValid = FALSE
    /\ readBuf = 0
    /\ writeBuf = 1
    /\ usedTemporal = FALSE
    /\ badRead = FALSE

ScatterPass ==
    /\ phase = "scatter"
    /\ frame < MaxFrames
    /\ usedTemporal' = hasHist
    /\ badRead' = (hasHist /\ ~prevValid)
    /\ phase' = "commit"
    /\ UNCHANGED <<frame, hasHist, prevValid, readBuf, writeBuf>>

CommitHistory ==
    /\ phase = "commit"
    /\ prevValid' = TRUE
    /\ hasHist' = TRUE
    /\ readBuf' = writeBuf
    /\ writeBuf' = 1 - writeBuf
    /\ frame' = frame + 1
    /\ phase' = "scatter"
    /\ UNCHANGED <<usedTemporal, badRead>>

CameraTeleportOrResize ==
    /\ phase = "scatter"
    /\ frame < MaxFrames
    /\ prevValid' = FALSE
    /\ hasHist' = FALSE
    /\ usedTemporal' = FALSE
    /\ badRead' = FALSE
    /\ frame' = frame + 1
    /\ UNCHANGED <<phase, readBuf, writeBuf>>

ResetSession ==
    /\ phase = "scatter"
    /\ frame = MaxFrames
    /\ frame' = 0
    /\ phase' = "scatter"
    /\ hasHist' = FALSE
    /\ prevValid' = FALSE
    /\ readBuf' = 0
    /\ writeBuf' = 1
    /\ usedTemporal' = FALSE
    /\ badRead' = FALSE

Next ==
    \/ ScatterPass
    \/ CommitHistory
    \/ CameraTeleportOrResize
    \/ ResetSession

Spec == Init /\ [][Next]_vars
=============================================================================
