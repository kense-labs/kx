-------------------------- MODULE LobbyHostMigration --------------------------
EXTENDS Integers, FiniteSets

CONSTANTS Players
VARIABLES joined, host

vars == <<joined, host>>

LowestId(S) == CHOOSE p \in S : \A q \in S : p <= q

Init ==
    /\ joined = {}
    /\ host = 0

Join(p) ==
    /\ p \in Players
    /\ p \notin joined
    /\ joined' = joined \cup {p}
    /\ host' = IF host = 0 THEN p ELSE host

LeaveNonHost(p) ==
    /\ p \in joined
    /\ p # host
    /\ joined' = joined \ {p}
    /\ host' = host

HostLeaveMigrate ==
    /\ host \in joined
    /\ LET rem == joined \ {host} IN
        /\ joined' = rem
        /\ host' = IF rem = {} THEN 0 ELSE LowestId(rem)

Next ==
    \/ \E p \in Players : Join(p) \/ LeaveNonHost(p)
    \/ HostLeaveMigrate

TypeOK ==
    /\ joined \subseteq Players
    /\ host \in (Players \cup {0})

UniqueHostInv ==
    /\ (joined = {} => host = 0)
    /\ (joined # {} => host \in joined)

Spec == Init /\ [][Next]_vars
=============================================================================
