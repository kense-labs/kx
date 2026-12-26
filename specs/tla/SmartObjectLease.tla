----------------------- MODULE SmartObjectLease -----------------------------
\* Anchored to: engine/domain/smart_object.k (claim_slot, occupy_slot, release_slot, tick_leases).
\* Proves two AI agents NEVER simultaneously hold or occupy the same Smart Object slot,
\* and that lease expiration or explicit release strictly restores free availability!
EXTENDS Integers, FiniteSets

CONSTANTS Agents

VARIABLES
    state,    \* "free" | "claimed" | "occupied"
    owner,    \* 0 or agent ID in Agents
    holders   \* subset of Agents believing they own the slot

vars == <<state, owner, holders>>

TypeOK ==
    /\ state \in {"free", "claimed", "occupied"}
    /\ owner \in Agents \cup {0}
    /\ holders \subseteq Agents

MutualExclusion ==
    /\ Cardinality(holders) <= 1
    /\ (state = "free") <=> (owner = 0 /\ holders = {})
    /\ (state # "free") => (holders = {owner})

Init ==
    /\ state = "free"
    /\ owner = 0
    /\ holders = {}

Claim(a) ==
    /\ a \in Agents
    /\ state = "free"
    /\ owner = 0
    /\ state' = "claimed"
    /\ owner' = a
    /\ holders' = holders \cup {a}

Occupy(a) ==
    /\ a \in Agents
    /\ state = "claimed"
    /\ owner = a
    /\ state' = "occupied"
    /\ UNCHANGED <<owner, holders>>

Release(a) ==
    /\ a \in Agents
    /\ state \in {"claimed", "occupied"}
    /\ owner = a
    /\ state' = "free"
    /\ owner' = 0
    /\ holders' = holders \ {a}

ExpireLease ==
    /\ state = "claimed"
    /\ state' = "free"
    /\ owner' = 0
    /\ holders' = {}

Next ==
    \/ \E a \in Agents : Claim(a)
    \/ \E a \in Agents : Occupy(a)
    \/ \E a \in Agents : Release(a)
    \/ ExpireLease

Spec == Init /\ [][Next]_vars
=============================================================================
