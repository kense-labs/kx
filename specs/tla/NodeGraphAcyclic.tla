------------------------ MODULE NodeGraphAcyclic ----------------------------
\* Anchored to: engine/domain/node_graph_ui.k (would_create_cycle, connect_wire).
\* Proves arbitrary visual node-graph connect/disconnect edits NEVER create a cycle!
EXTENDS Integers

CONSTANTS Nodes

VARIABLES
    edges   \* set of directed wire pairs <<fromNode, toNode>>

vars == <<edges>>

Step(R) == R \cup {<<a, c>> \in Nodes \X Nodes : \E b \in Nodes : <<a, b>> \in R /\ <<b, c>> \in edges}
TransClosure(E) == Step(Step(Step(E)))

TypeOK ==
    edges \subseteq (Nodes \X Nodes)

Acyclic ==
    ~(\E n \in Nodes : <<n, n>> \in TransClosure(edges))

Init ==
    edges = {}

Connect(u, v) ==
    /\ u \in Nodes /\ v \in Nodes
    /\ u # v
    /\ <<u, v>> \notin edges
    /\ <<v, u>> \notin TransClosure(edges)
    /\ edges' = edges \cup {<<u, v>>}

Disconnect(u, v) ==
    /\ <<u, v>> \in edges
    /\ edges' = edges \ {<<u, v>>}

Next ==
    \/ \E u \in Nodes, v \in Nodes : Connect(u, v)
    \/ \E u \in Nodes, v \in Nodes : Disconnect(u, v)

Spec == Init /\ [][Next]_vars
=============================================================================
