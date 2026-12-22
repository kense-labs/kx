---- MODULE UndoRedoTransaction ----
\* sync: 9f513e297df4560f5c85d9b9101b8b936540f7f2
EXTENDS Naturals, Sequences

CONSTANTS Cap, MaxOps, Vals

\* anchor cursor: engine/domain/undo_redo.k:38@9f513e2
\* anchor count: engine/domain/undo_redo.k:39@9f513e2
\* anchor hist: engine/domain/undo_redo.k:37@9f513e2
\* anchor curState: model-only — current document value modified by Commit / Undo / Redo
\* anchor lastWasCommit: model-only — witness flag true immediately after CommitAction or CommitMergedAction
\* anchor ops: model-only — bounded history operation counter
VARIABLES cursor, count, hist, curState, lastWasCommit, ops
vars == <<cursor, count, hist, curState, lastWasCommit, ops>>

Init ==
    /\ cursor = 0
    /\ count = 0
    /\ hist = <<>>
    /\ curState = 0
    /\ lastWasCommit = FALSE
    /\ ops = 0

\* Commit a new undoable transaction: truncates any forward redo branch and ring-evicts oldest when full.
\* anchor CommitAction: engine/domain/undo_redo.k:64-67@9f513e2
\* anchor CommitAction: engine/domain/undo_redo.k:115-130@9f513e2
CommitAction ==
    /\ ops < MaxOps
    /\ \E v \in Vals :
         LET entry == [old |-> curState, new |-> v]
             base == SubSeq(hist, 1, cursor)
             nextHist == IF cursor < Cap
                         THEN Append(base, entry)
                         ELSE Append(Tail(base), entry)
         IN /\ hist' = nextHist
            /\ cursor' = IF cursor < Cap THEN cursor + 1 ELSE Cap
            /\ count' = Len(nextHist)
            /\ curState' = v
            /\ lastWasCommit' = TRUE
            /\ ops' = ops + 1

\* Godot MERGE_ENDS / MERGE_ALL: coalesce repeated edit onto top entry at history head, preserving old state.
\* anchor CommitMergedAction: engine/domain/undo_redo.k:105-114@9f513e2
CommitMergedAction ==
    /\ ops < MaxOps
    /\ cursor > 0 /\ cursor = count
    /\ \E v \in Vals :
         /\ hist' = [hist EXCEPT ![cursor] = [old |-> hist[cursor].old, new |-> v]]
         /\ curState' = v
         /\ lastWasCommit' = TRUE
         /\ ops' = ops + 1
    /\ UNCHANGED <<cursor, count>>

\* Undo the entry at cursor and restore its exact pre-edit state.
\* anchor UndoAction: engine/domain/undo_redo.k:56-59@9f513e2
\* anchor UndoAction: engine/domain/undo_redo.k:132-139@9f513e2
UndoAction ==
    /\ ops < MaxOps
    /\ cursor > 0
    /\ curState' = hist[cursor].old
    /\ cursor' = cursor - 1
    /\ lastWasCommit' = FALSE
    /\ ops' = ops + 1
    /\ UNCHANGED <<count, hist>>

\* Redo the next entry above cursor and restore its exact post-edit state.
\* anchor RedoAction: engine/domain/undo_redo.k:60-63@9f513e2
\* anchor RedoAction: engine/domain/undo_redo.k:141-148@9f513e2
RedoAction ==
    /\ ops < MaxOps
    /\ cursor < count
    /\ curState' = hist[cursor + 1].new
    /\ cursor' = cursor + 1
    /\ lastWasCommit' = FALSE
    /\ ops' = ops + 1
    /\ UNCHANGED <<count, hist>>

\* Clear all undo/redo history while preserving current document state.
\* anchor ClearHistory: engine/domain/undo_redo.k:55@9f513e2
\* anchor ClearHistory: engine/domain/undo_redo.k:78-82@9f513e2
ClearHistory ==
    /\ ops < MaxOps
    /\ count > 0
    /\ cursor' = 0
    /\ count' = 0
    /\ hist' = <<>>
    /\ lastWasCommit' = FALSE
    /\ ops' = ops + 1
    /\ UNCHANGED curState

\* Finite termination witness keeping deadlock check enabled.
\* anchor Done: model-only — finite termination witness keeping deadlock check enabled
Done ==
    /\ ops = MaxOps
    /\ UNCHANGED vars

Next ==
    \/ CommitAction
    \/ CommitMergedAction
    \/ UndoAction
    \/ RedoAction
    \/ ClearHistory
    \/ Done

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ cursor \in 0..(Cap + 1)
    /\ count \in 0..(Cap + 1)
    /\ Len(hist) <= Cap + 1
    /\ \A i \in 1..Len(hist) : hist[i].old \in ({0} \cup Vals) /\ hist[i].new \in Vals
    /\ curState \in ({0} \cup Vals)
    /\ lastWasCommit \in BOOLEAN
    /\ ops \in 0..MaxOps

CursorWithinBounds ==
    /\ cursor >= 0
    /\ cursor <= count
    /\ count <= Cap
    /\ Len(hist) = count

CommitTruncatesRedo ==
    lastWasCommit => (cursor = count /\ Len(hist) = cursor)

UndoRedoRestoresExactState ==
    /\ (cursor > 0 => curState = hist[cursor].new)
    /\ (cursor < count => curState = hist[cursor + 1].old)
    /\ \A i \in 1..(count - 1) : hist[i].new = hist[i + 1].old
====
