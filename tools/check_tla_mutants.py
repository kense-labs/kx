#!/usr/bin/env python3
"""Adversarial Planted-Mutant Verification for all 12 KX AI-Native / vNext TLA+ Specs.
Temporarily plants ONE bug into a /tmp copy of each spec (never modifies workspace files!)
and asserts TLC fails with a real invariant violation / counterexample (12/12 mutants caught!).
"""
import os, shutil, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
JAVA = os.environ.get("JAVA", "/opt/homebrew/opt/openjdk/bin/java")
JAR  = os.environ.get("TLA2TOOLS_JAR", os.path.expanduser("~/.cache/model-check-design/tla2tools-1.7.4.jar"))

MUTANTS = [
    ("LockstepSync", "desync' = TRUE", "desync' = FALSE"),
    ("AgentTransaction", "hasBranch' = TRUE", "hasBranch' = FALSE"),
    ("ChunkTerrainSync", "dirty' = [dirty EXCEPT ![c] = Subsystems]", "dirty' = dirty"),
    ("TaskGraphBarrier", "activeCount' = activeCount + 1", "activeCount' = activeCount"),
    ("ResourceLruEviction", "refCnt[s] = 0", "TRUE"),
    ("ClusterBufferLifecycle", "clusterHandles' = 0", "clusterHandles' = 2"),
    ("SignalDispatchCycle", "emitDepth < MaxDepth", "emitDepth <= MaxDepth"),
    ("AnimStateMachine", "/\\ ~isAtomic", "/\\ TRUE"),
    ("RollbackNetcode", "curFrame - (confirmed + 1) < MaxWindow", "curFrame - (confirmed + 1) <= MaxWindow"),
    ("InterestReplication", "usedBytes + Cost <= Budget", "TRUE"),
    ("GoapPlannerTermination", "nodesUsed < MaxNodes", "nodesUsed <= MaxNodes"),
    ("WfcPropagation", "contradiction' = TRUE", "contradiction' = FALSE"),
    ("NaniteClusterDag", "parentSel' = (t >= MidErr)", "parentSel' = (t >= 0)"),
    ("VsmPagePool", "\\A q \\in PhysPages : owner[q] # vk", "TRUE"),
    ("LumenCacheSync", "radEpoch' = sceneEpoch", "radEpoch' = radEpoch"),
    ("VirtualTexStream", "uploadsThisFrame < MaxBudget", "uploadsThisFrame <= MaxBudget"),
    ("AudioBusGraph", "voicePlaying' = FALSE", "voicePlaying' = voicePlaying"),
    ("LagCompRewind", "IF req < minT THEN minT", "IF req < minT THEN 0"),
    ("NaniteTwoPassHiZ", "drawnP2' = occQueue \\cap currVis", "drawnP2' = {}"),
    ("PieSnapshotLifecycle", "hasSnap' = FALSE", "hasSnap' = TRUE"),
    ("LwcOriginRebase", "physOrigin' = nextCam", "physOrigin' = physOrigin"),
    ("NaniteVisBufferSplit", "hwSet' = vSet \\ microMask", "hwSet' = vSet"),
    ("VsmShadowCacheCoherence", "dirty' = [dirty EXCEPT ![p] = TRUE]", "dirty' = dirty"),
    ("SvtFeedbackBudget", "THEN [indSlot EXCEPT ![evicted] = 0, ![vt] = slot]", "THEN [indSlot EXCEPT ![vt] = slot]"),
    ("PcgGraphDeterminism", "\\A q \\in kept : ~Conflict(p, q)", "TRUE"),
    ("StructuralCollapseGraph", "~(\\E u \\in supported, v \\in Nodes \\ supported : Connected(u, v))", "TRUE"),
    ("FroxelTemporalSync", "hasHist' = FALSE", "hasHist' = hasHist"),
    ("BlueprintVmFuelSafety", "fuel' = fuel - 1", "fuel' = fuel"),
    ("PakAssetIntegrity", "/\\ ~corrupt\n    /\\ entryOff >= DataBase", "/\\ TRUE\n    /\\ entryOff >= DataBase"),
    ("AutoExposureAdapt", "targetEv' = NeutralEv", "targetEv' = MaxEv"),
    ("LumenTemporalReproj", "DisocclusionReset ==\n    /\\ hasHist = TRUE\n    /\\ disoccluded' = TRUE\n    /\\ blendAlpha' = MaxAlpha", "DisocclusionReset ==\n    /\\ hasHist = TRUE\n    /\\ disoccluded' = TRUE\n    /\\ blendAlpha' = SteadyAlpha"),
    ("StateTreeTransition", "phase' = IF active # 0 THEN \"exiting\" ELSE \"entering\"", "phase' = \"entering\""),
    ("LandscapeLodStitch", "FinishBalance ==\n    /\\ phase = \"balance\"\n    /\\ Balanced", "FinishBalance ==\n    /\\ phase = \"balance\"\n    /\\ TRUE"),
    ("PakOverlayPriority", "\\A k \\in active : l >= k", "TRUE"),
    ("SaveGameMigration", "memVer' = CurVer", "memVer' = v"),
    ("EnhancedInputStack", "(\\A c \\in active : top >= c)", "TRUE"),
    ("GpuBvhTraversal", "sp + 1 <= MaxStack", "TRUE"),
    ("AssetCookReachability", "FinishPack ==\n    /\\ phase = \"bfs\"\n    /\\ NoPendingEdge\n    /\\ reached \\subseteq exists", "FinishPack ==\n    /\\ phase = \"bfs\"\n    /\\ NoPendingEdge\n    /\\ TRUE"),
    ("OfpaActorMerge", "conflicts' = {f \\in Fields : ours[f] # 0 /\\ theirs[f] # 0 /\\ ours[f] # theirs[f]}", "conflicts' = {}"),
    ("SmartObjectLease", "/\\ a \\in Agents\n    /\\ state = \"free\"\n    /\\ owner = 0", "/\\ a \\in Agents\n    /\\ TRUE\n    /\\ TRUE"),
    ("ReplayScrubDeterminism", "scrubValid' = (replayedTo + 1 = seekTick)", "scrubValid' = TRUE"),
    ("TlasBlasTraversal", "sp + 1 <= MaxStack", "TRUE"),
    ("NodeGraphAcyclic", "/\\ <<v, u>> \\notin TransClosure(edges)", "/\\ TRUE"),
    ("GasAbilityCooldown", "/\\ res >= Cost", "/\\ TRUE"),
    ("ClothTearConstraint", "solvedCount' = Cardinality(Links \\ broken)", "solvedCount' = Cardinality(Links)"),
    ("InventoryCraftAtomicity", "/\\ ingA >= NeedA /\\ ingB >= NeedB", "/\\ ingA >= NeedA /\\ TRUE"),
    ("QuestDagProgression", "/\\ st[k - 1] = \"done\"", "/\\ TRUE"),
    ("FootLockHysteresis", "locked' = IF dist + 1 > MaxReach THEN FALSE ELSE locked", "locked' = locked"),
    ("LobbyHostMigration", "host' = IF rem = {} THEN 0 ELSE LowestId(rem)", "host' = 0"),
    ("MontageNotifyOrder", "(~fired /\\ NotifyTick <= nxt)", "(TRUE /\\ NotifyTick <= nxt)"),
    ("XpbdJointBreakMonotonic", "solvedCount' = Cardinality(Joints \\ broken)", "solvedCount' = Cardinality(Joints)"),
    ("BallisticsEnergyBound", "bounces < MaxBounces", "TRUE"),
    ("VoiceJitterOrder", "s >= playSeq /\\ s < playSeq + Cap", "TRUE"),
    ("PatchAtomicCommit", "~corrupt /\\ verified = NeedChunks", "TRUE"),
    ("AiAuditGate", "CommitTx ==\n    /\\ phase = \"editing\"\n    /\\ errCount = 0", "CommitTx ==\n    /\\ phase = \"editing\"\n    /\\ TRUE"),
    ("PlaytestBudgetBound", "StepOk ==\n    /\\ ~done\n    /\\ ticks < MaxTicks", "StepOk ==\n    /\\ ~done\n    /\\ TRUE"),
    ("CcdToiMonotonic", "pos > WallPos + 1", "pos > 0"),
    ("RestirReservoirInv", "IF m + 2 > MaxHistM THEN MaxHistM ELSE m + 2", "m + 2"),
    ("FacialBlendNormalized", "IF w + blink > MaxW THEN MaxW - blink ELSE w", "w"),
    ("ScenePatchAtomic", "CommitSafe ==\n    /\\ phase = \"editing\"\n    /\\ ~destructive", "CommitSafe ==\n    /\\ phase = \"editing\"\n    /\\ TRUE"),
    ("AssetResidencyBudget", "EvictPage(p) ==\n    /\\ p \\in resident\n    /\\ p \\notin pinned", "EvictPage(p) ==\n    /\\ p \\in resident\n    /\\ TRUE"),
    ("TriMeshRefitSafety", "QueryRaycast ==\n    /\\ ~dirty", "QueryRaycast ==\n    /\\ TRUE"),
    ("AudioStreamRingInv", "PullSample ==\n    /\\ count > 0", "PullSample ==\n    /\\ TRUE"),
    ("AnimDynamicsConeInv", "FinalizeFrame ==\n    /\\ stage = \"cone_ok\"", "FinalizeFrame ==\n    /\\ stage = \"dist_ok\""),
    ("GameplayCueRefCount", "RemoveCue ==\n    /\\ refCount > 0", "RemoveCue ==\n    /\\ TRUE"),
    ("MovieQueueLifecycle", "state' = IF warmupDone + 1 = WarmupReq THEN \"rendering\" ELSE \"warmup\"", "state' = \"rendering\""),
    ("ControlRigOrderInv", "CommitPose ==\n    /\\ ~poseCommitted\n    /\\ pc = NumOps", "CommitPose ==\n    /\\ ~poseCommitted\n    /\\ TRUE"),
    ("DebrisSleepBudget", "WakeBlast(d) ==\n    /\\ d \\in Debris\n    /\\ state[d] = \"sleeping\"\n    /\\ awakeCount < MaxAwake", "WakeBlast(d) ==\n    /\\ d \\in Debris\n    /\\ state[d] = \"sleeping\"\n    /\\ TRUE"),
    ("RepGraphBudgetInv", "SendActor(a) ==\n    /\\ a \\in Actors\n    /\\ a \\notin sent\n    /\\ kind[a] # \"dormant\"", "SendActor(a) ==\n    /\\ a \\in Actors\n    /\\ a \\notin sent\n    /\\ TRUE"),
    ("MeshQaGateInv", "PublishAsset ==\n    /\\ state = \"auditing\"\n    /\\ nonManifold = 0", "PublishAsset ==\n    /\\ state = \"auditing\"\n    /\\ TRUE"),
    ("AudioVoiceStealInv", "PlayFree(v) ==\n    /\\ v \\in Voices\n    /\\ v \\notin active\n    /\\ activeCount < MaxVoices", "PlayFree(v) ==\n    /\\ v \\in Voices\n    /\\ v \\notin active\n    /\\ TRUE"),
    ("StreamSourceUnionInv", "IF \\E s2 \\in Sources : c \\in ncov[s2] THEN \"full\" ELSE \"unloaded\"", "\"unloaded\""),
    ("RdgTransientAlias", "owner[s] = 0", "TRUE"),
    ("NanitePageStream", "/\\ p # RootPage", "/\\ TRUE"),
    ("WorldPartitionDiskSync", "/\\ hlodLive' = hlodLive \\ {c}", "/\\ hlodLive' = hlodLive"),
    ("NetSecureSession", "/\\ maxSeen' = IF s > maxSeen THEN s ELSE maxSeen", "/\\ maxSeen' = maxSeen"),
    ("RdgAsyncBarrier", "/\\ (ownerQ[r] = q \\/ fenced[r])", "/\\ TRUE"),
    ("AsyncIoRing", "/\\ inFlight < MaxInFlight", "/\\ TRUE"),
    ("GameplayTickOrder", "/\\ nxt = stage + 1", "/\\ TRUE"),
    ("FramePipeline", "state' = [state EXCEPT ![active] = \"submitted\"]", "state' = state"),
    ("FramePipeline", "/\\ \E c \\in Ctx : state[c] = \"submitted\" /\\ ctxSerial[c] <= completedSerial", "/\\ \\E c \\in Ctx : state[c] = \"submitted\""),
]

