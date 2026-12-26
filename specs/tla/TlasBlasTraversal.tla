----------------------- MODULE TlasBlasTraversal ----------------------------
\* Anchored to: engine/domain/bvh_gpu.k & engine/application/shaders_pathtrace.k (trace_scene).
\* Proves Two-Level TLAS -> BLAS traversal strictly bounds instance indices and BLAS
\* stack pointer [0..MaxStack] and returns cleanly with empty stack on completion!
EXTENDS Integers

CONSTANTS NumInsts, MaxStack

VARIABLES
    phase,      \* "tlas" | "blas" | "done"
    instIdx,    \* 0..NumInsts
    sp,         \* 0..MaxStack (BLAS stack depth)
    blasSteps   \* internal descents within current BLAS

vars == <<phase, instIdx, sp, blasSteps>>

TypeOK ==
    /\ phase \in {"tlas", "blas", "done"}
    /\ instIdx \in 0..NumInsts
    /\ sp \in 0..(MaxStack + 2)
    /\ blasSteps \in 0..MaxStack

StackAndInstBounded ==
    /\ instIdx >= 0 /\ instIdx <= NumInsts
    /\ sp >= 0 /\ sp <= MaxStack
    /\ (phase = "tlas") => (sp = 0)
    /\ (phase = "done") => (sp = 0 /\ instIdx = NumInsts)

Init ==
    /\ phase = "tlas"
    /\ instIdx = 0
    /\ sp = 0
    /\ blasSteps = 0

EnterBlas ==
    /\ phase = "tlas"
    /\ instIdx < NumInsts
    /\ phase' = "blas"
    /\ sp' = 1
    /\ blasSteps' = 0
    /\ UNCHANGED instIdx

SkipInstMiss ==
    /\ phase = "tlas"
    /\ instIdx < NumInsts
    /\ instIdx' = instIdx + 1
    /\ phase' = IF instIdx + 1 = NumInsts THEN "done" ELSE "tlas"
    /\ UNCHANGED <<sp, blasSteps>>

BlasDescend ==
    /\ phase = "blas"
    /\ sp > 0
    /\ sp + 1 <= MaxStack
    /\ blasSteps < MaxStack
    /\ sp' = sp + 1
    /\ blasSteps' = blasSteps + 1
    /\ UNCHANGED <<phase, instIdx>>

BlasPop ==
    /\ phase = "blas"
    /\ sp > 0
    /\ sp' = sp - 1
    /\ IF sp = 1
       THEN /\ instIdx' = instIdx + 1
            /\ phase' = IF instIdx + 1 = NumInsts THEN "done" ELSE "tlas"
            /\ blasSteps' = 0
       ELSE /\ UNCHANGED <<phase, instIdx, blasSteps>>

StartNextRay ==
    /\ phase = "done"
    /\ phase' = "tlas"
    /\ instIdx' = 0
    /\ sp' = 0
    /\ blasSteps' = 0

Next ==
    \/ EnterBlas
    \/ SkipInstMiss
    \/ BlasDescend
    \/ BlasPop
    \/ StartNextRay

Spec == Init /\ [][Next]_vars
=============================================================================
