----------------------- MODULE EnhancedInputStack ---------------------------
\* Anchored to: engine/domain/enhanced_input.k (set_context, evaluate).
\* Proves higher-priority active Input Mapping Context strictly consumes/blocks
\* conflicting key bindings in lower-priority contexts and releases cleanly when popped!
EXTENDS Integers

CONSTANTS Contexts

VARIABLES
    active,     \* subset of Contexts currently active (ID = priority)
    keyDown,    \* whether the shared physical key is pressed
    owner       \* winning context ID consuming the key (0 = none)

vars == <<active, keyDown, owner>>

MaxIn(S) == CHOOSE x \in S : \A y \in S : x >= y

TypeOK ==
    /\ active \subseteq Contexts
    /\ keyDown \in BOOLEAN
    /\ owner \in Contexts \cup {0}

\* When key is pressed and any context is active, strictly the highest-priority context owns it!
HighestActiveOwnsKey ==
    IF keyDown /\ active # {}
    THEN owner \in active /\ (\A c \in active : owner >= c)
    ELSE owner = 0

Init ==
    /\ active = {}
    /\ keyDown = FALSE
    /\ owner = 0

PushContext(c) ==
    /\ c \in Contexts
    /\ c \notin active
    /\ LET nextA == active \cup {c} IN
       /\ active' = nextA
       /\ owner' = IF keyDown THEN MaxIn(nextA) ELSE 0
    /\ UNCHANGED keyDown

PopContext(c) ==
    /\ c \in active
    /\ LET nextA == active \ {c} IN
       /\ active' = nextA
       /\ owner' = IF keyDown /\ nextA # {} THEN MaxIn(nextA) ELSE 0
    /\ UNCHANGED keyDown

PressKey(top) ==
    /\ ~keyDown
    /\ keyDown' = TRUE
    /\ IF active = {}
       THEN top = 0 /\ owner' = 0
       ELSE top \in active /\ (\A c \in active : top >= c) /\ owner' = top
    /\ UNCHANGED active

ReleaseKey ==
    /\ keyDown
    /\ keyDown' = FALSE
    /\ owner' = 0
    /\ UNCHANGED active

Next ==
    \/ \E c \in Contexts : PushContext(c)
    \/ \E c \in Contexts : PopContext(c)
    \/ \E t \in Contexts \cup {0} : PressKey(t)
    \/ ReleaseKey

Spec == Init /\ [][Next]_vars
=============================================================================