def main():
    caught = 0
    for name, target, replacement in MUTANTS:
        spec_src = os.path.join(ROOT, "specs", "tla", f"{name}.tla")
        cfg_src  = os.path.join(ROOT, "specs", "tla", f"{name}.cfg")
        text = open(spec_src).read()
        if target not in text:
            print(f"FAIL mutant setup: target {target!r} not found in {name}.tla")
            sys.exit(1)
        mutated = text.replace(target, replacement, 1)
        with tempfile.TemporaryDirectory(prefix=f"kx_mut_{name}_") as tmp:
            m_spec = os.path.join(tmp, f"{name}.tla")
            m_cfg  = os.path.join(tmp, f"{name}.cfg")
            open(m_spec, "w").write(mutated)
            shutil.copy(cfg_src, m_cfg)
            proc = subprocess.run(
                [JAVA, "-XX:+UseParallelGC", "-cp", JAR, "tlc2.TLC", "-workers", "1", "-cleanup", "-config", m_cfg, m_spec],
                cwd=tmp, capture_output=True, text=True, timeout=60
            )
            out = proc.stdout + proc.stderr
            if proc.returncode != 0 and ("is violated" in out or "Deadlock reached" in out):
                caught += 1
                print(f"ok mutant caught: {name} ({target!r} -> {replacement!r})")
            else:
                print(f"SURVIVED MUTANT: {name}! returncode={proc.returncode}\n{out[:500]}")
                sys.exit(1)
    print(f"ok adversarial TLA+ mutant audit: {caught}/{len(MUTANTS)} planted bugs caught by TLC!")

if __name__ == "__main__":
    main()
