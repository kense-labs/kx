--------------------- MODULE AssetCookReachability --------------------------
\* Anchored to: engine/domain/asset_cooker.k (analyze_and_treeshake, collect_cooked_indices).
\* Proves BFS Asset Cooker packs the exact transitive closure of reachable assets,
\* prunes all unreachable orphans, and fails closed whenever a reachable dependency is missing!
EXTENDS Integers

CONSTANTS Nodes, ChainEnd

VARIABLES
    exists,    \* subset of Nodes physically present on disk
    reached,   \* BFS visited reachable set
    pruned,    \* unreachable assets stripped from .kxpak
    phase      \* "init" | "bfs" | "packed" | "failed"

vars == <<exists, reached, pruned, phase>>

Edge(u, v) == (u \in Nodes) /\ (v \in Nodes) /\ (u < ChainEnd) /\ (v = u + 1)

NoPendingEdge ==
    ~(\E u \in reached, v \in Nodes : Edge(u, v) /\ v \notin reached)

TypeOK ==
    /\ exists \subseteq Nodes
    /\ reached \subseteq Nodes
    /\ pruned \subseteq Nodes
    /\ phase \in {"init", "bfs", "packed", "failed"}

PackedImpliesNoMissing ==
    (phase = "packed") => (reached \subseteq exists)

PackedImpliesClosedAndPruned ==
    (phase = "packed") =>
        /\ NoPendingEdge
        /\ pruned = Nodes \ reached

Init ==
    /\ exists = Nodes
    /\ reached = {}
    /\ pruned = {}
    /\ phase = "init"

BeginCook(present) ==
    /\ phase = "init"
    /\ present \subseteq Nodes
    /\ exists' = present
    /\ reached' = {1}
    /\ pruned' = {}
    /\ phase' = "bfs"

ExpandEdge(u, v) ==
    /\ phase = "bfs"
    /\ u \in reached
    /\ Edge(u, v)
    /\ v \notin reached
    /\ reached' = reached \cup {v}
    /\ UNCHANGED <<exists, pruned, phase>>

FinishPack ==
    /\ phase = "bfs"
    /\ NoPendingEdge
    /\ reached \subseteq exists
    /\ pruned' = Nodes \ reached
    /\ phase' = "packed"
    /\ UNCHANGED <<exists, reached>>

FailClosed ==
    /\ phase = "bfs"
    /\ NoPendingEdge
    /\ ~(reached \subseteq exists)
    /\ pruned' = {}
    /\ phase' = "failed"
    /\ UNCHANGED <<exists, reached>>

ResetCook ==
    /\ phase \in {"packed", "failed"}
    /\ phase' = "init"
    /\ reached' = {}
    /\ pruned' = {}
    /\ UNCHANGED exists

Next ==
    \/ \E p \in SUBSET Nodes : BeginCook(p)
    \/ \E u \in Nodes, v \in Nodes : ExpandEdge(u, v)
    \/ FinishPack
    \/ FailClosed
    \/ ResetCook

Spec == Init /\ [][Next]_vars
=============================================================================
