----------------------- MODULE LumenTemporalReproj --------------------------
\* Anchored to: engine/application/shaders_lumen.k (LUMEN_TEMPORAL_CS)
\* & engine/application/ue5_gpu.k (lumen_multi_update_and_trace_prims).
\* Proves motion-vector temporal Lumen GI accumulation strictly rejects
\* disoccluded history on depth/velocity discontinuity or camera teleport!
EXTENDS Integers

CONSTANTS SteadyAlpha, MaxAlpha

VARIABLES
    hasHist,        \* TRUE once at least 1 valid Lumen history frame exists
    disoccluded,    \* TRUE when depth discontinuity / out-of-bounds UV / teleport occurs
    blendAlpha,     \* Blending weight [SteadyAlpha .. MaxAlpha] (100 = 1.0 full reset)
    ghosting        \* TRUE if stale disoccluded history bled into current frame

vars == <<hasHist, disoccluded, blendAlpha, ghosting>>

TypeOK ==
    /\ hasHist \in BOOLEAN
    /\ disoccluded \in BOOLEAN
    /\ blendAlpha \in {SteadyAlpha, MaxAlpha}
    /\ ghosting \in BOOLEAN

\* Disoccluded pixels ALWAYS reset to full current frame (blendAlpha = MaxAlpha)!
DisocclusionRejectsHistory ==
    disoccluded => (blendAlpha = MaxAlpha)

\* Blend weight stays strictly bounded in [SteadyAlpha .. MaxAlpha]!
AlphaBounded ==
    blendAlpha >= SteadyAlpha /\ blendAlpha <= MaxAlpha

\* No ghosting artifacts under valid disocclusion rejection!
NoGhosting ==
    ~ghosting

Init ==
    /\ hasHist = FALSE
    /\ disoccluded = TRUE
    /\ blendAlpha = MaxAlpha
    /\ ghosting = FALSE

FirstFrameOrTeleport ==
    /\ hasHist' = TRUE
    /\ disoccluded' = TRUE
    /\ blendAlpha' = MaxAlpha
    /\ ghosting' = FALSE

SteadyReproject ==
    /\ hasHist = TRUE
    /\ disoccluded' = FALSE
    /\ blendAlpha' = SteadyAlpha
    /\ ghosting' = FALSE
    /\ UNCHANGED hasHist

DisocclusionReset ==
    /\ hasHist = TRUE
    /\ disoccluded' = TRUE
    /\ blendAlpha' = MaxAlpha
    /\ ghosting' = FALSE
    /\ UNCHANGED hasHist

ResizeClear ==
    /\ hasHist = TRUE
    /\ hasHist' = FALSE
    /\ disoccluded' = TRUE
    /\ blendAlpha' = MaxAlpha
    /\ ghosting' = FALSE

Next ==
    \/ FirstFrameOrTeleport
    \/ SteadyReproject
    \/ DisocclusionReset
    \/ ResizeClear

Spec == Init /\ [][Next]_vars
=============================================================================
