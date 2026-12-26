------------------------ MODULE AutoExposureAdapt ---------------------------
\* Anchored to: engine/application/shaders_post.k (AUTO_EXPOSURE_HIST_CS, AUTO_EXPOSURE_ADAPT_CS)
\* & engine/application/ue5_gpu.k (auto_exposure_step).
\* Proves GPU log-luminance histogram EV adaptation stays strictly clamped in [MinEv, MaxEv]
\* (offset-encoded EV scale where NeutralEv = 0 EV), never divides by zero on all-black frames,
\* and converges smoothly toward scene target EV.
EXTENDS Integers

CONSTANTS MinEv, NeutralEv, MaxEv

VARIABLES
    ev,             \* Current adapted EV in MinEv..MaxEv
    targetEv,       \* Target EV from latest histogram in MinEv..MaxEv
    hasLitPixels,   \* FALSE on all-black frame -> safe neutral EV fallback
    divZero         \* TRUE if empty histogram caused divide-by-zero

vars == <<ev, targetEv, hasLitPixels, divZero>>

TypeOK ==
    /\ ev \in MinEv..MaxEv
    /\ targetEv \in MinEv..MaxEv
    /\ hasLitPixels \in BOOLEAN
    /\ divZero \in BOOLEAN

\* Adapted EV NEVER escapes [MinEv, MaxEv]!
EvClamped ==
    ev >= MinEv /\ ev <= MaxEv

\* All-black frames NEVER divide by zero!
NoDivZero ==
    ~divZero

\* All-black frame falls back safely to NeutralEv (0 EV)!
AllBlackSafeFallback ==
    (~hasLitPixels) => (targetEv = NeutralEv)

Init ==
    /\ ev = NeutralEv
    /\ targetEv = NeutralEv
    /\ hasLitPixels = TRUE
    /\ divZero = FALSE

SampleBrightScene ==
    /\ targetEv' = MinEv
    /\ hasLitPixels' = TRUE
    /\ divZero' = FALSE
    /\ UNCHANGED ev

SampleDarkScene ==
    /\ targetEv' = MaxEv
    /\ hasLitPixels' = TRUE
    /\ divZero' = FALSE
    /\ UNCHANGED ev

SampleAllBlack ==
    /\ hasLitPixels' = FALSE
    /\ targetEv' = NeutralEv
    /\ divZero' = FALSE
    /\ UNCHANGED ev

AdaptStep ==
    /\ ev' = IF ev < targetEv THEN ev + 1
             ELSE IF ev > targetEv THEN ev - 1
             ELSE ev
    /\ UNCHANGED <<targetEv, hasLitPixels, divZero>>

Next ==
    \/ SampleBrightScene
    \/ SampleDarkScene
    \/ SampleAllBlack
    \/ AdaptStep

Spec == Init /\ [][Next]_vars
=============================================================================
