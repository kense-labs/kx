------------------------ MODULE BallisticsEnergyBound ------------------------
EXTENDS Integers

CONSTANTS MaxEnergy, MaxBounces
VARIABLES energy, bounces, alive

vars == <<energy, bounces, alive>>

Init ==
    /\ energy = MaxEnergy
    /\ bounces = 0
    /\ alive = TRUE

DragDecay ==
    /\ alive
    /\ energy > 1
    /\ energy' = energy - 1
    /\ bounces' = bounces
    /\ alive' = TRUE

Ricochet ==
    /\ alive
    /\ bounces < MaxBounces
    /\ energy > 1
    /\ bounces' = bounces + 1
    /\ energy' = energy - 1
    /\ alive' = TRUE

Penetrate ==
    /\ alive
    /\ energy > 2
    /\ energy' = energy - 2
    /\ bounces' = bounces
    /\ alive' = TRUE

StopHit ==
    /\ alive
    /\ energy' = 0
    /\ bounces' = bounces
    /\ alive' = FALSE

Reload ==
    /\ ~alive
    /\ energy' = MaxEnergy
    /\ bounces' = 0
    /\ alive' = TRUE

Next == DragDecay \/ Ricochet \/ Penetrate \/ StopHit \/ Reload

TypeOK ==
    /\ energy \in 0..MaxEnergy
    /\ bounces \in 0..(MaxBounces + 1)
    /\ alive \in BOOLEAN

BounceEnergyInv ==
    /\ bounces <= MaxBounces
    /\ (~alive => energy = 0)

Spec == Init /\ [][Next]_vars
=============================================================================
