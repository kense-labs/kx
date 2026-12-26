---------------------- MODULE WorldPartitionDiskSync -----------------------
EXTENDS Naturals, FiniteSets

CONSTANTS Cells
VARIABLES diskState, hlodLive, fullLive

vars == <<diskState, hlodLive, fullLive>>

Init ==
    /\ diskState = [c \in Cells |-> "hlod"]
    /\ hlodLive = Cells
    /\ fullLive = {}

BeginStreamFull(c) ==
    /\ c \in Cells
    /\ diskState[c] = "hlod"
    /\ diskState' = [diskState EXCEPT ![c] = "loading"]
    /\ UNCHANGED <<hlodLive, fullLive>>

CompleteStreamFull(c) ==
    /\ c \in Cells
    /\ diskState[c] = "loading"
    /\ diskState' = [diskState EXCEPT ![c] = "full"]
    /\ hlodLive' = hlodLive \ {c}
    /\ fullLive' = fullLive \union {c}

CancelStreamFull(c) ==
    /\ c \in Cells
    /\ diskState[c] = "loading"
    /\ diskState' = [diskState EXCEPT ![c] = "hlod"]
    /\ UNCHANGED <<hlodLive, fullLive>>

UnloadToHlod(c) ==
    /\ c \in Cells
    /\ diskState[c] = "full"
    /\ diskState' = [diskState EXCEPT ![c] = "hlod"]
    /\ fullLive' = fullLive \ {c}
    /\ hlodLive' = hlodLive \union {c}

Next ==
    \/ \E c \in Cells : BeginStreamFull(c)
    \/ \E c \in Cells : CompleteStreamFull(c)
    \/ \E c \in Cells : CancelStreamFull(c)
    \/ \E c \in Cells : UnloadToHlod(c)

TypeOK ==
    /\ diskState \in [Cells -> {"hlod", "loading", "full"}]
    /\ hlodLive \subseteq Cells
    /\ fullLive \subseteq Cells

NoMissingOrDuplicateCell ==
    /\ hlodLive \cap fullLive = {}
    /\ hlodLive \union fullLive = Cells

Spec == Init /\ [][Next]_vars
=============================================================================
