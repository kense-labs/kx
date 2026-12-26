----------------------- MODULE PakOverlayPriority ---------------------------
\* Anchored to: engine/domain/pak_archive.k (PakStack, stack_mount_layer, stack_resolve_layer).
\* Proves highest-priority active mounted DLC/Patch .kxpak ALWAYS shadows lower-priority
\* base archives and falls back cleanly when unmounted!
EXTENDS Integers

CONSTANTS Layers

VARIABLES
    mounted,    \* subset of Layers currently mounted (layer ID = priority)
    hasAsset,   \* subset of Layers containing the target asset path
    winner,     \* resolved winning layer ID (0 = not found)
    dirty       \* TRUE while stack changed and awaits resolve

vars == <<mounted, hasAsset, winner, dirty>>

TypeOK ==
    /\ mounted \subseteq Layers
    /\ hasAsset \subseteq Layers
    /\ winner \in Layers \cup {0}
    /\ dirty \in BOOLEAN

\* After resolve, winner is ALWAYS the highest-priority mounted layer holding the asset!
HighestPriorityWins ==
    (~dirty) =>
        LET active == mounted \cap hasAsset IN
        IF active = {}
        THEN winner = 0
        ELSE winner \in active /\ (\A k \in active : winner >= k)

Init ==
    /\ mounted = {}
    /\ hasAsset = {}
    /\ winner = 0
    /\ dirty = FALSE

MountLayer(l, contains) ==
    /\ l \in Layers
    /\ l \notin mounted
    /\ contains \in BOOLEAN
    /\ mounted' = mounted \cup {l}
    /\ hasAsset' = IF contains THEN hasAsset \cup {l} ELSE hasAsset \ {l}
    /\ dirty' = TRUE
    /\ UNCHANGED winner

UnmountLayer(l) ==
    /\ l \in mounted
    /\ mounted' = mounted \ {l}
    /\ dirty' = TRUE
    /\ UNCHANGED <<hasAsset, winner>>

ResolveFound(l) ==
    /\ dirty = TRUE
    /\ LET active == mounted \cap hasAsset IN
       /\ l \in active
       /\ \A k \in active : l >= k
       /\ winner' = l
       /\ dirty' = FALSE
    /\ UNCHANGED <<mounted, hasAsset>>

ResolveMissing ==
    /\ dirty = TRUE
    /\ (mounted \cap hasAsset) = {}
    /\ winner' = 0
    /\ dirty' = FALSE
    /\ UNCHANGED <<mounted, hasAsset>>

Next ==
    \/ \E l \in Layers, c \in BOOLEAN : MountLayer(l, c)
    \/ \E l \in Layers : UnmountLayer(l)
    \/ \E l \in Layers : ResolveFound(l)
    \/ ResolveMissing

Spec == Init /\ [][Next]_vars
=============================================================================
