----------------------- MODULE GasAbilityCooldown ---------------------------
\* Anchored to: engine/domain/gas_abilities.k (try_activate, tick_abilities).
\* Proves GAS ability activation NEVER bypasses cooldown/blocked-tag/cost gates
\* and character resource NEVER drops below 0!
EXTENDS Integers

CONSTANTS MaxRes, Cost, CdMax

VARIABLES
    res,        \* current resource (Mana/Stamina)
    cd,         \* remaining cooldown ticks
    blocked,    \* TRUE when a blocking GAS tag (e.g. Stunned/Silenced) is active
    activeEff   \* TRUE while a duration GameplayEffect is ticking

vars == <<res, cd, blocked, activeEff>>

TypeOK ==
    /\ res \in (-Cost)..MaxRes
    /\ cd \in 0..CdMax
    /\ blocked \in BOOLEAN
    /\ activeEff \in BOOLEAN

ResourceNonNegative ==
    res >= 0 /\ res <= MaxRes

CooldownBounded ==
    cd >= 0 /\ cd <= CdMax

Init ==
    /\ res = MaxRes
    /\ cd = 0
    /\ blocked = FALSE
    /\ activeEff = FALSE

Activate ==
    /\ cd = 0
    /\ ~blocked
    /\ res >= Cost
    /\ res' = res - Cost
    /\ cd' = CdMax
    /\ activeEff' = TRUE
    /\ UNCHANGED blocked

Tick ==
    /\ (cd > 0 \/ activeEff \/ res < MaxRes)
    /\ cd' = IF cd > 0 THEN cd - 1 ELSE 0
    /\ res' = IF res < MaxRes THEN res + 1 ELSE MaxRes
    /\ activeEff' = FALSE
    /\ UNCHANGED blocked

ToggleBlock ==
    /\ blocked' = ~blocked
    /\ UNCHANGED <<res, cd, activeEff>>

Next ==
    \/ Activate
    \/ Tick
    \/ ToggleBlock

Spec == Init /\ [][Next]_vars
=============================================================================
