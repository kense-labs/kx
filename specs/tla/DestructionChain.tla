---- MODULE DestructionChain ----
\* sync: bc0e6b2c3589ceb99052afcfec176c35b935c06d
EXTENDS Naturals, FiniteSets

CONSTANTS Barrels, Welds

\* anchor barrelState: engine/domain/destruction.k:69-77@bc0e6b2
\* anchor weldIntact: engine/domain/destruction.k:79-83@bc0e6b2
\* anchor brokenCount: engine/domain/destruction.k:84@bc0e6b2
\* anchor detTotal: engine/domain/destruction.k:85@bc0e6b2
\* anchor detCount: model-only — per-barrel detonation counter to check at-most-once
\* anchor everBroken: model-only — monotone history set of welds broken since reset
VARIABLES barrelState, weldIntact, brokenCount, detTotal, detCount, everBroken
vars == <<barrelState, weldIntact, brokenCount, detTotal, detCount, everBroken>>

Init == /\ barrelState = [b \in Barrels |-> "intact"]
        /\ weldIntact = [w \in Welds |-> TRUE]
        /\ brokenCount = 0
        /\ detTotal = 0
        /\ detCount = [b \in Barrels |-> 0]
        /\ everBroken = {}

\* Direct or radial blast damage primes an intact explosive barrel's fuse.
\* anchor PrimeBarrel: engine/domain/destruction.k:142-154@bc0e6b2
PrimeBarrel ==
    /\ \E b \in Barrels :
         /\ barrelState[b] = "intact"
         /\ barrelState' = [barrelState EXCEPT ![b] = "primed"]
    /\ UNCHANGED <<weldIntact, brokenCount, detTotal, detCount, everBroken>>

\* Fuse expires: barrel detonates once, increments detTotal, and may prime another intact barrel.
\* anchor DetonateBarrel: engine/domain/destruction.k:157-172@bc0e6b2
DetonateBarrel ==
    /\ \E b \in Barrels :
         /\ barrelState[b] = "primed"
         /\ barrelState' = [x \in Barrels |->
                IF x = b THEN "detonated"
                ELSE IF barrelState[x] = "intact" THEN "primed"
                ELSE barrelState[x]]
         /\ detTotal' = detTotal + 1
         /\ detCount' = [detCount EXCEPT ![b] = @ + 1]
    /\ UNCHANGED <<weldIntact, brokenCount, everBroken>>

\* Stress threshold or blast core breaks an intact weld (duplicate breaks are idempotent no-ops).
\* anchor BreakWeld: engine/domain/destruction.k:119-128@bc0e6b2
BreakWeld ==
    /\ \E w \in Welds :
         /\ IF weldIntact[w]
            THEN /\ weldIntact' = [weldIntact EXCEPT ![w] = FALSE]
                 /\ brokenCount' = brokenCount + 1
                 /\ everBroken' = everBroken \cup {w}
            ELSE UNCHANGED <<weldIntact, brokenCount, everBroken>>
    /\ UNCHANGED <<barrelState, detTotal, detCount>>

\* Terminal stuttering step once all barrels have detonated and all welds are broken.
\* anchor Done: model-only — finite termination witness keeping deadlock check enabled
Done ==
    /\ \A b \in Barrels : barrelState[b] = "detonated"
    /\ \A w \in Welds : ~weldIntact[w]
    /\ UNCHANGED vars

Next == PrimeBarrel \/ DetonateBarrel \/ BreakWeld \/ Done

\* Safety Invariants
DetonateAtMostOnce ==
    /\ \A b \in Barrels : detCount[b] <= 1
    /\ detTotal = Cardinality({b \in Barrels : barrelState[b] = "detonated"})

WeldCountConsistent ==
    /\ brokenCount = Cardinality({w \in Welds : ~weldIntact[w]})
    /\ brokenCount <= Cardinality(Welds)

BrokenWeldMonotone ==
    \A w \in Welds : w \in everBroken => ~weldIntact[w]
====
