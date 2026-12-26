------------------------- MODULE NanitePageStream --------------------------
EXTENDS Naturals, FiniteSets

CONSTANTS RootPage, LeafPages, MaxResident
VARIABLES resident, drawn

AllPages == {RootPage} \union LeafPages
vars == <<resident, drawn>>

Init ==
    /\ resident = {RootPage}
    /\ drawn = {}

StreamIn(p) ==
    /\ p \in LeafPages
    /\ p \notin resident
    /\ Cardinality(resident) < MaxResident
    /\ resident' = resident \union {p}
    /\ UNCHANGED drawn

EvictLeaf(p) ==
    /\ p \in resident
    /\ p # RootPage
    /\ p \notin drawn
    /\ resident' = resident \ {p}
    /\ UNCHANGED drawn

DrawPage(p) ==
    /\ p \in AllPages
    /\ LET target == IF p \in resident THEN p ELSE RootPage IN
        /\ drawn' = drawn \union {target}
        /\ UNCHANGED resident

EndFrame ==
    /\ drawn' = {}
    /\ UNCHANGED resident

Next ==
    \/ \E p \in LeafPages : StreamIn(p)
    \/ \E p \in AllPages : EvictLeaf(p)
    \/ \E p \in AllPages : DrawPage(p)
    \/ EndFrame

TypeOK ==
    /\ resident \subseteq AllPages
    /\ drawn \subseteq AllPages

StreamingSafetyInv ==
    /\ RootPage \in resident
    /\ Cardinality(resident) <= MaxResident
    /\ drawn \subseteq resident

Spec == Init /\ [][Next]_vars
=============================================================================
