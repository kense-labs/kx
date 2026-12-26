------------------------ MODULE AnimDynamicsConeInv ------------------------
EXTENDS FiniteSets

CONSTANTS Bones
VARIABLES stage, distValid, coneValid, emittedSafe

vars == <<stage, distValid, coneValid, emittedSafe>>

Init ==
    /\ stage = "ready"
    /\ distValid = Bones
    /\ coneValid = Bones
    /\ emittedSafe = TRUE

IntegrateAll ==
    /\ stage = "ready"
    /\ stage' = "integrated"
    /\ distValid' = {}
    /\ coneValid' = {}
    /\ UNCHANGED emittedSafe

ProjectDist(b) ==
    /\ stage = "integrated"
    /\ b \in Bones
    /\ b \notin distValid
    /\ LET nd == distValid \union {b} IN
        /\ distValid' = nd
        /\ stage' = IF nd = Bones THEN "dist_ok" ELSE "integrated"
        /\ UNCHANGED <<coneValid, emittedSafe>>

ProjectCone(b) ==
    /\ stage = "dist_ok"
    /\ b \in Bones
    /\ b \notin coneValid
    /\ LET nc == coneValid \union {b} IN
        /\ coneValid' = nc
        /\ stage' = IF nc = Bones THEN "cone_ok" ELSE "dist_ok"
        /\ UNCHANGED <<distValid, emittedSafe>>

FinalizeFrame ==
    /\ stage = "cone_ok"
    /\ emittedSafe' = (distValid = Bones /\ coneValid = Bones)
    /\ stage' = "ready"
    /\ UNCHANGED <<distValid, coneValid>>

Next ==
    \/ IntegrateAll
    \/ \E b \in Bones : ProjectDist(b)
    \/ \E b \in Bones : ProjectCone(b)
    \/ FinalizeFrame

TypeOK ==
    /\ stage \in {"ready", "integrated", "dist_ok", "cone_ok"}
    /\ distValid \subseteq Bones
    /\ coneValid \subseteq Bones
    /\ emittedSafe \in BOOLEAN

ConeFrameSafetyInv ==
    /\ emittedSafe
    /\ (stage = "ready" => (distValid = Bones /\ coneValid = Bones))

Spec == Init /\ [][Next]_vars
=============================================================================
