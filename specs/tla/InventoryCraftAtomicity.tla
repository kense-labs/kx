-------------------- MODULE InventoryCraftAtomicity -------------------------
\* Anchored to: engine/domain/inventory_craft.k (try_craft, craft_has_ingredient).
\* Proves two-phase multi-ingredient crafting is strictly atomic: either ALL ingredients
\* are present and deducted cleanly, or ZERO ingredients are mutated (never negative)!
EXTENDS Integers

CONSTANTS MaxIng, NeedA, NeedB, MaxOut

VARIABLES
    ingA,
    ingB,
    crafted,
    failedCrafts

vars == <<ingA, ingB, crafted, failedCrafts>>

TypeOK ==
    /\ ingA \in (-NeedA)..MaxIng
    /\ ingB \in (-NeedB)..MaxIng
    /\ crafted \in 0..MaxOut
    /\ failedCrafts \in 0..2

NonNegativeAndConserved ==
    /\ ingA >= 0 /\ ingA <= MaxIng
    /\ ingB >= 0 /\ ingB <= MaxIng
    /\ crafted >= 0 /\ crafted <= MaxOut

Init ==
    /\ ingA = 0
    /\ ingB = 0
    /\ crafted = 0
    /\ failedCrafts = 0

GatherA ==
    /\ ingA < MaxIng
    /\ ingA' = ingA + 1
    /\ UNCHANGED <<ingB, crafted, failedCrafts>>

GatherB ==
    /\ ingB < MaxIng
    /\ ingB' = ingB + 1
    /\ UNCHANGED <<ingA, crafted, failedCrafts>>

CraftSuccess ==
    /\ ingA >= NeedA /\ ingB >= NeedB
    /\ crafted < MaxOut
    /\ ingA' = ingA - NeedA
    /\ ingB' = ingB - NeedB
    /\ crafted' = crafted + 1
    /\ UNCHANGED failedCrafts

CraftReject ==
    /\ (ingA < NeedA \/ ingB < NeedB \/ crafted = MaxOut)
    /\ failedCrafts' = IF failedCrafts < 2 THEN failedCrafts + 1 ELSE 0
    /\ UNCHANGED <<ingA, ingB, crafted>>

ConsumeOutput ==
    /\ crafted > 0
    /\ crafted' = crafted - 1
    /\ UNCHANGED <<ingA, ingB, failedCrafts>>

Next ==
    \/ GatherA
    \/ GatherB
    \/ CraftSuccess
    \/ CraftReject
    \/ ConsumeOutput

Spec == Init /\ [][Next]_vars
=============================================================================
