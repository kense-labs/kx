---------------------- MODULE VsmShadowCacheCoherence -----------------------
\* Anchored to: engine/domain/vsm_pages.k (invalidate_rect, build_gpu_page_table)
\* & engine/application/shaders_vsm.k (VSM_RESOLVE_SHADOW_CS).
\* Proves dynamic-object motion invalidates covered VSM pages before GPU page-table upload so
\* VSM_RESOLVE_SHADOW_CS NEVER samples stale shadow depth for a moved occluder!
EXTENDS Integers

CONSTANTS Pages, MaxEpoch

VARIABLES
    phase,        \* "Render" | "Resolve"
    sceneEpoch,   \* [Pages -> 0..MaxEpoch]: true occluder geometry epoch covering each virtual page
    cachedEpoch,  \* [Pages -> 0..MaxEpoch]: epoch currently baked into physical atlas tile
    dirty,        \* [Pages -> BOOLEAN]: page marked dirty in vsm_pages::Pool
    ptValid       \* [Pages -> BOOLEAN]: GPU page-table valid bit uploaded to VSM_RESOLVE_SHADOW_CS

vars == <<phase, sceneEpoch, cachedEpoch, dirty, ptValid>>

TypeOK ==
    /\ phase \in {"Render", "Resolve"}
    /\ sceneEpoch \in [Pages -> 0..MaxEpoch]
    /\ cachedEpoch \in [Pages -> 0..MaxEpoch]
    /\ dirty \in [Pages -> BOOLEAN]
    /\ ptValid \in [Pages -> BOOLEAN]

\* Any page currently exposed as valid in the GPU Page Table during Resolve MUST match current sceneEpoch!
NoStaleShadowSample ==
    (phase = "Resolve") => (\A p \in Pages : ptValid[p] => (cachedEpoch[p] = sceneEpoch[p]))

\* Dirty pages are NEVER marked valid in the GPU Page Table!
DirtyNeverMapped ==
    (phase = "Resolve") => (\A p \in Pages : dirty[p] => ~ptValid[p])

Init ==
    /\ phase = "Render"
    /\ sceneEpoch = [p \in Pages |-> 0]
    /\ cachedEpoch = [p \in Pages |-> 0]
    /\ dirty = [p \in Pages |-> FALSE]
    /\ ptValid = [p \in Pages |-> TRUE]

MoveOccluder(p) ==
    /\ phase \in {"Render", "Resolve"}
    /\ p \in Pages
    /\ sceneEpoch' = [sceneEpoch EXCEPT ![p] = IF @ < MaxEpoch THEN @ + 1 ELSE 0]
    /\ dirty' = [dirty EXCEPT ![p] = TRUE]
    /\ ptValid' = [ptValid EXCEPT ![p] = FALSE]
    /\ phase' = "Render"
    /\ UNCHANGED <<cachedEpoch>>

RasterDirtyPage(p) ==
    /\ phase = "Render"
    /\ p \in Pages
    /\ dirty[p]
    /\ cachedEpoch' = [cachedEpoch EXCEPT ![p] = sceneEpoch[p]]
    /\ dirty' = [dirty EXCEPT ![p] = FALSE]
    /\ UNCHANGED <<phase, sceneEpoch, ptValid>>

UploadPageTableAndResolve ==
    /\ phase = "Render"
    /\ ptValid' = [p \in Pages |-> ~dirty[p]]
    /\ phase' = "Resolve"
    /\ UNCHANGED <<sceneEpoch, cachedEpoch, dirty>>

Next ==
    \/ \E p \in Pages : MoveOccluder(p)
    \/ \E p \in Pages : RasterDirtyPage(p)
    \/ UploadPageTableAndResolve

Spec == Init /\ [][Next]_vars
=============================================================================
