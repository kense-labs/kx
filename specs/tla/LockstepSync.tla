---- MODULE LockstepSync ----
EXTENDS Integers, FiniteSets

CONSTANTS Peers, MaxTurn, Hashes

VARIABLES execTurn, received, hashes, desync, desyncTurn
vars == <<execTurn, received, hashes, desync, desyncTurn>>

Turns == 0..MaxTurn

Init ==
    /\ execTurn = 0
    /\ received = [t \in Turns |-> {}]
    /\ hashes = [t \in Turns |-> [p \in Peers |-> 0]]
    /\ desync = FALSE
    /\ desyncTurn = -1

SubmitTurn(p, t) ==
    /\ ~desync
    /\ t >= execTurn
    /\ t \in Turns
    /\ ~(p \in received[t])
    /\ received' = [received EXCEPT ![t] = @ \cup {p}]
    /\ UNCHANGED <<execTurn, hashes, desync, desyncTurn>>

AdvanceTurn ==
    /\ ~desync
    /\ execTurn \in Turns
    /\ received[execTurn] = Peers
    /\ execTurn' = execTurn + 1
    /\ UNCHANGED <<received, hashes, desync, desyncTurn>>

ReportHash(p, t, h) ==
    /\ t < execTurn
    /\ t \in Turns
    /\ h \in Hashes
    /\ hashes[t][p] = 0
    /\ LET newH == [hashes EXCEPT ![t][p] = h]
           diverged == \E q \in Peers : newH[t][q] # 0 /\ newH[t][q] # h
       IN /\ hashes' = newH
          /\ IF diverged
             THEN /\ desync' = TRUE
                  /\ desyncTurn' = IF desyncTurn = -1 \/ t < desyncTurn THEN t ELSE desyncTurn
             ELSE UNCHANGED <<desync, desyncTurn>>
    /\ UNCHANGED <<execTurn, received>>

Next ==
    \/ \E p \in Peers, t \in Turns : SubmitTurn(p, t)
    \/ AdvanceTurn
    \/ \E p \in Peers, t \in Turns, h \in Hashes : ReportHash(p, t, h)
    \/ ((desync \/ execTurn > MaxTurn) /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

\* Safety Invariants
BoundedExecTurn == execTurn >= 0 /\ execTurn <= MaxTurn + 1

AdvanceRequiresAllPeers ==
    \A t \in Turns : (t < execTurn) => (received[t] = Peers)

DesyncImpliesRealDivergence ==
    desync =>
        /\ desyncTurn \in Turns
        /\ \E p, q \in Peers : hashes[desyncTurn][p] # 0 /\ hashes[desyncTurn][q] # 0 /\ hashes[desyncTurn][p] # hashes[desyncTurn][q]

DivergenceAlwaysDetected ==
    (\E t \in Turns, p, q \in Peers : hashes[t][p] # 0 /\ hashes[t][q] # 0 /\ hashes[t][p] # hashes[t][q]) => desync
====
