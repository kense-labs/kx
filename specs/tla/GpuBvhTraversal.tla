------------------------ MODULE GpuBvhTraversal -----------------------------
\* Anchored to: engine/domain/bvh_gpu.k & engine/application/shaders_pathtrace.k.
\* Proves iterative GPU Ray-BVH stack NEVER overflows MaxStack, node stack pointer
\* stays bounded [0..MaxStack], and completed rays ALWAYS drain the stack to 0.
EXTENDS Integers

CONSTANTS MaxStack, MaxSteps

VARIABLES
    sp,        \* current iterative traversal stack pointer (0..MaxStack)
    steps,     \* internal node descents performed in current ray
    done,      \* TRUE once traversal finishes
    hitFound   \* TRUE if at least one triangle hit was recorded

vars == <<sp, steps, done, hitFound>>

TypeOK ==
    /\ sp \in 0..(MaxStack + 2)
    /\ steps \in 0..MaxSteps
    /\ done \in BOOLEAN
    /\ hitFound \in BOOLEAN

StackBounded ==
    sp >= 0 /\ sp <= MaxStack

DoneImpliesEmptyStack ==
    done => (sp = 0)

Init ==
    /\ sp = 1
    /\ steps = 0
    /\ done = FALSE
    /\ hitFound = FALSE

DescendInternal ==
    /\ ~done
    /\ sp > 0
    /\ sp + 1 <= MaxStack
    /\ steps < MaxSteps
    /\ sp' = sp + 1
    /\ steps' = steps + 1
    /\ UNCHANGED <<done, hitFound>>

VisitLeafHit ==
    /\ ~done
    /\ sp > 0
    /\ sp' = sp - 1
    /\ hitFound' = TRUE
    /\ done' = (sp = 1)
    /\ UNCHANGED steps

VisitLeafMiss ==
    /\ ~done
    /\ sp > 0
    /\ sp' = sp - 1
    /\ done' = (sp = 1)
    /\ UNCHANGED <<steps, hitFound>>

StartNextRay ==
    /\ done
    /\ sp' = 1
    /\ steps' = 0
    /\ done' = FALSE
    /\ hitFound' = FALSE

Next ==
    \/ DescendInternal
    \/ VisitLeafHit
    \/ VisitLeafMiss
    \/ StartNextRay

Spec == Init /\ [][Next]_vars
=============================================================================
