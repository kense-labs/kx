------------------------- MODULE SvtFeedbackBudget --------------------------
\* Anchored to: engine/domain/virtual_tex.k (consume_gpu_feedback, build_indirection_rgba8)
\* & engine/application/ue5_gpu.k (svt_gpu_step).
\* Proves GPU VT feedback consumption respects per-frame upload budget, keeps LRU slot residency
\* consistent, and guarantees Indirection texture NEVER points to an unmapped/evicted physical slot!
EXTENDS Integers

CONSTANTS VirtTiles, PhysSlots, MaxBudget

VARIABLES
    slotOwner,      \* [PhysSlots -> VirtTiles \cup {0}] (0 = free)
    indSlot,        \* [VirtTiles -> PhysSlots \cup {0}] (0 = fallback coarse mip)
    uploadsFrame    \* 0..MaxBudget uploads performed this frame

vars == <<slotOwner, indSlot, uploadsFrame>>

TypeOK ==
    /\ slotOwner \in [PhysSlots -> VirtTiles \cup {0}]
    /\ indSlot \in [VirtTiles -> PhysSlots \cup {0}]
    /\ uploadsFrame \in 0..MaxBudget

\* Per-frame GPU copy_texture upload count NEVER exceeds MaxBudget!
BudgetBounded == uploadsFrame <= MaxBudget

\* Every mapped virtual tile in Indirection texture points to a physical slot actually owned by THAT tile!
NoDanglingIndirection ==
    \A vt \in VirtTiles : (indSlot[vt] # 0) => (slotOwner[indSlot[vt]] = vt)

\* No two virtual tiles share the same physical slot in the Indirection table!
UniquePhysOwnership ==
    \A a \in VirtTiles, b \in VirtTiles :
        (a # b /\ indSlot[a] # 0) => (indSlot[a] # indSlot[b])

Init ==
    /\ slotOwner = [s \in PhysSlots |-> 0]
    /\ indSlot = [vt \in VirtTiles |-> 0]
    /\ uploadsFrame = 0

BeginFrame ==
    /\ uploadsFrame' = 0
    /\ UNCHANGED <<slotOwner, indSlot>>

StreamTileFromFeedback(vt, slot) ==
    /\ vt \in VirtTiles
    /\ slot \in PhysSlots
    /\ indSlot[vt] = 0
    /\ uploadsFrame < MaxBudget
    /\ LET evicted == slotOwner[slot] IN
       /\ slotOwner' = [slotOwner EXCEPT ![slot] = vt]
       /\ indSlot' = IF evicted # 0
                     THEN [indSlot EXCEPT ![evicted] = 0, ![vt] = slot]
                     ELSE [indSlot EXCEPT ![vt] = slot]
       /\ uploadsFrame' = uploadsFrame + 1

Next ==
    \/ BeginFrame
    \/ \E vt \in VirtTiles, s \in PhysSlots : StreamTileFromFeedback(vt, s)

Spec == Init /\ [][Next]_vars
=============================================================================
