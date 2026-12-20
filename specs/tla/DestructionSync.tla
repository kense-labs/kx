---- MODULE DestructionSync ----
\* sync: 2960007d294285287931e87c4ba3b92ddba8fbf0
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS Clients, MaxEpoch, MaxEvents

\* anchor seats: engine/domain/session.k:19-29@2960007
\* anchor epoch: engine/domain/net_sync.k:29@2960007
\* anchor lastSeq: engine/domain/net_sync.k:31@2960007
\* anchor log: engine/domain/net_sync.k:33@2960007
\* anchor inflight: model-only — in-flight HTTP /event requests carrying client-observed epoch
\* anchor cEpoch: model-only — last epoch observed by each client after /join or /poll
\* anchor cSeq: model-only — last sequence number replayed by each client
\* anchor cLog: model-only — local replayed event log per client
VARIABLES seats, epoch, lastSeq, log, inflight, cEpoch, cSeq, cLog
vars == <<seats, epoch, lastSeq, log, inflight, cEpoch, cSeq, cLog>>

Seated(c) == seats[1] = c \/ seats[2] = c

Init == /\ seats = [s \in {1, 2} |-> 0]
        /\ epoch = 1
        /\ lastSeq = 0
        /\ log = <<>>
        /\ inflight = {}
        /\ cEpoch = [c \in Clients |-> 1]
        /\ cSeq = [c \in Clients |-> 0]
        /\ cLog = [c \in Clients |-> <<>>]

\* Seat admission: first client becomes host (seat 1), second becomes guest (seat 2).
\* anchor JoinRoom: engine/domain/session.k:38-52@2960007
\* anchor JoinRoom: games/breach/bin/breach_server.k:101-118@2960007
JoinRoom ==
    /\ \E c \in Clients :
         /\ ~Seated(c)
         /\ IF seats[1] = 0
            THEN seats' = [seats EXCEPT ![1] = c]
            ELSE /\ seats[2] = 0
                 /\ seats' = [seats EXCEPT ![2] = c]
         /\ cEpoch' = [cEpoch EXCEPT ![c] = epoch]
         /\ cSeq' = [cSeq EXCEPT ![c] = 0]
         /\ cLog' = [cLog EXCEPT ![c] = <<>>]
    /\ UNCHANGED <<epoch, lastSeq, log, inflight>>

\* Seat departure: host leaving clears both seats; guest leaving clears only seat 2.
\* anchor LeaveRoom: engine/domain/session.k:54-63@2960007
LeaveRoom ==
    /\ \E c \in Clients :
         /\ Seated(c)
         /\ IF seats[1] = c
            THEN seats' = [s \in {1, 2} |-> 0]
            ELSE seats' = [seats EXCEPT ![2] = 0]
    /\ UNCHANGED <<epoch, lastSeq, log, inflight, cEpoch, cSeq, cLog>>

\* A seated client sends an /event tagged with its locally known epoch (may become stale).
\* anchor SendCommand: games/breach/bin/breach_server.k:119-135@2960007
SendCommand ==
    /\ \E c \in Clients :
         /\ Seated(c)
         /\ Cardinality(inflight) < 2
         /\ LET req == [client |-> c, ep |-> cEpoch[c]] IN
            /\ req \notin inflight
            /\ inflight' = inflight \cup {req}
    /\ UNCHANGED <<seats, epoch, lastSeq, log, cEpoch, cSeq, cLog>>

\* Authoritative server processes an in-flight /event: rejects stale epochs or unseated clients,
\* otherwise commits monotonically with seq = lastSeq + 1.
\* anchor CommitEvent: engine/domain/net_sync.k:72-96@2960007
\* anchor CommitEvent: games/breach/bin/breach_server.k:136-151@2960007
CommitEvent ==
    /\ \E req \in inflight :
         /\ inflight' = inflight \ {req}
         /\ IF Seated(req.client) /\ req.ep = epoch /\ lastSeq < MaxEvents
            THEN /\ lastSeq' = lastSeq + 1
                 /\ log' = Append(log, [seq |-> lastSeq + 1, epoch |-> req.ep, client |-> req.client])
            ELSE UNCHANGED <<lastSeq, log>>
    /\ UNCHANGED <<seats, epoch, cEpoch, cSeq, cLog>>

\* Host triggers /reset: advances epoch, clears log and lastSeq (stale in-flight commands remain).
\* anchor ResetEpoch: engine/domain/net_sync.k:49-58@2960007
\* anchor ResetEpoch: games/breach/bin/breach_server.k:170-182@2960007
ResetEpoch ==
    /\ seats[1] # 0
    /\ epoch < MaxEpoch
    /\ epoch' = epoch + 1
    /\ lastSeq' = 0
    /\ log' = <<>>
    /\ UNCHANGED <<seats, inflight, cEpoch, cSeq, cLog>>

\* Seated client polls /poll and catches up on all missing events in the current epoch.
\* anchor PollSync: games/breach/bin/breach_server.k:152-169@2960007
PollSync ==
    /\ \E c \in Clients :
         /\ Seated(c)
         /\ (cEpoch[c] # epoch \/ cSeq[c] < lastSeq)
         /\ cEpoch' = [cEpoch EXCEPT ![c] = epoch]
         /\ cSeq' = [cSeq EXCEPT ![c] = lastSeq]
         /\ cLog' = [cLog EXCEPT ![c] = log]
    /\ UNCHANGED <<seats, epoch, lastSeq, log, inflight>>

\* Terminal stuttering step once max epoch and max events are reached and caught up.
\* anchor Done: model-only — finite termination witness keeping deadlock check enabled
Done ==
    /\ epoch = MaxEpoch
    /\ lastSeq = MaxEvents
    /\ inflight = {}
    /\ \A c \in Clients : Seated(c) => (cEpoch[c] = epoch /\ cSeq[c] = lastSeq)
    /\ UNCHANGED vars

Next == JoinRoom \/ LeaveRoom \/ SendCommand \/ CommitEvent \/ ResetEpoch \/ PollSync \/ Done

\* Safety Invariants
MonotonicEventSeq ==
    /\ Len(log) = lastSeq
    /\ \A i \in 1..Len(log) : log[i].seq = i

NoPostResetLeak ==
    \A i \in 1..Len(log) : log[i].epoch = epoch

ClientConvergence ==
    \A c \in Clients : (Seated(c) /\ cEpoch[c] = epoch /\ cSeq[c] = lastSeq) => cLog[c] = log

HostSeatInvariant ==
    seats[1] = 0 => seats[2] = 0
====
