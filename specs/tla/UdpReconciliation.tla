---- MODULE UdpReconciliation ----
\* sync: 10ef572d2bd890c308e3a69b28357866c80bd528
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS MaxSeq, MaxPending, MaxEpoch

\* anchor epoch: engine/domain/net_udp.k:43@10ef572
\* anchor srvSeq: engine/domain/net_udp.k:42@10ef572
\* anchor srvState: engine/domain/net_udp.k:44-48@10ef572
\* anchor cliEpoch: engine/domain/net_udp.k:52@10ef572
\* anchor cliNextSeq: engine/domain/net_udp.k:54@10ef572
\* anchor cliLastAck: engine/domain/net_udp.k:55@10ef572
\* anchor cliState: engine/domain/net_udp.k:52@10ef572
\* anchor pending: engine/domain/net_udp.k:53@10ef572
\* anchor inWire: model-only — lossy/reordering/duplicating UDP input datagram channel
\* anchor snapWire: model-only — lossy/reordering/duplicating UDP snapshot datagram channel
\* anchor ackRegressed: model-only — witness flag detecting non-monotonic ack within an epoch
VARIABLES epoch, srvSeq, srvState, cliEpoch, cliNextSeq, cliLastAck, cliState, pending, inWire, snapWire, ackRegressed
vars == <<epoch, srvSeq, srvState, cliEpoch, cliNextSeq, cliLastAck, cliState, pending, inWire, snapWire, ackRegressed>>

RECURSIVE SumSeq(_)
SumSeq(s) == IF Len(s) = 0 THEN 0 ELSE Head(s).d + SumSeq(Tail(s))

RECURSIVE KeepAfter(_, _)
KeepAfter(s, a) ==
    IF Len(s) = 0 THEN <<>>
    ELSE IF Head(s).seq > a THEN <<Head(s)>> \o KeepAfter(Tail(s), a)
    ELSE KeepAfter(Tail(s), a)

Init ==
    /\ epoch = 1
    /\ srvSeq = 0
    /\ srvState = 0
    /\ cliEpoch = 1
    /\ cliNextSeq = 1
    /\ cliLastAck = 0
    /\ cliState = 0
    /\ pending = <<>>
    /\ inWire = {}
    /\ snapWire = {}
    /\ ackRegressed = FALSE

\* Client predicts one fixed-step input locally, appends to bounded ring buffer, and sends UDP input packet.
\* anchor PredictInput: engine/domain/net_udp.k:207-223@10ef572
PredictInput ==
    /\ cliNextSeq <= MaxSeq
    /\ Cardinality(inWire) < 3
    /\ LET d == 1
           cmd == [ep |-> cliEpoch, seq |-> cliNextSeq, d |-> d]
           trimmed == IF Len(pending) >= MaxPending THEN Tail(pending) ELSE pending
       IN /\ pending' = Append(trimmed, cmd)
          /\ cliNextSeq' = cliNextSeq + 1
          /\ cliState' = cliState + d
          /\ inWire' = inWire \cup {cmd}
    /\ UNCHANGED <<epoch, srvSeq, srvState, cliEpoch, cliLastAck, snapWire, ackRegressed>>

\* Lossy UDP network drops an in-flight input datagram.
\* anchor DropInput: model-only — UDP datagram packet loss
DropInput ==
    /\ \E pkt \in inWire : inWire' = inWire \ {pkt}
    /\ UNCHANGED <<epoch, srvSeq, srvState, cliEpoch, cliNextSeq, cliLastAck, cliState, pending, snapWire, ackRegressed>>

\* Authoritative server receives an input packet, steps deterministic kinematics if epoch matches & seq > srvSeq.
\* anchor ServerStep: engine/domain/net_udp.k:189-204@10ef572
ServerStep ==
    /\ \E pkt \in inWire :
         /\ inWire' = inWire \ {pkt}
         /\ IF pkt.ep = epoch /\ pkt.seq > srvSeq
            THEN /\ srvSeq' = pkt.seq
                 /\ srvState' = srvState + pkt.d
            ELSE UNCHANGED <<srvSeq, srvState>>
    /\ UNCHANGED <<epoch, cliEpoch, cliNextSeq, cliLastAck, cliState, pending, snapWire, ackRegressed>>

