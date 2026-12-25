---- MODULE GoapPlannerTermination ----
EXTENDS Naturals

CONSTANTS
    MaxNodes,
    MaxDepth

VARIABLES
    nodesUsed,
    openCount,
    closedCount,
    maxDepthSeen,
    status

vars == <<nodesUsed, openCount, closedCount, maxDepthSeen, status>>

Init ==
    /\ nodesUsed = 1
    /\ openCount = 1
    /\ closedCount = 0
    /\ maxDepthSeen = 0
    /\ status = "SEARCHING"

ExpandNew(d) ==
    /\ status = "SEARCHING"
    /\ openCount > 0
    /\ d \in 1..MaxDepth
    /\ nodesUsed < MaxNodes
    /\ openCount' = openCount
    /\ closedCount' = closedCount + 1
    /\ nodesUsed' = nodesUsed + 1
    /\ maxDepthSeen' = IF d > maxDepthSeen THEN d ELSE maxDepthSeen
    /\ UNCHANGED status

ExpandNoChild ==
    /\ status = "SEARCHING"
    /\ openCount > 0
    /\ openCount' = openCount - 1
    /\ closedCount' = closedCount + 1
    /\ UNCHANGED <<nodesUsed, maxDepthSeen, status>>

FindGoal ==
    /\ status = "SEARCHING"
    /\ openCount > 0
    /\ status' = "FOUND"
    /\ UNCHANGED <<nodesUsed, openCount, closedCount, maxDepthSeen>>

Exhaust ==
    /\ status = "SEARCHING"
    /\ openCount = 0
    /\ status' = "UNREACHABLE"
    /\ UNCHANGED <<nodesUsed, openCount, closedCount, maxDepthSeen>>

Done ==
    /\ status # "SEARCHING"
    /\ UNCHANGED vars

Next ==
    \/ \E d \in 1..MaxDepth : ExpandNew(d)
    \/ ExpandNoChild
    \/ FindGoal
    \/ Exhaust
    \/ Done

Spec == Init /\ [][Next]_vars

NodesBounded == nodesUsed <= MaxNodes
CountsConsistent == openCount + closedCount = nodesUsed
DepthBounded == maxDepthSeen <= MaxDepth
UnreachableOnlyWhenEmpty == (status = "UNREACHABLE") => (openCount = 0)

====
