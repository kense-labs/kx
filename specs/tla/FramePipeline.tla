--------------------------- MODULE FramePipeline ---------------------------
EXTENDS Naturals, FiniteSets

CONSTANTS MaxFrames, MaxInstances
Ctx == 0..1
NoActive == 2
States == {"free", "recording", "submitted"}

VARIABLES state, active, started, submitted, completed, checksum
vars == <<state, active, started, submitted, completed, checksum>>

Init ==
    /\ state = [c \in Ctx |-> "free"]
    /\ active = NoActive
    /\ started = 0
    /\ submitted = 0
    /\ completed = 0
    /\ checksum = [c \in Ctx |-> 0]

Begin ==
    /\ active = NoActive
    /\ started < MaxFrames
    /\ \E c \in Ctx : state[c] = "free"
    /\ LET c == CHOOSE x \in Ctx : state[x] = "free" IN
       /\ state' = [state EXCEPT ![c] = "recording"]
       /\ active' = c
       /\ started' = started + 1
       /\ UNCHANGED <<submitted, completed, checksum>>

Record ==
    /\ active \in Ctx
    /\ state[active] = "recording"
    /\ checksum' = [checksum EXCEPT ![active] = checksum[active] + 1]
    /\ UNCHANGED <<state, active, started, submitted, completed>>

Submit ==
    /\ active \in Ctx
    /\ state[active] = "recording"
    /\ state' = [state EXCEPT ![active] = "submitted"]
    /\ active' = NoActive
    /\ submitted' = submitted + 1
    /\ UNCHANGED <<started, completed, checksum>>

Reclaim ==
    /\ active = NoActive
    /\ \E c \in Ctx : state[c] = "submitted"
    /\ LET c == CHOOSE x \in Ctx : state[x] = "submitted" IN
       /\ state' = [state EXCEPT ![c] = "free"]
       /\ completed' = completed + 1
       /\ UNCHANGED <<active, started, submitted, checksum>>

Next == Begin \/ Record \/ Submit \/ Reclaim
Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ state \in [Ctx -> States]
    /\ active \in {NoActive} \cup Ctx
    /\ started \in 0..MaxFrames
    /\ submitted \in 0..MaxFrames
    /\ completed \in 0..MaxFrames
    /\ checksum \in [Ctx -> Nat]

NoDoubleRecording ==
    Cardinality({c \in Ctx : state[c] = "recording"}) <= 1

NoMoreThanTwoLive ==
    Cardinality({c \in Ctx : state[c] # "free"}) <= 2

StartedConservation ==
    started = submitted + completed + Cardinality({c \in Ctx : state[c] = "recording"})

SubmittedConsistency ==
    submitted = completed + Cardinality({c \in Ctx : state[c] = "submitted"})
=============================================================================
