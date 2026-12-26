----------------------- MODULE FacialBlendNormalized -----------------------
EXTENDS Integers

CONSTANTS MaxW
VARIABLES blink, wide, jaw

vars == <<blink, wide, jaw>>

Init ==
    /\ blink = 0
    /\ wide = 0
    /\ jaw = 0

SetBlink(b) ==
    /\ b \in 0..MaxW
    /\ blink' = b
    /\ wide' = IF wide + b > MaxW THEN MaxW - b ELSE wide
    /\ jaw' = jaw

SetWide(w) ==
    /\ w \in 0..MaxW
    /\ wide' = IF w + blink > MaxW THEN MaxW - blink ELSE w
    /\ blink' = blink
    /\ jaw' = jaw

DriveJaw(j) ==
    /\ j \in 0..MaxW
    /\ jaw' = j
    /\ blink' = blink
    /\ wide' = wide

Next ==
    \/ \E b \in 0..MaxW : SetBlink(b)
    \/ \E w \in 0..MaxW : SetWide(w)
    \/ \E j \in 0..MaxW : DriveJaw(j)

TypeOK ==
    /\ blink \in 0..MaxW
    /\ wide \in 0..MaxW
    /\ jaw \in 0..MaxW

MutualExclInv ==
    blink + wide <= MaxW

Spec == Init /\ [][Next]_vars
=============================================================================
