------------------------ MODULE OfpaActorMerge ------------------------------
\* Anchored to: engine/domain/world_ofpa.k (merge_actor_3way, ofpa_merge_clean).
\* Proves 3-way OFPA Actor concurrent field merge is lossless for disjoint edits
\* and NEVER silently drops divergent concurrent edits to the same field!
EXTENDS Integers

CONSTANTS Fields, Vals

VARIABLES
    ours,      \* [Fields -> Vals], base value is 0
    theirs,    \* [Fields -> Vals], base value is 0
    merged,    \* [Fields -> Vals]
    conflicts, \* subset of Fields with divergent concurrent edits
    done       \* TRUE once 3-way merge has completed

vars == <<ours, theirs, merged, conflicts, done>>

TypeOK ==
    /\ ours \in [Fields -> Vals]
    /\ theirs \in [Fields -> Vals]
    /\ merged \in [Fields -> Vals]
    /\ conflicts \subseteq Fields
    /\ done \in BOOLEAN

DisjointEditsLossless ==
    done => \A f \in Fields :
        /\ ((ours[f] # 0 /\ theirs[f] = 0) => (merged[f] = ours[f] /\ f \notin conflicts))
        /\ ((ours[f] = 0 /\ theirs[f] # 0) => (merged[f] = theirs[f] /\ f \notin conflicts))

DivergentEditFlagged ==
    done => \A f \in Fields :
        (ours[f] # 0 /\ theirs[f] # 0 /\ ours[f] # theirs[f]) => (f \in conflicts)

Init ==
    /\ ours = [f \in Fields |-> 0]
    /\ theirs = [f \in Fields |-> 0]
    /\ merged = [f \in Fields |-> 0]
    /\ conflicts = {}
    /\ done = FALSE

EditOurs(f, v) ==
    /\ ~done
    /\ f \in Fields
    /\ v \in Vals
    /\ ours[f] # v
    /\ ours' = [ours EXCEPT ![f] = v]
    /\ UNCHANGED <<theirs, merged, conflicts, done>>

EditTheirs(f, v) ==
    /\ ~done
    /\ f \in Fields
    /\ v \in Vals
    /\ theirs[f] # v
    /\ theirs' = [theirs EXCEPT ![f] = v]
    /\ UNCHANGED <<ours, merged, conflicts, done>>

RunMerge ==
    /\ ~done
    /\ merged' = [f \in Fields |->
            IF ours[f] # 0 /\ theirs[f] = 0 THEN ours[f]
            ELSE IF ours[f] = 0 /\ theirs[f] # 0 THEN theirs[f]
            ELSE ours[f]]
    /\ conflicts' = {f \in Fields : ours[f] # 0 /\ theirs[f] # 0 /\ ours[f] # theirs[f]}
    /\ done' = TRUE
    /\ UNCHANGED <<ours, theirs>>

ResetMerge ==
    /\ done
    /\ ours' = [f \in Fields |-> 0]
    /\ theirs' = [f \in Fields |-> 0]
    /\ merged' = [f \in Fields |-> 0]
    /\ conflicts' = {}
    /\ done' = FALSE

Next ==
    \/ \E f \in Fields, v \in Vals : EditOurs(f, v)
    \/ \E f \in Fields, v \in Vals : EditTheirs(f, v)
    \/ RunMerge
    \/ ResetMerge

Spec == Init /\ [][Next]_vars
=============================================================================
