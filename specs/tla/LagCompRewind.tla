---- MODULE LagCompRewind ----
EXTENDS Naturals

CONSTANTS MaxTick, Window

VARIABLES serverTick, ackTick, lastRewindTick, lastRewindAt
vars == <<serverTick, ackTick, lastRewindTick, lastRewindAt>>

Init ==
    /\ serverTick = 0
    /\ ackTick = 0
    /\ lastRewindTick = 0
    /\ lastRewindAt = 0

AdvanceServer ==
    /\ serverTick < MaxTick
    /\ serverTick' = serverTick + 1
    /\ UNCHANGED <<ackTick, lastRewindTick, lastRewindAt>>

ClientAck(t) ==
    /\ t \in ackTick..serverTick
    /\ t > ackTick
    /\ ackTick' = t
    /\ UNCHANGED <<serverTick, lastRewindTick, lastRewindAt>>

RewindHitbox(req) ==
    /\ req \in 0..MaxTick
    /\ LET minT == IF serverTick > Window THEN serverTick - Window ELSE 0
           clamped == IF req < minT THEN minT ELSE IF req > serverTick THEN serverTick ELSE req
       IN /\ lastRewindTick' = clamped
          /\ lastRewindAt' = serverTick
          /\ UNCHANGED <<serverTick, ackTick>>

Next ==
    \/ AdvanceServer
    \/ \E t \in 0..MaxTick : ClientAck(t)
    \/ \E r \in 0..MaxTick : RewindHitbox(r)
    \/ (serverTick = MaxTick /\ ackTick = MaxTick /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

AckMonotoneBounded == ackTick <= serverTick
RewindWithinHistory == lastRewindTick <= lastRewindAt /\ (lastRewindAt - lastRewindTick) <= Window
====
