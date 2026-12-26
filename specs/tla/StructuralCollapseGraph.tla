----------------------- MODULE StructuralCollapseGraph ----------------------
\* Anchored to: engine/domain/fracture.k (solve_support_islands)
\* & engine/interfaces/world_runtime.k (collapse_unsupported_nodes).
\* Proves BFS support-island traversal detaches EVERY unreachable node after
\* structural support breaks while NEVER detaching an anchored foundation node.
EXTENDS Integers

CONSTANTS Nodes, Anchor

VARIABLES
    phase,      \* "intact" | "bfs" | "collapsed"
    cutEdges,   \* set of broken link indices k (cuts edge k <-> k+1)
    supported,  \* set of nodes reached from Anchor by BFS
    detached    \* set of nodes fractured into falling rigid shards

vars == <<phase, cutEdges, supported, detached>>

Connected(a, b) ==
    \/ (b = a + 1 /\ a \notin cutEdges)
    \/ (a = b + 1 /\ b \notin cutEdges)

TypeOK ==
    /\ phase \in {"intact", "bfs", "collapsed"}
    /\ cutEdges \subseteq Nodes
    /\ supported \subseteq Nodes
    /\ detached \subseteq Nodes

\* Grounded load-bearing anchor node is NEVER collapsed!
AnchorNeverDetached ==
    Anchor \notin detached

\* Supported and detached sets are strictly disjoint!
SupportedDisjointDetached ==
    supported \cap detached = {}

\* After collapse finishes, supported set equals EXACTLY the anchor-reachable component!
ExactCollapse ==
    (phase = "collapsed") =>
        /\ detached = Nodes \ supported
        /\ \A n \in Nodes :
            (n \in supported) <=> (\A k \in Nodes : (k < n) => (k \notin cutEdges))

Init ==
    /\ phase = "intact"
    /\ cutEdges = {}
    /\ supported = Nodes
    /\ detached = {}

BreakSupport(e) ==
    /\ phase = "intact"
    /\ e \in Nodes
    /\ (e + 1) \in Nodes
    /\ e \notin cutEdges
    /\ cutEdges' = cutEdges \cup {e}
    /\ supported' = {Anchor}
    /\ detached' = {}
    /\ phase' = "bfs"

BfsStep(u, v) ==
    /\ phase = "bfs"
    /\ u \in supported
    /\ v \in Nodes \ supported
    /\ Connected(u, v)
    /\ supported' = supported \cup {v}
    /\ UNCHANGED <<phase, cutEdges, detached>>

FinalizeCollapse ==
    /\ phase = "bfs"
    /\ ~(\E u \in supported, v \in Nodes \ supported : Connected(u, v))
    /\ detached' = Nodes \ supported
    /\ phase' = "collapsed"
    /\ UNCHANGED <<cutEdges, supported>>

Rebuild ==
    /\ phase = "collapsed"
    /\ phase' = "intact"
    /\ cutEdges' = {}
    /\ supported' = Nodes
    /\ detached' = {}

Next ==
    \/ \E e \in Nodes : BreakSupport(e)
    \/ \E u \in Nodes, v \in Nodes : BfsStep(u, v)
    \/ FinalizeCollapse
    \/ Rebuild

Spec == Init /\ [][Next]_vars
=============================================================================