\* Authoritative server broadcasts a binary UDP snapshot (may be reordered or duplicated on wire).
\* anchor ServerSendSnap: engine/domain/net_udp.k:156-169@10ef572
ServerSendSnap ==
    /\ Cardinality(snapWire) < 3
    /\ LET snap == [ep |-> epoch, ack |-> srvSeq, st |-> srvState] IN
       /\ snap \notin snapWire
       /\ snapWire' = snapWire \cup {snap}
    /\ UNCHANGED <<epoch, srvSeq, srvState, cliEpoch, cliNextSeq, cliLastAck, cliState, pending, inWire, ackRegressed>>

\* Authoritative server advances epoch (scenario reset), zeroing authoritative state & sequence.
\* anchor ServerResetEpoch: engine/domain/net_udp.k:229-236@10ef572
ServerResetEpoch ==
    /\ epoch < MaxEpoch
    /\ epoch' = epoch + 1
    /\ srvSeq' = 0
    /\ srvState' = 0
    /\ UNCHANGED <<cliEpoch, cliNextSeq, cliLastAck, cliState, pending, inWire, snapWire, ackRegressed>>

\* Client reconciles against an incoming UDP snapshot: ignores stale epochs/acks, clears pending on epoch reset,
\* otherwise adopts authoritative state, compacts acked inputs, and deterministically replays unacked inputs.
\* anchor ClientReconcile: engine/domain/net_udp.k:227-256@10ef572
ClientReconcile ==
    /\ \E s \in snapWire :
         /\ snapWire' = snapWire \ {s}
         /\ IF s.ep < cliEpoch
            THEN UNCHANGED <<cliEpoch, cliNextSeq, cliLastAck, cliState, pending, ackRegressed>>
            ELSE IF s.ep > cliEpoch
            THEN /\ cliEpoch' = s.ep
                 /\ cliState' = s.st
                 /\ cliLastAck' = s.ack
                 /\ pending' = <<>>
                 /\ cliNextSeq' = s.ack + 1
                 /\ UNCHANGED ackRegressed
            ELSE IF s.ack < cliLastAck
            THEN UNCHANGED <<cliEpoch, cliNextSeq, cliLastAck, cliState, pending, ackRegressed>>
            ELSE LET kept == KeepAfter(pending, s.ack) IN
                 /\ cliLastAck' = s.ack
                 /\ pending' = kept
                 /\ cliState' = s.st + SumSeq(kept)
                 /\ ackRegressed' = (ackRegressed \/ (s.ack < cliLastAck))
                 /\ UNCHANGED <<cliEpoch, cliNextSeq>>
    /\ UNCHANGED <<epoch, srvSeq, srvState, inWire>>

\* Terminal stuttering step once max epoch is reached and client has converged with empty channels.
\* anchor Done: model-only — finite termination witness keeping deadlock check enabled
Done ==
    /\ epoch = MaxEpoch
    /\ cliEpoch = epoch
    /\ cliLastAck = srvSeq
    /\ Len(pending) = 0
    /\ inWire = {}
    /\ snapWire = {}
    /\ UNCHANGED vars

Next ==
    \/ PredictInput
    \/ DropInput
    \/ ServerStep
    \/ ServerSendSnap
    \/ ServerResetEpoch
    \/ ClientReconcile
    \/ Done

\* Safety Invariants
BoundedPendingInputs ==
    Len(pending) <= MaxPending

MonotonicAck ==
    /\ ~ackRegressed
    /\ (cliEpoch = epoch) => (cliLastAck <= srvSeq)

EpochResetClearsStale ==
    \A i \in 1..Len(pending) : pending[i].ep = cliEpoch /\ pending[i].seq > cliLastAck

StateConvergenceAfterReconcile ==
    (cliEpoch = epoch /\ cliLastAck = srvSeq /\ Len(pending) = 0) => (cliState = srvState)
====
