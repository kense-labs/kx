---- MODULE PipeModelPipeline ----
\* sync: ffcd2d4425d89de1b1fea9a03b870f256dbad3fd
EXTENDS Naturals, Sequences

CONSTANTS MaxSteps, MaxParts, MaxRuns, Variants

\* anchor phase: engine/domain/model_pipe.k:1295-1306@ffcd2d4
\* anchor steps: engine/domain/model_pipe.k:272-279@ffcd2d4
\* anchor parts: engine/domain/model_pipe.k:1347-1357@ffcd2d4
\* anchor activeVariant: engine/domain/model_pipe.k:1252-1291@ffcd2d4
\* anchor exportedKind: engine/domain/solid_model.k:2172-2439@ffcd2d4
\* anchor exportedFromOk: model-only — witness recording whether last export occurred after done_ok
\* anchor exportedStrictWt: model-only — witness recording whether strict STL export passed watertight check
\* anchor runs: model-only — bounded batch variant invocation counter
VARIABLES phase, steps, parts, activeVariant, exportedKind, exportedFromOk, exportedStrictWt, runs
vars == <<phase, steps, parts, activeVariant, exportedKind, exportedFromOk, exportedStrictWt, runs>>

AllWatertight ==
    /\ Len(parts) > 0
    /\ \A i \in 1..Len(parts) : parts[i].wt

Init ==
    /\ phase = "idle"
    /\ steps = 0
    /\ parts = <<>>
    /\ activeVariant = 0
    /\ exportedKind = "none"
    /\ exportedFromOk = FALSE
    /\ exportedStrictWt = FALSE
    /\ runs = 0

\* Start an isolated `.pipe` evaluation run with variant override, clearing all prior scene/part state.
\* anchor StartEval: engine/domain/model_pipe.k:1295-1333@ffcd2d4
StartEval ==
    /\ runs < MaxRuns
    /\ phase \in {"idle", "done_ok", "done_err"}
    /\ \E v \in Variants :
         /\ phase' = "running"
         /\ steps' = 0
         /\ parts' = <<>>
         /\ activeVariant' = v
         /\ exportedKind' = "none"
         /\ exportedFromOk' = FALSE
         /\ exportedStrictWt' = FALSE
         /\ runs' = runs + 1

\* Execute one bounded statement or pipe modifier step; exceeding MAX_EVAL_STEPS aborts into done_err.
\* anchor EvalPipeStep: engine/domain/model_pipe.k:272-279@ffcd2d4
EvalPipeStep ==
    /\ phase = "running"
    /\ IF steps < MaxSteps
       THEN /\ steps' = steps + 1
            /\ UNCHANGED <<phase, parts, activeVariant, exportedKind, exportedFromOk, exportedStrictWt, runs>>
       ELSE /\ phase' = "done_err"
            /\ UNCHANGED <<steps, parts, activeVariant, exportedKind, exportedFromOk, exportedStrictWt, runs>>

\* Evaluate and commit a new solid part tagged with its watertight status; enforces MAX_STEPS and MAX_PARTS.
\* anchor AddPart: engine/domain/model_pipe.k:1347-1357@ffcd2d4
\* anchor AddPart: engine/domain/model_pipe.k:1523-1531@ffcd2d4
AddPart ==
    /\ phase = "running"
    /\ \E isWt \in BOOLEAN :
         IF steps < MaxSteps /\ Len(parts) < MaxParts
         THEN /\ steps' = steps + 1
              /\ parts' = Append(parts, [wt |-> isWt, varId |-> activeVariant])
              /\ UNCHANGED <<phase, activeVariant, exportedKind, exportedFromOk, exportedStrictWt, runs>>
         ELSE /\ phase' = "done_err"
              /\ UNCHANGED <<steps, parts, activeVariant, exportedKind, exportedFromOk, exportedStrictWt, runs>>

\* Complete evaluation cleanly when at least one part has been built.
\* anchor FinishEvalOk: engine/domain/model_pipe.k:1565-1566@ffcd2d4
FinishEvalOk ==
    /\ phase = "running"
    /\ Len(parts) > 0
    /\ phase' = "done_ok"
    /\ UNCHANGED <<steps, parts, activeVariant, exportedKind, exportedFromOk, exportedStrictWt, runs>>

\* Abort evaluation on lex/parse/math/unknown-op error.
\* anchor FailEval: engine/domain/model_pipe.k:1535-1542@ffcd2d4
FailEval ==
    /\ phase = "running"
    /\ phase' = "done_err"
    /\ UNCHANGED <<steps, parts, activeVariant, exportedKind, exportedFromOk, exportedStrictWt, runs>>

\* Export evaluated scene to GLB or OBJ (requires valid completed eval with >= 1 part).
\* anchor ExportGlbOrObj: engine/domain/solid_model.k:2172-2185@ffcd2d4
\* anchor ExportGlbOrObj: engine/domain/solid_model.k:2432-2443@ffcd2d4
ExportGlbOrObj ==
    /\ phase = "done_ok"
    /\ Len(parts) > 0
    /\ \E fmt \in {"glb", "obj"} :
         /\ exportedKind' = fmt
         /\ exportedFromOk' = (phase = "done_ok")
         /\ exportedStrictWt' = FALSE
    /\ UNCHANGED <<phase, steps, parts, activeVariant, runs>>

\* Export evaluated scene to strict 3D-print STL (gated on done_ok AND AllWatertight).
\* anchor ExportStlStrict: engine/domain/solid_model.k:2386-2405@ffcd2d4
ExportStlStrict ==
    /\ phase = "done_ok"
    /\ AllWatertight
    /\ exportedKind' = "stl_strict"
    /\ exportedFromOk' = (phase = "done_ok")
    /\ exportedStrictWt' = AllWatertight
    /\ UNCHANGED <<phase, steps, parts, activeVariant, runs>>

\* Finite termination witness keeping deadlock check enabled.
\* anchor Done: model-only — finite termination witness keeping deadlock check enabled
Done ==
    /\ runs = MaxRuns
    /\ phase \in {"done_ok", "done_err"}
    /\ UNCHANGED vars

Next ==
    \/ StartEval
    \/ EvalPipeStep
    \/ AddPart
    \/ FinishEvalOk
    \/ FailEval
    \/ ExportGlbOrObj
    \/ ExportStlStrict
    \/ Done

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ phase \in {"idle", "running", "done_ok", "done_err"}
    /\ steps \in 0..(MaxSteps + 1)
    /\ Len(parts) <= MaxParts + 1
    /\ \A i \in 1..Len(parts) : parts[i].wt \in BOOLEAN /\ parts[i].varId \in Variants
    /\ activeVariant \in ({0} \cup Variants)
    /\ exportedKind \in {"none", "glb", "stl_strict", "obj"}
    /\ exportedFromOk \in BOOLEAN
    /\ exportedStrictWt \in BOOLEAN
    /\ runs \in 0..MaxRuns

BudgetBounded ==
    /\ steps <= MaxSteps
    /\ Len(parts) <= MaxParts

ExportRequiresValidEval ==
    /\ (exportedKind # "none" => exportedFromOk /\ phase = "done_ok" /\ Len(parts) > 0)
    /\ (exportedKind = "stl_strict" => exportedStrictWt /\ AllWatertight)

VariantIsolation ==
    \A i \in 1..Len(parts) : parts[i].varId = activeVariant

====
