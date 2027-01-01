--------------------------- MODULE FramePipeline ---------------------------
EXTENDS Naturals, FiniteSets

CONSTANTS MaxFrames, MaxInstances, MaxSerial
Ctx == 0..2
NoActive == 3
States == {"free", "recording", "submitted"}

VARIABLES state, active, started, submitted, completed, checksum,
          nextSerial, completedSerial, ctxSerial
vars == <<state, active, started, submitted, completed, checksum,
           nextSerial, completedSerial, ctxSerial>>

Init ==
    /\ state = [c \in Ctx |-> "free"]
    /\ active = NoActive
    /\ started = 0
    /\ submitted = 0
    /\ completed = 0
    /\ checksum = [c \in Ctx |-> 0]
    /\ nextSerial = 1
    /\ completedSerial = 0
    /\ ctxSerial = [c \in Ctx |-> 0]

Begin ==
    /\ active = NoActive
    /\ started < MaxFrames
    /\ \E c \in Ctx : state[c] = "free"
    /\ LET c == CHOOSE x \in Ctx : state[x] = "free" IN
       /\ state' = [state EXCEPT ![c] = "recording"]
       /\ active' = c
       /\ started' = started + 1
    /\ UNCHANGED <<submitted, completed, checksum, nextSerial, completedSerial, ctxSerial>>

Record ==
    /\ active \in Ctx
    /\ state[active] = "recording"
    /\ checksum' = [checksum EXCEPT ![active] = checksum[active] + 1]
    /\ UNCHANGED <<state, active, started, submitted, completed,
                   nextSerial, completedSerial, ctxSerial>>

Submit ==
    /\ active \in Ctx
    /\ state[active] = "recording"
    /\ state' = [state EXCEPT ![active] = "submitted"]
    /\ active' = NoActive
    /\ submitted' = submitted + 1
    /\ ctxSerial' = [ctxSerial EXCEPT ![active] = nextSerial]
    /\ nextSerial' = nextSerial + 1
    /\ UNCHANGED <<started, completed, checksum, completedSerial>>

FenceComplete ==
    /\ completedSerial < nextSerial - 1
    /\ completedSerial' \in completedSerial..(nextSerial - 1)
    /\ UNCHANGED <<state, active, started, submitted, completed, checksum,
                   nextSerial, ctxSerial>>

Reclaim ==
    /\ active = NoActive
    /\ \E c \in Ctx : state[c] = "submitted" /\ ctxSerial[c] <= completedSerial
    /\ LET c == CHOOSE x \in Ctx : state[x] = "submitted" /\ ctxSerial[x] <= completedSerial IN
       /\ state' = [state EXCEPT ![c] = "free"]
       /\ completed' = completed + 1
       /\ ctxSerial' = [ctxSerial EXCEPT ![c] = 0]
       /\ UNCHANGED <<active, started, submitted, checksum,
                      nextSerial, completedSerial>>

Next == Begin \/ Record \/ Submit \/ FenceComplete \/ Reclaim
Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ state \in [Ctx -> States]
    /\ active \in {NoActive} \cup Ctx
    /\ started \in 0..MaxFrames
    /\ submitted \in 0..MaxFrames
    /\ completed \in 0..MaxFrames
    /\ checksum \in [Ctx -> Nat]
    /\ nextSerial \in 1..(MaxSerial + 1)
    /\ completedSerial \in 0..MaxSerial
    /\ ctxSerial \in [Ctx -> 0..MaxSerial]

NoDoubleRecording ==
    Cardinality({c \in Ctx : state[c] = "recording"}) <= 1

NoMoreThanMaxLive ==
    Cardinality({c \in Ctx : state[c] # "free"}) <= 3

StartedConservation ==
    started = submitted + completed + Cardinality({c \in Ctx : state[c] = "recording"})

SubmittedConsistency ==
    submitted = completed + Cardinality({c \in Ctx : state[c] = "submitted"})

FenceCompletionBound ==
    completed <= completedSerial

RetiredContextsClearSerial ==
    \A c \in Ctx : state[c] = "free" => ctxSerial[c] = 0

FenceSerialMonotonic ==
    completedSerial <= nextSerial - 1
=============================================================================
