# Shear-Force — Claude handoff

## OVERCLOCK PROTOCOL (Founder's note, top priority)

> "TRY TO BE ATLEAST UNDER 45 MINUTES FROM NOW ON FOR THE ENTIRE PASS. YOU HAVE A MAXIMUM TIME OF 60 MINUTES. EFFICIENCY IS KEY. IF TESTING, CHECKING, ETC. ISN'T EXPLICITLY NEEDED AND IS EITHER DONE FOR REDUNDANCY OR HAS BEEN DONE ON MINOR TASKS, THEN DON'T TEST OR CHECK THE TASK, JUST COMPLETE IT TO THE BEST ABILITY."

Read this file and the [active milestone prompt](docs/milestones/PASS-04/PROMPT.md) at session start. Inspect the current checkout before editing.

## Pass 4 — two-player duel (branch `claude/pass-04-two-player-duel`, from `68dbcba`)

**Status. The Founder approved the opponent reconnect fix in Studio.** The current movement baseline also includes hitch recovery (`3c47b91`), opponent aim (`d43a664`), and the offline regression checks recorded at `37649dd`. The standalone Studio scenarios for those earlier fixes remain documented separately. **Pass 4 Phase 2 (shared sword and rock, reviewed at `0a17170`), its throw ordering and cancellation follow-up (`283d499`) and the batched-throw launch-sample follow-up below are checked offline. **The Founder approved the two-client Phase 2 check in Studio (2026-12-25).** Phase 3 (duel sword hits, shoves and dodges) is split into Phases A-C. **Phase A (authoritative sword contact): Task 1 Phase 1 (the verified contact timeline) was approved by the Founder (2026-12-25). Task 1 Phase 2 (authoritative limb damage) was approved by the Founder (2026-12-25). Task 1 Phase 3 (replicated injury and equipment state) was approved by the Founder (2026-12-25). Task 2 Phase 4 (distinguish cuts and rock impacts) is committed at `2a15f6a`. The Phase 4 closure (deferred damage after terminal hits, consecutive impact cues) is committed at `34c2bac` (Phases 1-3 Founder-approved 2026-12-26). A cue-handling follow-up, rock impact cues across fighter reassignment, is committed at `b77b49f` (Founder check pending; see "Phase 4 follow-up" below). Roadmap Phase 5 (Step 1 flash cleanup, Steps 2-3 shoulder framing and boom collision, and the follow-up that makes the reticle, preview and release share one aim sample) was approved by the Founder (2026-12-26): Step 1 at `c899d8b`, Steps 2-3 at `7e7ae03`, the follow-up on top of `7e7ae03`. Roadmap Phase 6 (two-thumb duel controls), on top of `7315f88`, was approved by the Founder (2026-12-26); real-phone testing is still pending. A Phase 6 follow-up, the responsive touch layout (the buttons ran off-screen and into the movement zone on portrait phones), was approved by the Founder (2026-12-27) at `c90fd5f` (real-phone testing is still pending). Roadmap Phase 7 (sword commitment and spacing), on top of `c90fd5f` and committed at `3ce6a50`, and its follow-up "Phase 7 follow-up: feint and release order" (a feint pressed before the Attack release cancels the cut) were approved by the Founder (2026-12-27). Phase 8 (reach, hilt contact and cover) was reviewed at `e6907aa`. **Phases 8 close-out to 12 (throw tuning, swing pose, rock interruption, shove and balance, matchup verification) are implemented on `claude/pass-04-phases-09-12-combat-finish`; the review fixes to them are the current review candidate, offline-checked, awaiting Founder sign-off and Codex review (see "Phases 9-12 review fixes" below).** The development order now follows the new milestone: Task 1 Phases 1-3 (sword contact, limb damage), then readability, commitment, shove and balance. It supersedes the earlier shove-and-dodge Phase C sequence.

### Shove replay fixes: confirmed recovery scales and pre-rebase poses (branch `claude/pass-04-phases-09-12-combat-finish`, from `fe20a9a`)

**Status: review candidate, offline-checked, awaiting the Founder's Studio check and Codex's offline review of the same SHA: `8b3c4b483bcb033e83662ebe0b745b6a2b49b496` (the commit after it only records this SHA). No held-sword interception until both and the full offline result are in.** `DuelNet.VERSION` stays **8** (no packet layout change). Under the OVERCLOCK PROTOCOL: started 13:46 UTC, candidate committed at about 14:04 UTC (about 18 minutes).

#### Repros, before and after

| Repro | before | after |
|---|---|---|
| Shove accepted at 2, correction at 35 in recovery, moving owner and server to 146; the pose at 146 (cooldown 0) rewrote record 36 from scale 0.60 to 1.00 | owner 0.450 studs off | 0.000 (position and velocity at expiry and on the next record) |
| Pose at 30 with 0.117 s recovery, rebase correction at 30 with zero timers, then the old pose | recovery restored to 0.117 s | 0.000, timers and movement checked after the next step |
| Regression: refused shove at 2, both arrival orders | converged | still converges |
| Regression: hilt at 93, shove at 94 | 2.70 on time and delayed | 2.70 on time and delayed |

#### Fixes

- **Scale history (`Prediction.luau`, Agent A).** A timer snapshot rewrites only the records it can determine: from `seq - (144 - cooldownTicks) - 101` onward (`seq - 101` at zero cooldown, the ticks being Cooldown 1.2 s and Recovery at 120 Hz). Older replayable records keep their confirmed scales, so an expired cooldown no longer erases a confirmed slowdown. A wrongly predicted slowdown after a refused shove is still replaced.
- **Freshness (`Prediction.acceptsPose`, used by `Duel.luau`, Agent B).** Agreed identity: a record is its `seq` inside the current correction generation (poses carry no generation). A pose whose `lastSeq` is at or before the latest applied correction's record never overrides that correction's shove timers or scales, rebase or not, in either arrival order. Such a pose only seeds the replay of records behind the correction; the correction's timers take over at its next record. A rebase discards stored pose authority. Before any correction (the assignment's seq does not count) poses are accepted.

#### Checks

- Focused (integrated tree): `scalehistory, rebasefresh, correctionorder, shoverecovery, netversion, shoveorder` **40 passed, 0 failed**; `git diff --check` clean.
- One full `python tools/check.py`: **7 passed, 1 failed**. Rojo build, sourcemap, StyLua, selene, strict luau-lsp and the full offline suite (**571 passed, 0 failed**) pass; the only failure is the new-file scan over the untracked `assets/` folder (checkout-only, left in place).
- Not run: Studio. `Duel.luau` cannot run offline, so `rebasefresh.spec` mirrors its shove logic through `Prediction` and `Shove`.

#### Remaining issues

- Freshness assumes a correction at seq S is at least as new as any pose at S. A server that steps a stale fighter neutrally after sending a correction could send a newer pose at the same S, which the client now ignores until its next record (timers then come from the correction).
- Carried over: deadline-forced verdicts, a late arm-loss verdict dropping a queued shove, a foldable wrist, and the client wiring untested offline (see the section below).

#### Founder Studio check (10 minutes, two clients on the exact candidate)

1. **4 min:** land a shove and keep moving through its recovery and until its cooldown ends: no second slowdown and no position snap when the cooldown ends.
2. **3 min:** press F while moving when the shove is refused (on cooldown or mid-cut): no hitch or drift. Then a round reset or reconnect: no leftover shove slowdown.
3. **3 min:** a normal sword cut and a throw release.

#### Codex offline review handover

Candidate `8b3c4b483bcb033e83662ebe0b745b6a2b49b496`. Rerun `python tools/run_tests.py --only scalehistory,rebasefresh,correctionorder,shoverecovery,netversion` (both repros and both arrival orders) and `python tools/check.py` (its only expected failure is the new-file scan over the untracked `assets/` folder). Focus: the determinable-record window in `Prediction` (retime), `acceptsPose` at equality and across a rebase, and the rejected-pose seeding in `Duel.luau` `reconcileHand`.

### Duel review closure: blade continuity, delayed-verdict shove kick, correction order (branch `claude/pass-04-phases-09-12-combat-finish`, from `5e2d7fb`)

****Status: review candidate, offline-checked, awaiting the Founder's Studio check and Codex's offline review of the same SHA: **`fe20a9a22235b5e740ce890668379e2537a67626`** (the commit after it only records this SHA). No held-sword interception or active deflection until both are in.** Commits: `17da0de` (blade continuity), then the shove and correction fixes and this handoff. Nothing below is Studio-verified. `DuelNet.VERSION` stays **8**: no packet layout changed (the correction's new `shove` timers ride the reliable table message).

#### Repros, before and after

| Repro | before | after |
|---|---|---|
| Rear aim: rel yaw pi-0.001 vs -pi+0.001, left hand, committed, angle 0.40 | tip 1.18 studs | tip 0.012, grip 0.004 |
| Low cut: pitch -0.90, angle -0.726, poses 0.002 rad apart | hand 160 deg, grip 1.33 studs | hand 0.39 deg standing / 3.49 turning, grip 0.005 |
| Hilt hit at record 93, shove at 94, on time vs delayed | kick 2.70 vs 1.80 rad/s | 2.70 under on-time, delayed, split, bunched and cutter-late delivery |
| Refused shove predicted at 2, owner at 30, correction at 2 before the pose at 20 | owner 0.325 studs off | 0.000000, in both orders and after the next record |

#### Fixes

- **Blade (`17da0de`).** The combat waist eases to square from 2.0 rad off the facing to straight behind (`FighterBody.combatPosture`). The hand stays on the blade (handBack is -blade plus the cock) and rolls about it with a continuous side rule (`Tuning.Swing` HandRollRate / HandRollFrom); the elbow bends toward a stateless pole (`Swing.elbowPole`, `ElbowHint` plus `ElbowHintNear` near the hint line). All stateless, so view, sweep and deferred replay agree. **Founder decision: continuity over the hard 80-degree HandClear**, so the wrist can fold (real-pose minimum 0.7 deg, about 13-16% of frames under 80). Reach <= 0.970, elbow torso penetration 0%, crate, hilt and deferred specs pass. Re-pins: swingpose clearance 1.35 to 0.80, swingsync clearance 1.3963 to 0.15, swingsync quick level reach 0.85 to 0.84.
- **Shove kick (`DuelSession`).** Every cut stop is recorded by the cutter's record `seq` (`Fighter.cutStops`, `CutStop`); a shove's recovery bonus comes from `recoveringAt`, the cutter's authoritative state at the shove's record, not the sample filed before a deferred verdict settled. `ShoveSample` gains `seq`, `swing`, `cutting`. A late disabling verdict clears stale samples and marks a dropped shove refused (4). Bonus window: committed records 94-155 and quick 45-70 after a contact (102-163 / 49-74 after a miss); records on either side match across deliveries. Feints and rock interrupts get none.
- **Correction order (`Prediction`, `Duel.luau`).** The reliable correction and the unreliable pose have no guaranteed order. The state message now carries the server's shove timers (`shove = { cooldown, recovery }`); `Prediction` keeps the newest server timers, derives the record scales from them, and replays from the stored correction state when a later pose changes a replayed record (`noteShove`; `correct` takes an optional `shove`). `Duel.luau` passes them, records predicted shove starts, sets the live timers, and ignores a stale pose older than a newer correction.

#### Checks

- Focused: `shoverecovery` 7/7, `shove, shoveorder, dueladvance, interrupt, duelinjury` 75/0, `correctionorder, shoveorder, shove, duel, dueladvance, netversion, throws` 86/86; blade: `bladecontinuity` 8/8, full suite 551/551 at `17da0de` with an independent review (223k real 120 Hz frames, no true discontinuity).
- Integrated `python tools/check.py` (one run): rojo build, sourcemap, StyLua, selene and the full offline suite pass; luau-lsp flagged one optional-boolean assignment in `Prediction.noteShove`, fixed afterwards (no behaviour change; the file re-analyzes clean, the suite was not rerun under the OVERCLOCK PROTOCOL); the only other failure is the new-file scan over the untracked `assets/` folder (checkout-only). `git diff --check` clean.
- `tools/run_tests.py` honours `SHEAR_TEST_OUT` so parallel agents do not share one bundle.
- **Elapsed (wall clock):** blade phase about 6 h 50 min (three solver revisions after independent review, about 2 h of it waiting on the wrist decision); under the OVERCLOCK PROTOCOL the shove and correction fixes ran in parallel from 02:35 UTC, integrated and committed at about 02:55 UTC (about 20 minutes).
- No Studio run this pass (offline evidence covers the repros; the remaining risks are visual and need the Founder's two-client check).

#### Remaining issues

- The wrist can fold sharply in some low and draw poses (Founder decision); the elbow still moves up to about 2.4 studs in one frame in some fast turning poses (continuous, as before).
- A deadline-forced verdict judges an older pose: the bonus is right, exact equality with on-time is not guaranteed. A late arm-loss verdict still drops an already-queued shove (pre-existing). The rebase case asserts the shove lands, the kick only noted.
- `Duel.luau`'s correction wiring is not run offline; the drawn sword (`RobotView`) is not run offline.

#### Founder Studio check (10 minutes, two clients on the exact candidate)

1. **4 min:** a committed hilt hit into a shove; shove an idle defender, then one recovering from a released cut (it should tip noticeably further).
2. **3 min:** press F when the shove is refused (cooldown or mid-cut) while moving: the owner must not hitch or drift afterwards; repeat shove inside 2 s is weaker.
3. **3 min:** rear turns into cuts and low cuts (any hand jump?), then a normal pickup and throw release.

#### Codex offline review handover

Candidate **`fe20a9a22235b5e740ce890668379e2537a67626`**. Rerun `python tools/run_tests.py --only shoverecovery,correctionorder,bladecontinuity,shoveorder` (the two timing repros in both delivery orders) and `python tools/check.py` (its only expected failure is the new-file scan over the untracked `assets/` folder). Focus: `recoveringAt` and the sample clearing in `stopAfter` (`DuelSession`), the stored-correction replay in `Prediction`, and the pose-versus-correction staleness rule in `Duel.luau`.

### Phases 9-12 review fixes (branch `claude/pass-04-phases-09-12-combat-finish`, on `75532a0`)

****Status: review candidate, offline-checked, awaiting the Founder's Studio check and Codex's offline review of the same SHA. No held-sword interception or active deflection until the Founder approves and Codex has reviewed.** Candidate: **`5e2d7fb1799451bb46a1a4492511cb5186042fc5`** (the code under review; the commit after it only records this SHA). Commits: `a458eb0` (Phase 1, sword geometry), `45967e4` (Phase 2, shoves), then the protocol version and this handoff. Nothing below is Studio-verified. **Client and server must be deployed together (`DuelNet.VERSION` 8).**

#### Original repros

- **Sword drawn off its sweep:** left-hand committed cut, aim pitch +1.20, about 57% through Active: the drawn grip was 0.385 studs (review; 0.3853 reproduced) from the swept one. The view solved the arm from the pitched torso's shoulder, the sweep used the nominal upright pose. The right hand had the same shift.
- **Shove outcome depended on server order:** an approaching target starting 3.206 studs away was hit or out of range by the rotating stepping order alone. A defender whose records arrived a few updates late changed the outcome (shove records 22 to 32), and two shoves on the same tick were one-sided.
- **Committed recovery was no weaker:** kick 1.800 rad/s on a target in recovery, 1.800 on the same target at rest.
- **Wire:** the layout grew while `DuelNet.VERSION` stayed 7.

#### Fixes

- **One solved arm on the combat shoulder.** `FighterBody.combatShoulder(state, aim, side)` is a pure function of replicated state and the swing's aim (`Posture.goal`, never the smoothed posture). `Swing.solve(pose, shoulder)` moves grip, tip, hand, wrist and elbow as one chain; `swing:pose(waist, shoulder)`, `Swing.combatPoseAt` (the sweep) and `FighterBody.boxes` use it, and `RobotView` draws it. A sweep stores `shoulder` / `fromShoulder` as waist offsets, so a deferred verdict replays identically. The combat torso uses the swing's own **clamped** aim pitch (+35 / -75 degrees), not the camera pitch: every machine has it exactly. The grip's radius, reach cap and floor still come from the nominal shoulder (otherwise low cuts grew past the crate).
- **Shoves on one per-tick snapshot.** A shove record's intent waits (`queueShove`) until every fighter due at its tick has filed a `ShoveSample`; `resolveShoves` judges all shoves of a tick (`judgeShove`) before applying any (`applyShove`), so order cannot matter and mutual shoves both land. A late defender is waited for at most `contactDeadline` (`StaleTime` + 2 steps), then judged on its newest sample at or before the tick. The repeat limit runs on simulation time. Pickup race order and sword-contact timing are unchanged.
- **Recovery bonus.** **Founder decision: quick and committed recovery both get `Tuning.Shove.RecoveryGain` 0.5** (`Shove.kick`, a released cut's locked Recovery; a feint's or a rock interrupt's gets none). Still capped at `MaxKick` 4.2 and scaled by `RepeatScale`; no disarm.
- **Availability and prediction.** F and the touch SHOVE button now need Upright, as the server does. `Prediction.rescale` / `setScale` with `Shove.scaleBefore` correct the replayed movement scales from the server's timers.
- **Protocol.** `DuelNet.VERSION` 7 to 8 for the swing's 2 bytes and the 5-byte shove section per fighter. Phases 1 and 2 did not change the wire layout (`DuelNet.luau` was untouched since `75532a0` until this bump), and the input layout is as before. Decoders reject another version (`decodeInput`: nil, "version", which the server warns about and drops; `decodePose`: nil, which the client ignores). The reliable correction messages carry no version.

#### Before and after

| | before | after |
|---|---|---|
| Drawn vs swept grip and tip, the repro | 0.3853 studs | 0.000000 (packet round trip and 60-cut matrix at most 0.000001) |
| Hand clearance, smallest | 0.045 rad in the first version of the fix | 1.3963 rad (HandClear) |
| Wrist reach, greatest | 1.000 of the arm | 0.970 (MaxArmReach) |
| Level standing mid-Active wrist reach, quick / committed | 0.94 / 0.97 (nominal shoulder) | 0.857 / 0.939 (combat shoulder; exit checks 0.85 / 0.80, the quick margin is thin) |
| Range-edge shove in either order, late defender | differs | same outcome |
| Mutual shove at 3.180 | one-sided | both hit |
| Kick, idle / recovery | 1.80 / 1.80 | 1.80 / 2.70 |

| Balance case (`shoveorder.spec`) | kick rad/s | max tilt | falls |
|---|---|---|---|
| idle | 1.80 | 12.2 deg | no |
| recovery (quick or committed) | 2.70 | 22.1 deg | no |
| off balance, idle | 2.86 | 25.0 deg | no |
| sideways + recovery | 3.88 | 29.9 deg | no |
| off balance + recovery | 3.76 | 44.9 deg | **yes** |

**Re-pins.** `duelinjury` head-and-leg case: pitch -1.2 to -1.25, because the solved arm now brings the cut onto B's hanging left hand first (a real change in low-cut behaviour). `swingpose`: the assertion "a reached chain holds the pose's grip" became "the hand stays on the hilt", and the spec measures from the combat shoulder. The two "wire version 7" assertions now say 8.

#### Checks

- Focused (`swing`, `swingpose`, `swingsync`, `reach`, `injury`, `duelinjury`, `shove`, `shoveorder`, `dueladvance`, `interrupt`, `interrupts`, `throws`, `throwarc`, `matchup`, `duelreplication`, `netversion`): **179 passed, 0 failed.** New: `swingsync`, `shoveorder`, `netversion` (version 8 round-trip including 0 and 255 ticks; every other version byte and every truncation rejected without an error).
- Full offline suite: **543 passed, 0 failed.**
- `python tools/check.py`: 7 passed, 1 failed. The failure is the file scan over the untracked `assets/` directory (a checkout artifact, not part of the candidate). StyLua, selene, luau-lsp and the Rojo build pass; `git diff --check` is clean.
- **Scoped Studio observations** (orchestrator, one desktop client on `45967e4` synced through Rojo 34872, so the code matches the candidate except the `VERSION` bump): the duel boots with no Shear-Force runtime errors; walking and repeated F presses raise none; the debug panel, the hint line ("F shove") and the SHOVE label render. **Not exercised:** sword pickup, swings, throws, interrupts, any shove with a target, two clients.
- **Elapsed (wall clock, orchestrator estimate):** Phase 1 about 1 h 35 min (implementation 70 min, then an independent spec and a fix round); Phase 2 about 35 min; Phase 3 about 25 min.

#### Remaining issues

- The hand-roll that keeps the hand clear has an edge case where its direction can flip (ill-defined when the forearm runs along the hand's back axis).
- The combat waist yaw takes the sign of the wrapped aim yaw, so it can flip near +-180 degrees from the facing.
- The drawn sword (`RobotView`) cannot run offline: unverified in Studio.
- A late attacker gets the on-time result and kick, but the target's body has moved on, so its final position differs from on-time delivery.
- The push cue can lag by up to 0.15 s while a shove waits for a late defender.
- The recovery state sampled while the target's own cut has a deferred verdict is untested.
- A correction that arrives before its pose can replay stale movement scales.
- The client wiring in `Duel.luau` is untested.

#### Founder Studio check (12 minutes, two clients on the exact candidate)

1. **4 min:** steep quick and committed cuts, watched from both views, including a left-hand grip, hilt range and crate cover.
2. **5 min:** shoves at the range edge and against idle, committed-recovery and sideways-moving fighters; try a repeat shove; held gear stays attached unless the normal injury or fall rules drop it.
3. **3 min:** throw preview and release, rock interruption, HUD, and touch shove if available.

### Roadmap Phases 8 close-out to 12: sword, rock and shove duel (branch `claude/pass-04-phases-09-12-combat-finish`, from `e6907aa`)

**Status: superseded as the review candidate by "Phases 9-12 review fixes" above** (this section records `75532a0`; its Studio check, review handover and "`VERSION` is not bumped" note are replaced there). Prompt: `docs/milestones/PASS-04/PHASES-09-12-COMBAT-FINISH-PROMPT.md`. Commits: `21d41a1` (Step 1), `aa2c7e0` (Steps 2-4), and the review candidate `75532a0` (full SHA in the handover below). Evidence: offline specs and static checks, plus a scoped single-client Studio smoke test (below). Not Studio-verified: swings, throws, interrupts, two clients, touch.

#### Step 1: Phase 8 close-out and throw tuning (`21d41a1`)

- **Fixture verification.** The torso smoke test and the terminal head-break were fixture problems, not rules bugs. Hilt/blade fixtures are now pinned with the contact's along value read from `swing.hit.along` (HiltReach 1.6) and a margin of 0.3 studs or more (committed torso pins 0.4, hilt crowding pins 0.3 to 0.6 inside HiltReach). The head-break back-off is 18 records and its cut is 3.5 studs at pitch 0.3. Crowding has separate coverage; crate interception and immediate/deferred agreement are kept.
- **Removed** the unreachable FOE READY text path in `Duel.luau` and three unused helpers (`cutsOf`, `stepRecord`, `stepSendBoth`) in `reach.spec`. StyLua runs with LF (`core.autocrlf=false`, `core.eol=lf`).
- **`ItemFlight.gravity` is per item** (`Tuning.Pickups.Items[x].Gravity`, 60 for both; Throw.Gravity is the default). The preview and the authoritative release use the same call (agree within 1e-4); touch and mouse reach the release as one quantized aim sample.
- **Throw table** (target 14 studs, speed studs/s / flight s / arc height above the release-to-target line):

| charge | sword | rock |
|---|---|---|
| 0 | 30.0 / 0.683 / 3.48 | 36.0 / 0.425 / 1.34 |
| 0.25 | 34.6 / 0.458 / 1.56 | 47.0 / 0.308 / 0.70 |
| 0.5 | 42.1 / 0.350 / 0.91 | 58.0 / 0.242 / 0.43 |
| 0.75 | 51.4 / 0.275 / 0.56 | 69.0 / 0.200 / 0.30 |
| 1 | 62.0 / 0.225 / 0.37 | 80.0 / 0.175 / 0.23 |

  Full charge after 1.15 s (sword: tap 0.15 + 1.00) vs 0.95 s (rock: 0.15 + 0.80). Toward 70 studs the sword lands at 19.7 / 23.4 / 35.0 / 45.1 / 65.4 for the same charges and the rock at 24.6 / 40.0 / 59.3 / 70.0 / 70.0, so low power falls short predictably. A hammer is data only (a longer `ChargeTime`, lower speeds, a higher `Gravity`); this build has the sword and rock. Spec: `throwarc.spec`.

#### Step 2: Phase 8 swing pose, HUD and touch (`aa2c7e0`)

- **Geometry before to after** (`swingpose.spec`): blade tilt 12 / 38 degrees (quick / committed) to 3.0 / 12.0; mid-Active wrist reach 0.94 / 0.97 of the arm's length (about 0.62 before, so the arm is nearly straight mid-cut and bent in the draw and recovery, bend 2.3-2.4 rad vs 0.5-0.7 rad); forward tip reach 5.75 to 6.37 / 6.38; 45-degree cone 6.45 / 6.11 to 7.57 / 7.83 (`swingpose.spec`); `HandClear` 80 degrees holds; the wrist's per-step motion is bounded (no stretch test). **Founder decision: "allow the elbow to add sword reach"**, so the reach grew on purpose.
- **Deep low cuts and the crate window.** `DeepOnset` 0.9, `DeepPlaneTilt` 0.26, `DeepCenterForward` 0.6: the lowest tip sweeps to about Y 0.8 (was 1.4 to 1.6), so the crate (top Y 1.0) stops low cuts again at 1.0-3.5 studs for pitch at or below about -1.25; a moderate low aim still meets the legs. Level and up aims are unchanged.
- **Code.** `Swing.armChain` / `shoulderOf` solve the arm; the `RobotView` forearm is now drawn to the solved wrist. Swing tuning is in `Tuning.Swing` (Center (2.4, 2.2, 0.2), GripRadius 0.9, Extension 1.1, PlaneTilt 0.6, MaxArmReach 0.97, Quick roll 3 degrees / Committed 12 degrees; the rest in the file).
- **HUD.** The swing words moved to the debug line. On screen stay the reticle, throw charge, pickup prompts and impact feedback.
- **Fixture re-pins** (old to new, `reach` / `duelinjury` / `duelcombat` / `damage` / `strike` / `duelreplication`): quick torso 3.5 to 4.0 studs at pitch 0.1; committed torso 3.5 to 2.75 at 0.2 (a glance beyond); crowded hilt 1.5 studs at 0.2; normal 4.0; head-break cut pitch 0.5 to 0.3 at 3.5; arms offset 4.9 (left) and 0.5 back (right); legs pitch -75 degrees at 4.0 studs; guard 5.5 at +10 degrees; catch-up contact record 62 to 63; crate pitch -1.0 to -1.3/-1.4 at A z 4.2.

#### Step 3: Phase 9, rock interruption

- `Tuning.Interrupt`: Item "Rock", MinSpeed 38, Regions Head / Torso / LeftArm / RightArm, Recovery 0.45 s, Immunity 0.8 s. Only a **Held** sword preparation breaks (Windup, Active and Recovery follow through; a grip or injury change still ends Held in Idle). It breaks into an unlocked 0.45 s lowering, no cut counted, and the next press cuts normally.
- **Server.** `applyInterrupt` runs once per impact key (`item:serial`), so a replayed or duplicate delivery does nothing; a crate-blocked rock has no fighter target and does nothing; a second qualifying rock inside Immunity is ignored. Rock throws, pickups and physical impacts are unchanged. **No `needsCorrection`**: the interruption does not move the body, so the owner learns it from the pose's swing state (`interrupts`, `interrupted`) and replays its later records on top.
- **Wire.** The swing section grew by 2 bytes (u16 `interrupts`; interrupted bit in the item byte). Pose and owner prediction replay agree (`interrupt.spec`). Client: pose and recoil cue.
- **Ordering** (`interrupt.spec`, release at B record impact + k for k from -8 to 8): exactly one outcome each time; a release at impact + 1 or later is interrupted, earlier ones follow through (impact seen at B record 32).

#### Step 4: Phases 10-11, shove and balance

- **Input.** F and the touch SHOVE button (`Actions.shove`, `SHOVE_BIT` in flags2). Space is still get-up. Empty-handed works; a held item stays in hand; the target's swing and items are untouched (no disarm, no dodge).
- **Rules** (`Shove.luau`, `DuelEdges.startsShove`, `DuelSession.resolveShove`): attacker needs upright (not Stumble), no cut under way, no pending throw, cooldown over; `shoves` counts only accepted shoves. Result codes: 1 hit, 2 blocked by cover (low ray at floor + 0.6), 3 out of range / MaxDy / cone, 4 refused (busy, cooldown, not upright, target down or destroyed, target missing a leg). Fallen and GettingUp targets are immune so dropped gear stays contestable.
- **`Tuning.Shove`:** Reach 3.2, MaxDy 1.5, ConeCos 0.64, CoverHeight 0.6, Cooldown 1.2, Recovery 0.35 (no cut, power press or throw; movement x0.6), Base 1.8, SidewaysGain 1.2 at SidewaysSpeed 10, StumbleGain 0.6, MaxKick 4.2, Speed 7.0, SlideDecay 7, Immunity 2.0, RepeatScale 0.35. **Kick** = Base x (1 + 1.2 x lateral + 0.6 x stumbleBlend), capped at 4.2, x0.35 for a repeat within Immunity.
- **Slide.** Speed 7 / SlideDecay 7 gives about 1.03 studs, carrying every foot's position, start and target. It is cleared whenever the body is not a two-legged Upright or Stumble (falls, get-up, injury); a one-legged or legless target refuses the shove.
- **Measured** (`shove.spec`, kick rad/s to max tilt): stable 1.80 to 0.214 rad (stays Upright); sideways walker 3.96 (full lateral) to 0.306 in a duel; already stumbling 2.34 to 0.794 at controller level; repeat 0.63. Attacker: recovery 0.35 s, movement 1.52 vs 2.31 studs in 0.17 s.
- **Wire.** A 5-byte shove section per fighter (shoves, shoved, result, cooldown and recovery as u8 ticks at 120 Hz, so `Shove.restore` is exact). **`DuelNet.VERSION` is not bumped, so client and server must deploy together.** Prediction keeps a per-record `moveScale` (`Prediction.step(tick, dt, moveScale)`; `correct` replays it; a rebase clears it).
- **Touch.** `Tuning.Touch` Shove {right 0.66, bottom 0.34, size 0.17}; rects 320x568 (136,463) 42 px, 390x844 (164,715) 52 px, 844x390 (553,224) 66 px, 568x320 (344,192) 51 px. Every button fits, none overlap each other or the stick zone, all clear the reticle (`touchlayout.spec`).
- **Parity** (`dueladvance.spec`): one record stream (walk, sprint, tap, feint, shoves, a stumbling attacker; rock charge, throw, shove with a throw pending) through `DuelSession` and through `DuelNet.apply` + `DuelEdges.stepFighter` agree exactly on hand, swing, shove timers and body after every record.

#### Step 5: Phase 12, matchup verification (`matchup.spec`)

| Loop | Result |
|---|---|
| Bait: feint, then punish | feint leaves Held 0.17 s after the cancel; a shove 1 to 14 records after it lands every time and the punish tap hits for 1 to 2; the shover takes 0 |
| Rush: unarmed sprint in against a waiting cut | in shove range at 0.65 s from 10 studs and the shove lands; a cut released at record 40 still hit the sprinter for 2, releases at 55 and 70 became hilt hits (0) |
| Harass: rock every cooldown vs a sword user | cycle 4.2 s (8 studs) to 5.8 s (10 studs), far over Immunity 0.8 and Recovery 0.45; 1 interruption in 14 s against a swordsman who holds, 0 against one who commits after 0.5 s; at 6 studs his cuts reach the thrower (4 of 11 hit); weak evidence, the bot's throws mostly missed |
| Shove-lock | 10 s of shoves every 1.22 s: 8 landed, peak tilt 0.28 rad, off balance 0.57 s of 10, target still started 17 cuts |
| Scavenge | hard kick: faller down at 0.42 s, rock free 0.42 s, opponent has it at 1.25 to 1.38 s, faller upright only at 3.10 s |
| Counter | a sword tap 0 to 26 records after the shove hit the shover clean (2) in all 8 combinations |
| Reset / reconnect | a broken torso disables B and drops the rock; restored after 5.00 s (`DisabledResetTime`) with a correction and a new generation (the client must ack it); leave frees the item, a rejoin is a fresh fighter |

**Verdict: no dominant loop.** Watch items: a fall hands dropped gear to the opponent with about a 1.7 s head start; rush-in hilt hits deny a committed cut; the harass evidence is weak. **Review fixes in the candidate commit** (from read-only rules and client reviews of `21d41a1..aa2c7e0`): the shove slide decays or clears in every mode and on a fall, a target with a missing leg is refused, the slide carries stepping and catch feet, the shove timers travel as exact u8 ticks, `shoves` counts only accepted shoves (refusals show in `result` only), only a Rock interrupts (`Tuning.Interrupt.Item`), `pitchFor` includes `DeepCenterForward`, `Swing.cancel` clears `interrupted`; client: no push pose over a posed sword, the touch SHOVE button dims whenever a shove cannot start, shove and interrupt debug notes and cue timers clear on rematch, hide and reassignment, and the duel hint line lists "F shove" (practice mode does not).

#### Checks

- Focused: `throwarc` 14 tests with `swingpose`, `interrupt` 14, `shove` 18, `dueladvance` 2, `matchup` 16, `touchgestures` and `touchlayout` updated. **Full offline suite 511 passed, 0 failed.** `python tools/check.py` 7/8 (the only failure is the untracked `assets/` scan); `git diff --check` clean; StyLua and selene clean.
- **Scoped Studio observations** (one desktop client, orchestrator): the duel boots with no runtime errors; F reaches the server (result 3 with no target, cooldown counting); the debug line shows the swing cue word and shove state; no swing words on screen. **Not exercised:** sword pickup, swings, throws, interrupts and two clients (the Studio input tool cannot turn the camera).

#### Open issues

- More off-axis sword reach (Founder to judge); the hand at the extreme low aim is not checked in Studio.
- The interrupt is seen by the owner about one round trip later, so it briefly shows a predicted cut.
- The touch Shove button size changed; real-phone testing is still pending.
- For a sideways walker the shove kick sits at the fall boundary (kick 3.96 falls).

#### Founder Studio check (18 minutes, two clients on the exact candidate)

1. **5 min:** light and charged rock and sword throws at the same targets, including the preview and cover.
2. **5 min:** quick and committed sweeps, wrist and elbow alignment, close hilt contact, crate blocks, HUD readability.
3. **6 min:** alternate sword, rock and empty-handed approaches; test interruption, stable and off-balance shoves, pickups, repeat pressure.
4. **2 min:** spot-check touch layout and reconnect or rematch. Record device coverage and any failed scenario.

#### Codex offline review handover

Baseline `e6907aa`; candidate: **`75532a06c4597db338ceea398a7183e1a29bdfa4`** on `claude/pass-04-phases-09-12-combat-finish` (the code under review; the commit after it only records this SHA here); tests and open issues as above. Focus: throw and swing consistency (preview vs release, per-item gravity, swing pose vs sweep), server authority (shove validation, interrupt keys, `shoves` counting), replication (the 5-byte shove section, swing +2 bytes, per-record `moveScale`, no `VERSION` bump), and regressions (reach, hilt, crate, deferred contact). **Stop here: no held-sword interception or active deflection until the Founder signs off and Codex has reviewed.**

### Roadmap Phase 7: sword commitment and spacing (on top of `c90fd5f`)

**Status: approved by the Founder (2026-12-27) together with its feint and release order follow-up; committed at `3ce6a50`.** Prompt: `docs/milestones/PASS-04/PHASE-07-COMMITMENT-AND-SPACING-PROMPT.md` on `origin/codex/pass-04-phase-07-commitment-and-spacing-prompt`. Phase 8 (reach, hilt contact and cover) waits for the Founder's approval.

- **Commitment point = the Attack release (Held -> Windup).** Before it (phase `Held`, tap or hold, drawn or not) the preparation can be called off; from the release on, Windup, Active and Recovery always run their normal windows. Only the existing involuntary interruptions (a fall, item lost, grip or limit change, injury `stopAfter`, reset, rebase, restore, a stale Held with its input lost) still end a committed cut.
- **Deliberate cancel (a "feint").** Press Throw Prep (right mouse button, or POWER on the touch layout) while Attack is held. The client sets `pendingFeint` instead of the old "throw blocked" notice (other busy phases still say "throw blocked: cut committed"), `DuelEdges.build` sends the existing `swingCancel` bit only when the predicted phase is `Held`, and the press starts no charge (the key must be pressed again once the cut is Idle). The cut blade lowers through `Swing.feint`: phase `Recovery` from the current draw angle with `locked == false` (this is how a feint's recovery is told from a cut's, whose recovery is always locked; no snapshot or wire change), no swing counted, nothing swept, `Tuning.Swing.FeintRecovery` long, during which no cut or throw starts (a feint cannot be spammed). Focus loss or a freed cursor while Held is a feint too (no contact); after the release a focus loss lets the committed cut finish. Touch: POWER and CUT are different fingers and may be held together (`touchgestures.spec`), and POWER calls the same handler.
- **Same-record order** stays begin, release, cancel: a release and a feint in one record let the cut go.
- **Server and prediction rule (identical in `DuelSession.advance` and `DuelEdges.stepFighter`):** on `swingCancel`, `if swing.phase == "Held" then swing:feint() end`; in any other phase the bit is ignored, so a late or crafted bit cannot shorten an Active cut or a Recovery (before this phase it called `swing:cancel` in any phase). Throw priority (a pending power makes the click a throw and starts no cut), one result per swing, the approved contact timeline, injury restrictions and the damage rules are unchanged. Delayed or duplicated records are deduplicated by sequence number as before; they cannot lengthen Active or add a hit (`commitment.spec`).
- **Timing (seconds, 120 Hz fixed steps):**

| | Before (`c90fd5f`) | After |
|---|---|---|
| Quick: windup / active / recovery | 0.10 / 0.12 / 0.22 | unchanged |
| Committed: draw (from the press) / active / recovery | 0.40 / 0.22 / 0.42 | 0.40 / 0.22 / **0.52** |
| Hold threshold (tap becomes committed) | 0.18 | 0.18 |
| Cancel | none chosen by the player (involuntary, plus a `swingCancel` bit that ended any phase) | Held only; a feint lowers over `FeintRecovery` 0.22 |
| Next legal action | Idle only; a press in any other phase is dropped, not buffered | the same (a feint's lowering counts as busy) |

  Bait-and-counter scenario (`baitcounter.spec`: A at 6.8 studs, just outside reach of about 6.6, cuts and misses; B reacts 0.25 s after A's Active ends, steps in and taps a quick cut; margin = A's first free time minus B's first contact; positive means punished):

| | Before | After |
|---|---|---|
| Quick miss, reacting after Active ends | -0.200 s | -0.200 s (not punishable) |
| Committed miss, reacting after Active ends | +0.000 s | **+0.100 s** (punishable) |
| Quick miss, reacting to the release | +0.017 s | +0.017 s |
| Committed miss, reacting to the release | +0.217 s | +0.317 s |

  Only `Committed.Recovery` changed (0.42 to 0.52).
- **Feedback (client, no new world art):** a pure `src/shared/SwingCue.luau` supplies the word and colour for the centre label (`SwingState`, 260 x 24 px, 18 pt, from 50 to 26 px above the screen centre, inside the Phase 6 centre-clear box so the touch layout is unchanged). Own fighter: `CUT · RMB cancels` or `CUT · POWER cancels` (undecided; the control follows `UserInputService.PreferredInput`), `DRAWN · RMB/POWER cancels` (a committed draw), then `COMMITTED` (after the release, Windup), `CUTTING` (Active), `RECOVERING` (a cut's recovery), `CANCELLED` (a feint's lowering), and `READY` for 0.45 s when the fighter can act again. The cancel hint exists only before the commitment point. While the own fighter is free, the same label shows the first opponent cue: `FOE COMMITTED` (their Windup or Active) and `FOE OPENING` (their cut's Recovery, the chance to punish); a feint's lowering is not an opening. The blade overlay, arc and trail cues of Phase 4 are unchanged (`StrikeView` passes `locked` so a feint's fade uses the feint's length).
- **Tests:** new `tests/spec/commitment.spec.luau`: tap versus hold and the measured windows, a feint with the cut undecided and with a committed draw (no contact, no charge, free after the lowering), no cancel after the release (feint press, focus loss, a crafted bit in Windup, Active and Recovery), release plus feint in one record, recovery drops and does not buffer Attack or Throw Prep spam (cut and feint) and the next press starts a fresh cut, Throw Prep with the cut Idle still charges and a set power makes the click a throw, the server's feint and ignored bit with real contacts, a power press during a cut refused, spam makes one result per swing, duplicated, stale and delayed records leave the active window and the hit count unchanged, server and prediction agree through a feint and a late cancel, and the cue words (control per input, no hint after the commitment point, opponent cues, label length). `duelcombat.spec` (two cancel assertions that expected the old Windup cancel) and the specs for `Swing` and `DuelEdges` were updated.
- **Results:** `python tools/check.py` 7 of 8 (stylua, selene, luau-lsp strict, rojo build and wiring, offline tests pass; the only failure is the file scan on the untracked `assets/` files); focused `swing,dueledges,duelcombat,duelinjury,baitcounter,commitment,throws,duelitems,releasesample,touchgestures,touchlayout` 191 passed, 0 failed; full suite 429 passed, 0 failed (`commitment.spec` 12, `baitcounter.spec` 2); `git diff --check` is clean for tracked files.
- **Limitations:** no cut was played in Studio (the HUD words and `PreferredInput` choice are checked by `luau-lsp`, the `SwingCue` specs and a smoke test only); the cue words are a text label, not a world cue above the opponent; a feint's lowering is the same length for mouse and touch; the 18 pt label is the same width as before (260 px) so on a 320 px phone the longest word (`DRAWN · POWER cancels`) is within about 230 px; hilt effectiveness, scenery recovery tuning and rock interruption belong to later phases.
- **Evidence levels:** offline specs (real `DuelSession`, `DuelEdges.build` and `stepFighter`): done. Studio smoke (desktop, one client, no sword gestures): no runtime errors, `Tuning.Swing.Committed.Recovery` 0.52 and `FeintRecovery` 0.22 live, the `SwingState` label is 260x24 and hidden while idle. Two-client gestures and touch emulation: the Founder check. Real phone: pending.
- **Founder Studio check (7 min, once at the end):** in a two-client duel, compare repeated quick cuts with a committed cut. Try cancelling just before and after commitment, bait a miss, and counter during recovery. Try a set-power throw afterward and repeat the basic tap, hold and cancel gestures with the touch layout if available. Confirm that both players can tell when a cut is committed and when they can act again.
- **Next:** Phase 8 (reach, hilt contact and cover tuning); Phase 7 was approved by the Founder (2026-12-27).

#### Phase 7 follow-up: feint and release order

**Status: approved by the Founder (2026-12-27); committed on top of `3ce6a50`. Checked offline; real-phone testing pending.**

- **Before:** with a cut Held, Throw Prep (mouse RMB, touch POWER) then Attack release before the next fixed step queued both `pendingFeint` and `pendingPrimaryUp`. `DuelEdges.build` sent `primaryUp` and `swingCancel`; the record order (release, then cancel) committed the cut into Windup. Release-then-feint and feint-then-release behaved alike.
- **After:** the order is resolved at callback time. A feint first cancels the preparation (lowering recovery, `locked == false`, no swing, contact or charge, free after `Tuning.Swing.FeintRecovery`), and the later Attack release is dropped. A release first commits the cut and the later Throw Prep press is a notice only. The wire format and server are unchanged; a crafted record carrying both bits still commits on the server and in prediction (late cancel ignored). Mouse and touch share the same handlers.
- **New helpers (`src/shared/DuelEdges.luau`):** `DuelEdges.throwPrepPress(phase, pendingPrimaryUp)` returns `"feint"`, `"committed"`, `"busy"` or `"charge"`, and `DuelEdges.acceptsPrimaryUp(pendingFeint)` is false once a feint is queued. `onPowerPressed` and `onThrowReleased` in `src/client/Duel.luau` call them.
- **Tests (`tests/spec/commitment.spec.luau`):** the local `throwPrepPressed` now calls the real helper, plus `primaryReleased` and `focusLoss` helpers that mirror the client handlers. New tests cover the helper outcomes; feint-then-release and release-then-feint in one frame (tap and committed draw, no step between callbacks); both orders across ticks; touch cancellation and focus loss (including a queued feint then focus loss, and a reset followed by a release); server parity (feint-first record alone, clean, duplicated and delayed, matching prediction, and a both-bits record still committing); and a set-power throw after a feint.
- **Results:** focused `swing,dueledges,duelcombat,duelinjury,baitcounter,commitment,throws,duelitems,releasesample,touchgestures,touchlayout` 198 passed, 0 failed; full suite 436 passed, 0 failed; `python tools/check.py` 7 of 8 (the only failure is the file scan on the untracked `assets/` files); `git diff --check` clean. No Studio playtest was run: two callbacks inside one frame cannot be injected reliably through Studio input, so the offline specs on the production helpers are the evidence and the Founder check covers real input.
- **Limitation:** a release followed by a focus loss in the same frame still counts as a feint (focus behavior is unchanged: the reset clears the queued release and cancels).
- **Founder check (8 min, once):** in a two-client duel cancel just before lifting Attack, then reverse the order; repeat on touch if available. Compare quick and committed misses, punish committed recovery, and verify a set-power throw still takes priority.
- **Next:** Phase 8 (reach, hilt contact and cover tuning).

### Roadmap Phase 6: two-thumb duel controls

**Status: approved by the Founder (2026-12-26); committed on top of `7315f88`. Checked offline plus a scoped Studio smoke test (desktop, one client, not touch emulation); real-phone testing pending.** Phase 7 (commitment and spacing) followed it (see above).

**Step 1: one camera sample per throw release**

- **Problem:** the throw record's launch sample was the previous frame's `previewReport` (camera origin of frame N-1) while the record's tick carried this frame's yaw/pitch. After a fast turn the shoulder camera has moved, so old origin + new direction is not the reticle ray the player sees on frame N.
- **Rule:** the fixed step only **marks** a throw record (`ReleaseSample:mark(seq, position, facing, item)` with the record's own post-step state). After this frame's `CameraRig.update` and the preview computation, `ReleaseSample:fill(throwSamples, build)` builds the sample from that same camera, encoded in the body frame of the record's own post-step state (what the server decodes with) for the item held before the record. It runs every frame before the send, even with no preview. Association: 0-step frame, no record, nothing marked, the release edge stays pending and goes into the next frame's first record, which uses that frame's sample and camera; 1 step, filled once with this frame's camera; many steps, every record carries the frame-start sample and a throw on the first or a middle step is filled with its own state and this frame's camera. Frozen: a filled seq is never rebuilt (resends reuse it; a re-mark does not overwrite); pending never carries to a later frame; `build` returning nil leaves it unset (server default hold); `resetHandPrediction` clears the tracker. Server authority, physical obstruction, charge and desktop behaviour unchanged.
- **Regression (`releasesample.spec`, real arena World, `DuelItems.throwLaunch`, frame N-1 vs N with a 60-90 degree yaw turn, pitch change and a moved focus; error = aim point's distance from frame N's reticle ray):**

| Case | OLD (N-1 origin + N direction) | NEW (one sample) |
|---|---|---|
| Full boom | 15.9-19.3 studs | at most 0.17 studs |
| Boom 1 -> 0.35 | 14.1-17.9 studs | at most 0.09 studs |
| Boom 0.35 on both frames | 6.2-7.2 studs | at most 0.09 studs |
| Boom 0.5 -> 1 | 9.8-11.1 studs | at most 0.17 studs |

  NEW is within the input quantization angle (0.363 degrees) and the hand-report resolution. The shortened-boom cases use fixed boom fractions, not `CameraFraming.clearDistance`.

**Step 2: two-thumb layout** (duel only; practice `Main.client.luau` unchanged)

- **Layout** (`Tuning.Touch`, fractions of viewport height H; right/bottom are centre offsets): stick zone x 0-0.4W, y 0.3H-H, dynamic stick (origin = touch point), radius 0.16H, deadzone 0.15 (rescaled so output starts at 0), **sprint at stick magnitude >= 0.92** (above 1 disables). Aim zone x 0.5W-W, y 0.12H-H, 0.0035 rad/px; buttons take precedence. Buttons: **Attack** "CUT" 0.27H at right 0.20H, bottom 0.20H; **ThrowPrep** "POWER" 0.20H at right 0.48H, bottom 0.14H; **Interact** "TAKE" 0.17H at right 0.42H, bottom 0.40H (dimmed with no pickup target); **Recover** "STAND" 0.17H at right 0.18H, bottom 0.50H (only while Fallen and not destroyed); **Shove** 0.15H at right 0.68H, bottom 0.34H, a reserved, disabled, faint placeholder. Attack and ThrowPrep also aim while held (drag the held finger). ScreenGui `ShearForceTouchControls`: DisplayOrder 4 (below ThrowView's 5), IgnoreGuiInset, frames not Active; touch positions add `GetGuiInset`. The reticle, preview, meter and the top bar are kept clear of the art.
- **Finger ownership** (fixed at began, until ended or cancel): inside an enabled button not already held, that button (press); inside a held button, none (no second press, no aim); else stick zone with no stick finger, stick; else aim zone with no aim finger, aim; else none. A finger that began as stick/aim/none never presses a button, whatever it crosses. Disabled buttons fall through to the zones; a button disabled while held still releases on lift. Unknown ids and a repeated began are ignored.
- **Handler mapping** (the same Duel handlers the InputActions call): Attack press/release -> `onThrow` / `onThrowReleased` (tap = quick cut, hold and release = committed cut; throws once with power pending); ThrowPrep -> `onPowerPressed` / `onPowerReleased`; Interact press -> `onPickUp`; Recover press -> `onRecover`. Touch aim: `CameraRig:addAimDelta(touch:takeAimDelta())` right before `sampleInput()`, same clamps as the mouse. `Input:setTouchSource` merges the stick into `getMove` / `isSprinting` (larger magnitude wins, keyboard unchanged).
- **Activation and cancellation:** touch is active only while `UserInputService.PreferredInput == Touch`; it disables the default thumbstick and jump (`GuiService.TouchControlsEnabled`) and restores them when inactive or destroyed. Focus loss: `focusReset()` (the existing reset, which sets `cancelPending`) first, then `touch:cancelAll()` releases each held button once. Reassignment: `resetHandPrediction` first, then `cancelAll`. Switching away from touch with a finger down: the reset, then the releases. Cleanup: releases through the handlers. A held Attack cancelled lets its cut go; a ThrowPrep release is beaten by `cancelPending` in `DuelEdges.build` as before.
- **Deferred (no buttons):** dodge, block, parry, catch, attack-direction.

**Files:** new `src/shared/TouchGestures.luau`, `src/shared/ReleaseSample.luau`, `src/client/TouchControls.luau`, `tests/spec/releasesample.spec.luau`, `tests/spec/touchgestures.spec.luau`; changed `src/client/Duel.luau`, `src/client/CameraRig.luau`, `src/client/Input.luau`, `src/shared/Tuning.luau` (`Tuning.Touch` only), `HANDOFF.md`.

**Tests:** `releasesample.spec` 9 (same-frame regression with full and shortened boom, tracker semantics for 0/1/many steps, frozen resends, nil build, pending and clear, end to end), `touchgestures.spec` 21 (stick + aim together, deadzone/clamp/sprint, Attack tap and hold with drag aim, ThrowPrep + aim-zone adjust + Attack throw, ownership and crossing, disabled Recover, cancelAll, setLayout, action-path counters for each press/release exactly once).

**Results:**
- Duel set `--only cameraframing,duelcamera,aimalign,releasesample,touchgestures,duelcombat,duelinjury,duelitemimpact,pickups,throws,duelitems,duelreplication,dueledges`: 190 passed, 0 failed. Full suite: 376 passed, 0 failed.
- `python tools/check.py` 7 of 8; the only failure is the file scan on the untracked `assets/` files. `git diff --check` clean.

**Scoped Studio observations** (Studio playtest, desktop, one client, NOT touch emulation): the duel client starts with no runtime errors. `ShearForceTouchControls` exists and is hidden with `PreferredInput = KeyboardAndMouse`. The camera is Scriptable and `GuiService.TouchControlsEnabled` stays true on desktop. With the gui force-enabled at 1262x852, the reticle, status line and key hints stay clear. The reserved SHOVE slot sat just right of centre at that 1.48 aspect, so its label was dimmed (TextTransparency 0.75); on an 844x390 phone it falls about 69% across.

**Gesture limitations:** hit tests are rectangles, so the round buttons' corners count; the stick is dynamic with a fixed origin at touch-down (no floating re-centre); Recover is shown on Fallen without the `MinDownTime` check, so an early press gets the server's refusal; a held Attack cancelled by focus loss lets its cut go; switching away from touch with only a stick finger down still runs the focus reset (sets `cancelPending`), harmless but not strictly needed; positions are computed, not seen, on a phone.

**Evidence levels:** offline (Luau CLI) done; Studio desktop smoke done (above); Studio Device emulator touch: not run; real phone: pending.

- **Founder check (12-15 min), once:** in a two-client duel, move and aim at once, tap for a quick cut, aim while holding a committed cut, then set throw power, adjust aim and release beside cover. Fall and use Recover, then switch to mouse and check the existing bindings. Use Studio's Device emulator for touch. Repeat on a real phone if one is available; otherwise the phone check stays pending.
- **Next:** Phase 7 waits for Founder approval.

### Phase 6 follow-up: responsive touch layout (on top of `e5fdfeb`)

**Status: approved by the Founder (2026-12-27) at `c90fd5f`; real-phone testing is still pending.** Phase 7 started from it.

- **Reproduction (old height-only formula, `layoutFor` at `e5fdfeb`: centre x = W - right*H, y = H - bottom*H, diameter size*H, stick zone x 0-0.4W, y 0.3H-H), pinned in `touchlayout.spec` as "old formula reproduction":** at **390x844** POWER (ThrowPrep) spans x = -99.5 to 69.3 px and TAKE (Interact) starts at x = -36.2 px (both partly off-screen), and CUT (Attack) overlaps the stick zone. At **600x800** POWER and TAKE intrude into the stick zone. At **844x390** every button is on-screen and clear of the stick, so landscape was already fine.
- **Layout rule (`src/shared/TouchLayout.compute(Tuning.Touch, W, H, insets?)`, pure):** all numbers are **viewport pixels** (origin top-left of the full screen), the same space for drawing and hit testing; touch position + `GetGuiInset` into that space; the gui is IgnoreGuiInset with ScreenInsets None. **Safe rect** = viewport minus the device insets (a hidden `DeviceSafeInsets` probe gui supplies them). Stick and aim zones are the existing fractions of the **safe** rect. **Unit u** replaces H in the button numbers: `u = min(safe height, (room right of the stick zone minus ZoneGap 8 px) / arc width in units, 0.88 * safe height / arc height in units)`, then shrunk by 0.97 steps (at most 60) until no ACTIVE button (CUT, POWER, TAKE, STAND) touches the **centre-clear box** (viewport centre, 130 px each side, 56 px above, 64 px below: swing label, reticle, meter and held label; `Tuning.Touch.CentreClear`); never below `MinUnit` 160 unless the fit itself is smaller (fit wins). The disabled SHOVE slot is fitted on-screen and clear of the stick, but may touch the centre box. **Stick radius** = `StickRadius * min(safe w, safe h)`; the rest ring is clamped inside the safe rect and the stick zone. Landscape 844x390 with no insets gives u = 390 = H, so it equals the old layout (asserted to 1e-6).
- **Resize reset rule:** `TouchGestures:setLayout(layout, beforeReset?)` with a finger down and different geometry (viewport or safe rect; a layout without `viewport` counts as changed) calls `beforeReset` (Duel's focus reset) once, then `cancelAll` and returns its events, so each held button releases exactly once, the stick and aim zero, and the old finger ids are forgotten (their later moved/ended emit nothing). Identical geometry, or nothing held, only adopts the layout. New touches use the new layout.

| Viewport (insets) | u (px) | CUT diameter (px) | Smallest active button (px) |
|---|---|---|---|
| 844x390 | 390.0 | 105.3 | 66.3 |
| 390x844 | 299.3 | 80.8 | 50.9 |
| 600x800 | 466.2 | 125.9 | 79.3 |
| 390x844, top 47 bottom 34 | 299.3 | 80.8 | 50.9 |
| 844x390, left/right 47 bottom 21 | 369.0 | 99.6 | 62.7 |
| 320x568 | 243.7 | 65.8 | 41.4 (below 44; the spec allows 40 there, see limitations) |

- **Tests:** new `touchlayout.spec` 22 (3 old-formula reproductions; per viewport: fit/no-overlap/clear-of-stick/clear-of-reticle/size/stick-ring and a drag-area check (aim zone width >= 0.3 safe width and the strip above the highest button >= 0.25 safe height), landscape equals old, inset shrinks the safe rect, per viewport draw-vs-hit: a touch at each button centre presses it and just outside does not, Shove presses nothing). `touchgestures.spec` 27 (the 21 existing, with the old "setLayout keeps held roles" test rewritten to the new reset rule, plus 6: portrait move + aim, held CUT drag aims, POWER held + CUT throws once, portrait to landscape reset mid-gesture, identical geometry or nothing held never resets, cancelAll after a reset has no duplicates).
- **Results:** `python tools/run_tests.py --only releasesample,cameraframing,duelcamera,aimalign,touchgestures,touchlayout,dueledges,duelitems,throws,duelcombat`: 149 passed, 0 failed. Full suite: 405 passed, 0 failed. `git diff --check` clean. `python tools/check.py` 7 of 8 (stylua, selene, luau-lsp strict, rojo build and wiring, offline tests pass); the only failure is the file scan on the untracked `assets/` files.
- **Limitations:** the 320x568 stress size gives TAKE and STAND 41.4 px (under 44); aspect ratios between 390x844 and 600x800 are unmeasured; the arc is not mirrored for left-handed play; safe-area insets come from the probe gui, so a device that reports none is treated as full-screen.
- **Evidence levels:** offline geometry checks: done (above). Studio desktop playtest (one client, 1262x852, not touch emulation): no runtime errors; `ShearForceTouchControls` has ScreenInsets None and stays hidden on desktop with `TouchControlsEnabled` untouched; the probe reads AbsolutePosition (0, -58) + GuiInset (0, 58) = no insets; force-enabled, every drawn button frame (AbsolutePosition + GuiInset) matches `TouchLayout.compute` within 1 px of pixel rounding, so drawing and hit testing share one space. Studio Device Emulator touch: not run (Founder check). Real phone: pending.
- **Next:** done: the Founder check passed and gated Phase 7, which started from `c90fd5f`.

### Roadmap Phase 5 follow-up: align reticle, preview and release

**Status: checked offline; no scoped Studio playtest run. Phase 5 approved by the Founder in Studio (2026-12-26).**

- **Problem:** in the hooked duel shoulder view `CameraRig` rendered the robot's eased facing, while the throw preview and release used `DuelNet.lookOf` of the mouse aim, and `Duel` read pitch before `CameraRig.update` consumed that frame's mouse delta. Turning 90 degrees from idle, the rendered centre ray and the throw ray differed by about 89 degrees (89.28 at pitch 0) while the body was still catching up.
- **Aim sampling rule:** `CameraRig.sampleInput()` runs once at the start of each `Duel` render frame, before the basis, pitch and `fixed:advance`. Every record that frame (0, 1 or many steps) carries that sample; the camera renders it without re-reading the mouse (practice still reads in `update`). Preview = `DuelNet.quantize` of the sample (the next record's yaw/pitch when no step ran). Release = the throw record's own tick. Launch origin = the captured post-update camera view, including a shortened boom (unchanged); throw samples and batched resends unchanged; server unchanged. The robot's facing still eases and movement stays aim-relative. `Tuning.Camera.Duel.ViewFollowsAim = true` makes the hooked yaw the aim yaw; practice and Q view keep the facing yaw.
- **Files:** `src/shared/CameraFraming.luau` (pure `lookOf`, `offset`, `viewYaw`, `centerRay`), `src/client/CameraRig.luau`, `src/client/Duel.luau`, `src/shared/Tuning.luau`.
- **Ray error (new `aimalign.spec`, real Controller stepped twice, body 89.3 degrees off the aim):** before (render the facing) 89.28 degrees; after 0.00000 degrees. Tolerance = input quantization (half pitch step + half yaw step, 0.363 degrees); 600 randomised fast yaw/pitch frames with 0, 1 and 3 steps peaked at 0.353 degrees (quantization only).
- **Tests:** `aimalign.spec` (5): regression, fast yaw/pitch with 0/1/3 steps, full vs shortened boom (14 shortened poses; direction independent of boom, release aims along the ray from the shortened view), charged release mid-turn (preview = release, both match the ray), practice unchanged. Results: `aimalign` 5/5; duel set (`cameraframing,duelcamera,aimalign,duelcombat,duelinjury,duelitemimpact,pickups,throws,duelitems,duelreplication,dueledges`) 160 passed, 0 failed; full suite 346 passed, 0 failed; `git diff --check` clean (line-ending warnings only); `python tools/check.py` 7 of 8 pass, the file scan fails only on the untracked `assets/` files (CRLF, trailing whitespace, no final newline), none in the tracked source.
- **Founder check (10 min):** two clients; set throw power, turn quickly and release while the body is still turning; repeat while changing pitch and near the crate or a wall. Confirm preview and release follow the visible aim, cover still blocks contact, and the camera returns smoothly when clear. Check high and low cuts on a moving fighter, then fall, get up and toggle Q.
- **Next:** Phase 6 (two-thumb controls) waits for Founder approval.

### Roadmap Phase 5 Steps 2-3: duel shoulder framing, boom collision and aim consistency (committed at `7e7ae03`)

**Status: checked offline; approved by the Founder with the Phase 5 close (2026-12-26). No scoped Studio playtest was run for Steps 2-3 (Step 1 had an Edit-mode module check).** The Founder asked to proceed from Step 2 to Step 3 without a stop.

- **Tuning** (`Tuning.Camera.Duel`, duel [practice]): Distance 16.5 [14], Height 6.0 [5.68], ShoulderRight 2.6 [3.0], ShoulderUp 1.0 [0.6], StartPitch -0.3 [-0.35], MinPitch -1.2 / MaxPitch 0.35 unchanged, BaseFov 72 [70]. Collision: CollisionRadius 0.8, MinFraction 0.2, RestoreSharpness 5 1/s. Practice (`Main.client.luau`) unchanged: `CameraRig.new(facing)` with no profile gives today's values; Q first person unchanged.
- **Code:** new pure `src/shared/CameraFraming.luau`: `clearDistance` (`World.sweep` pivot to camera; 1 when clear, else `hit.t` - 0.02 clamped to [MinFraction, 1]) and `ease` (in at once, out exponentially). `CameraRig.new(facing, profile?)`, `setWorld(world)`, `boom` (reset in snap/setWorld); collision only on the third-person path when a world is set, so also while down. `Duel.luau`: `CameraRig.new(SpawnFacing, Tuning.Camera.Duel)` + `setWorld(world)`. Facing-to-aim and the mouse aim path are unchanged.
- **Server bound:** `Tuning.Duel.Items.MaxViewOffset` 24 -> 28. Worst duel camera from the body origin is 22.47 (pitch -1.2) + focus lag 25/14 = 1.79 -> 24.26, which would have silently rejected throws at sprint + full look-down. 3.7 studs margin; still bounds a forged view; codec +-128 fine.
- **Aim audit (no code change):** preview, pickup ray, packet hand report and throw launch sample all use the post-update camera pose (incl. boom); a throw record uses the previous frame's `previewReport`, the frame the player saw. Duel cuts aim from the input tick's yaw/pitch (`DuelEdges.stepFighter`, `DuelSession` setAim), independent of camera position, so boom length or collision cannot change reach; the server judges contact from the swept blade and World.
- **Observations:** at pitch about -0.3 the camera sits about 5 studs above the 6-stud pivot, above the 4-high walls and 1-high crate, so the boom rarely shortens in normal play: mainly looking up near cover or low during falls (a safety net, not a constant effect). Shoulder parallax: the centre ray runs ShoulderRight (2.6) right of the body line, so a near target under the reticle sits right of the swing line; throws still converge on the crosshair point. Sword throws at a near surface can land the tip up to about 3.3 studs before `through` (existing `ItemFlight` behaviour); the rock reaches within 0.6.
- **Tests:** new `cameraframing.spec` (9) and `duelcamera.spec` (6: view bound, `acceptHold` with the worst-case view, 64 crosshair-consistency cases, beside-crate aim on the crate, quick vs charged share the aim point, 864-case collided boom never inside crate/walls). Duel set `--only duelcombat,duelinjury,duelitemimpact,pickups,throws,duelitems,duelreplication,dueledges,cameraframing,duelcamera`: 155 pass, 0 fail. Full suite: 341 pass, 0 fail. `tools/check.py` 7 of 8 (stylua, selene, luau-lsp strict, rojo build pass; only the `git diff --check` + file scan fails, on untracked `assets/`); `git diff --check` clean.
- **Founder checks:** Step 2 (7 min): circle the crate, fight near a wall, turn quickly, fall and get up, toggle Q; the shoulder view stays readable and recovers smoothly near cover. Step 3 (8 min): from both clients, high and low cuts at a moving opponent, fight at the crate edge, throw with power set beside cover; players can read spacing, tell what stopped an action, and see the held item and injuries.
- **Next:** Phase 6 (two-thumb layout) waits for Founder approval.

### Roadmap Phase 5 Step 1: clear region flashes on hide and reassignment (committed at `c899d8b`)

**Status: checked offline and by a Studio Edit-mode module check; approved by the Founder (2026-12-26).** Phase 5 Steps 2-3 are recorded above.

- **Problem:** a region flash (`RobotView.flashRegion`) tints parts and fades over 0.35 s. A view hidden for an empty slot, or reused for another fighter, could keep the tint.
- **Fix:**
  - `RobotView.clearFlash` reuses `endFlash` (restores the part colours, `flashLeft` 0). `RobotView.setVisible(false)` now always clears an active flash.
  - `Duel.luau`: the local "assign" handler (~l.353) clears the flash on the new slot's view and on the previous own slot's view. The opponent reassignment block (`drawnAssignment` change, ~l.853) calls `view:clearFlash()` right after `endRagdoll(false)`.
  - Unchanged: the per-item `impactSeen` cursors, world-space cue positions and the `DuelEdges.impactAttributed` check for new flashes. Within a frame the reassignment block runs before `showItemImpacts`, so a flash drawn on the old view that frame is cleared and an impact attributed to the new assignment draws on the fresh view.
- **Evidence:** the offline harness loads only `src/shared`, so `RobotView` cannot be spec-tested. STUDIO EDIT-MODE (module only, not a playtest), against the Rojo-synced `RobotView`: flash LeftArm, simulate a mid-fade tint, `setVisible(false)`: colour restored, `flashLeft` 0. The same with `clearFlash` on a visible view (the reassignment path): restored, `flashLeft` 0. A new `flashRegion` afterwards is active with the untinted base.
- **Checks:** see the follow-up's Checks table below (140 targeted, 326 full, `check.py` 7 of 8 with only the `assets/` file scan failing, `git diff --check` clean).
- **Founder check (6 min):** hit a fighter with a rock, then replace or reconnect that fighter while the other client stays connected. The replacement has no lingering tint, the old cue does not replay, and a fresh hit still shows. Briefly compare quick, committed and crate-stopped cuts from both clients.

### Phase 4 follow-up: rock impact cues across fighter reassignment (committed at `b77b49f`, on `34c2bac`)

**Status: Phase 1 (reproduction) was approved by the Founder. Phase 2 was auto-approved by the Founder on completion. Phase 3 verification is checked offline; the Founder check is pending.** Scoped to cue handling only. Phase 5 (third-person combat camera) waits for Founder approval.

**Phase 1 — reproduce the assignment reset**

- `src/client/Duel.luau` cleared the whole per-item impact cursor (`table.clear(impactSeen)`) in two places:
  - The local "assign" message (~l.361), a remote callback outside the frame loop.
  - An opponent slot assignment change (~l.852). It runs before `showItemImpacts(poses:latestItems())` in the same frame, and also fires on a same-player reconnect.
- The next snapshot was therefore treated as a first sighting: record the newest serial, draw nothing.
- Floor-then-foot fixture (`duelitemimpact.spec.luau`): a continuous observer drew 1,2. The reassigned observer drew [] and recorded seen 2. Re-delivered and newer snapshots drew nothing, so the cues were unrecoverable.
- The clear applied to every item, not just the reassigned fighter's. The region flash was chosen by slot only, so a delayed impact could flash a replacement in a reused slot.

**Phase 2 — preserve the observer's impact cursor**

- **Fix:** both clears are removed. Fighter-specific resets are unchanged (sword cue serial, damage history, opponent injury, swings and cues, injurySkip, posture and ragdoll). No "new duel session" path exists within one client process, and `impactSeen` is local to the client start closure, so a fresh client still skips history on its first snapshot.
- **Identity:** `ItemImpact.assignment` is the struck fighter's assignment id at impact time (0 for the arena). `DuelItems.step(dt, bodies, slots, assignments?)` takes an optional 5th argument (0 without it); `DuelSession` passes `self.slots[slot].assignment`.
- **Wire v7** (`DuelNet.VERSION = 7`): the impact record is 24 B (v6 plus a u32 assignment). An item is 41 B, or 42 + 24k B with impacts, max 138 B at `ImpactHistory` 4.
- **Client:** world effects (dust, burst, label) always draw at the recorded point. The region flash draws only when `DuelEdges.impactAttributed(impact, current)` holds: target ~= 0, assignment ~= 0, current ~= nil and equal. `current` is `myAssignment` for the local slot and `drawnAssignment[slot]` for opponents.
  - A delayed impact never flashes a replacement.
  - A new fighter's flash can be skipped for at most the frames until its drawn assignment catches up (conservative).
  - `impactSteps` semantics are unchanged.

**Cue counts (continuing observer across reassignment)**

| | Drew | Seen after |
|---|---|---|
| Before | [] | 2 |
| After | 1,2 once, in order | 2 |

**Tests**

- `duelitemimpact.spec.luau`:
  - The two reassignment tests (local assign, opponent slot change) now draw 1,2 once.
  - Older cues stay suppressed across reassignment (serial 3 draws once).
  - A new observer skips history, then draws serial 3.
  - Codec round trip of the assignment (0x1234 and 0).
  - The real step records the slot's assignment, and 0 for the arena.
  - Attribution: same, replacement, nil, arena, 0.
  - Bounds: 1 + 24k.
- `dueledges.spec.luau`: `impactAttributed` unit test.
- `duelinjury.spec.luau`: wire version check now 7.
- Duplicate, reordered, skipped-snapshot and late-join tests are unchanged and passing.

**Checks** (re-run on the working tree that also holds the Phase 5 Step 1 flash cleanup)

| Command | Result |
|---|---|
| `run_tests.py --only duelcombat,duelinjury,duelreplication,duelitemimpact,dueledges,duelitems,pickups,throws` | 140 pass, 0 fail |
| `run_tests.py` (full) | 326 pass, 0 fail |
| `tools/check.py` | 7 of 8 pass; the file scan fails only on untracked `assets/` (CRLF, trailing whitespace, no final newline) |
| `git diff --check` | clean (exit 0; only LF-to-CRLF warnings for the two client files) |

- Preserved regressions: the terminal-hit and valid-trade tests (duelinjury), the two split catch-up tests (duelcombat), and the batched-throw codec test (duelitems).

**Founder Studio checks**

- **6 min (Phase 2).** Keep one client connected while the other leaves and rejoins. Compare fresh rock cues before and after. Old impacts must not replay, and the replacement fighter must not flash from a prior hit.
- **8 min (Phase 3).** From both clients, watch a quick cut, a committed cut, a crate-stopped cut, a terminal hit and a rock impact. Check that the cut phases read clearly and that both clients agree on the impact cues.

### Phase 4 closure: deferred damage after terminal hits and consecutive impact cues (committed at `34c2bac`)

**Status: Phases 1-3 were approved by the Founder (2026-12-26).** Prompt: [`PHASE-04-CONTACT-AND-CUE-FIX-PROMPT.md`](docs/milestones/PASS-04/PHASE-04-CONTACT-AND-CUE-FIX-PROMPT.md) on `origin/codex/pass-04-phase-04-contact-and-cue-fix-prompt` (`a64f59e`).

**Phase 1 — deferred cuts after a terminal hit**

- **Repro** (`swordRig()`, A pitch 0.30, B aim `(-3.2,0,-2.4).Unit` pitch 0.1, B head and torso one point short of breaking, A tap 40, B tap 44, `runWithBurst(rig, 80, 1, 28, 10, nil)`):
  - Before: A's record 63 (t = 0.5250), a clean quick Head cut, breaks B's head and downs B (verdict immediate). B's record 65 (t = 0.5417), a Torso glance on A, was still published as `deferred`. A ended 0,1,0,0,0,0.
- **Fix:** `DuelSession` `stopAfter(victim, time, reason)` (above `applyDamage`) cancels the victim's swing and drops its pending sweeps with t > T.
  - Grip loss uses it ("arm lost", unchanged). A head or torso break uses it ("disabled").
  - Sweeps at or before T still resolve.
  - After: only A's 63 is published, B's swing is "cancelled (disabled)", and A ends 0,0,0,0,0,0.
- A disabled fighter falls, so `DuelItems.applyRecord` drops the held item and ends any charge; no later throw. A throw released before T stays valid.
- **Tests** (`duelinjury.spec.luau`, 3):
  - The terminal-hit repro.
  - An earlier/simultaneous trade scan: 16 runs, 14 with B's contact at or before A's hit, including a tie at record 63 (t = 0.5250). Each B cut publishes once and damages A.
  - Grip loss still reports "arm lost".

**Phase 2 — consecutive impact cues**

- **Repro:** rock at `(0,0.42,12)`, velocity `(42,-20,0)`, zero spin; arena floor and a slot-2 foot box at `(0.72,0.5,12)` with half extents `(0.1,0.45,0.25)`; four 120 Hz steps. The server publishes arena serial 1, then fighter serial 2. `PoseItem.impact` carried only the newest, so an observer drew only serial 2.
- **Fix:** `Tuning.Duel.ImpactHistory = 4` (one flight makes at most 1 arena cue + 1 hit per fighter = 3 with two fighters). `DuelItems` keeps a per-item `recent` ring. `PoseItem.impacts` is oldest first; `impact` stays the newest.
- **Wire v6** (`DuelNet.VERSION = 6`, shared by input and pose packets): status bit 7 → u8 count k (1..4), then k 20-byte records (u32 serial, u8 target, u8 region, u16 speed in 1/8 stud/s, 3×f32 point).
  - An item is 41 B, or 42 + 20k B with impacts (62 for one, max 122).
  - Decode rejects count 0, count > 4, truncation and a bad region.
- **Client:** `DuelEdges.impactSteps(seen, impacts)` draws each serial > seen once, oldest first.
  - A first sighting records the newest and draws none (late join: no history). No impacts seeds 0.
  - Duplicate or older snapshots draw nothing and never lower `seen`. `impactStep` wraps it.
  - `Duel.luau` `showItemImpacts` draws the list in order.
- Impact physics is unchanged. Rock damage and interruption stay deferred (Task 3).
- **Tests** (`duelitemimpact.spec.luau`, 5):
  - The repro through `DuelItems` + codec + `impactSteps` draws serials 1 and 2 once each; the old newest-only path gives only 2.
  - Duplicate and reordered snapshots.
  - A skipped snapshot that still contains both events.
  - Late join, no historical effects.
  - Bounds: payload grows by 1 + 20k for k = 1..4, and history is at most 4 after 12 drops.
- **Integration edits:** the `dueledges.spec` "lower serial" check now expects no draw and an unchanged `seen` (serials never reset per session). The `duelinjury` wire-version check expects 6. A decoder's shadowed variable was renamed (`impactCount`).

**Phase 3 — verification and gate**

- Preserved regressions: "a defender's catch-up split across updates matches smooth delivery" and "a defender that starts sending late, then catches up in a split…" (duelcombat); "the throw sample travels with the throw record through overlapping batches (codec)" (duelitems).
- **Phase 4 closes with this pass. Phase 5 is the third-person combat camera; it has not started and waits for Founder approval.**
- **Checks.**

| Command | Result |
|---|---|
| `run_tests.py --only duelcombat,duelinjury,duelreplication,duelitemimpact,dueledges,duel,duelitems,pickups,throws` | 166 pass, 0 fail (split catch-up and batched-throw regressions included) |
| `run_tests.py` (via `check.py`) | 318 pass, 0 fail |
| `tools/check.py` | 7 of 8; the file scan fails only on untracked `assets/` |
| `git diff --check` | clean |

- **Founder Studio check — 8 min.** From both clients, watch a quick cut, a committed cut, a crate-stopped cut, a terminal hit and a rock impact. Check that the windup, active cut and recovery read clearly, and that both clients agree on the impact cues.

### Task 2 Phase 4: distinguish cuts and rock impacts (committed at `2a15f6a`)

**Status: checked offline; the Founder check is pending. Rock impacts deal no damage or interruption yet (Task 3).**

- **Server rules** (`ItemFlight.step` extras, `DuelItems.step`, `DuelSession.step` files `Session.impacts`):
  - A flying item strikes a fighter once per flight, on the fighter's body boxes. The thrower or dropper is ignored for `Tuning.Duel.ItemSelfIgnore` = 0.25 s after release.
  - The arena cue is recorded only for a flight's first impact, and only at speed >= `Tuning.Duel.ArenaImpactCueSpeed` = 6. A fighter hit first means no arena cue on that flight.
  - `DuelItems.drop` takes the dropper's slot. `Duel.ImpactLog` = 512 events are kept.
- **Wire v5:** `PoseItem.impact = {serial, target, region, point, speed}`. An item is 41 B, or 61 B with an impact.
- **Approximations:** impacts test the fighters' current boxes (no per-tick deferral like sword sweeps), and a sample already inside a box is ignored.
- **Client cues** (`DuelEdges.swingCue`, `cueStyle`, `cueReady`, `impactStep`, `impactLabel`, `impactStrength`):
  - Windup is amber for a quick cut and red-orange for a committed one, with a growing arc and a pulse at full draw.
  - Active is a neon edge. Recovery is grey, then a green ready flash when the swing returns to Idle.
  - HUD words: WINDUP / CUTTING / RECOVERING.
  - A rock impact is a burst with a "ROCK → HEAD" label plus a region flash. An arena impact is dust.
  - No duplicate local reactions were found in the duel client; the server cue is the only source.
  - Type-checked only: all of it is drawing.
- **Verified** in `tests/spec/duelitemimpact.spec.luau` (13 tests), through the real codecs and `DuelSession`: one impact per throw at a standing or walking B, with a bounce and no damage; each observer shows each impact once (lossy and duplicated packets, a late joiner, a rising serial); thrower, repeat and dropper exclusions; the arena rule; pickup and throw counts unchanged; cut cue phase order and the ready edge matching `Swing` for quick, committed and replicated swings.
- **Fixed in review:** `impactStep` seeds 0 for an item seen with no impact, so the session's first rock impact shows (it was silently recorded).
- **Observation:** a rebounding rock can strike its thrower after the 0.25 s ignore window. The rules allow it.
- **Checks.**

| Command | Result |
|---|---|
| `run_tests.py` | 310 pass, 0 fail |
| `tools/check.py` | 7 of 8; the file scan fails only on untracked `assets/` |
| `git diff --check` | clean |

- **Founder Studio check — 6 min.** Watch a quick cut, a committed cut, a crate-stopped cut, and a rock impact from each client. Identify when the attacker is committed and when they can act again.

### Task 1 Phase 3: replicated injury and equipment state (committed at `2a15f6a`)

**Status: checked offline; the Founder check is pending. No server rule changed.**

- **Verified** in `tests/spec/duelreplication.spec.luau` (9 tests), through the real codecs and `DuelSession`:
  - One pose broadcast serves every client. Two observers agree field for field (impact, damage, legMissing, destroyed, hand, items) through a clean cut, a grip-arm break and drop, a pickup, a leg break, a terminal hit and the restore.
  - Movement shows in the pose: hop peak 6.00, crawl peak 3.00, destroyed shows mode Fallen.
  - A mid-duel observer sees the current injuries and item holders on its first pose and replays no old cue (a first sighting only records the serial).
  - Reconnect: a fighter who leaves and rejoins is fresh (zero damage, both legs, new assignment) and the held item drops exactly once. The opponent's injuries persist. Sweeps pending at the leave never damage the newcomer.
- **Client helpers** moved to `DuelEdges`: `cueDamage`, `injuryNotice`, `supersededBy`, `rebaseValues` (`rebaseValues` has no test).
- **Fix (Agent B):** a reassigned slot now clears its stale cue, damage and opponent-injury memory.
- **Fix (orchestrator):** `Duel.luau:375`, a luau-lsp type error (the destroyed reason was passed as a boolean).
- **Practice damage keys stay solo-only.** The duel client's only `Input.new` passes nil debug handlers. Checked by reading the code; there is no automated guard.
- **Open question for the Founder:** reconnecting heals a fighter. That is the existing leave semantics, and a possible exploit to decide later.
- **Checks.**

| Command | Result |
|---|---|
| `run_tests.py` | 293 pass, 0 fail |
| `tools/check.py` | 7 of 8; the file scan fails only on untracked `assets/` (an earlier run caught the `Duel.luau:375` type error, since fixed) |
| `git diff --check` | clean |

- **Founder Studio check — 8 min.** Play brief exchanges from both clients. Check that each player can explain what hit them, why the weapon dropped, and how the injury changed their options. Reconnect one client mid-duel and check its view of both fighters and the shared items.

### Task 1 Phase 2: authoritative limb damage (committed at `2a15f6a`)

**Status: checked offline; the Founder two-client check is pending.**

- **Rules, and where they live.** The server applies the Pass 3 damage rules to duel fighters.
  - `src/shared/DuelInjury.luau`: pure data on one `Damage`. `gripSide` (right preferred, nil with no arm), `legs`, `canCommit`, `canSwing`, `canPickUp`, `throwCap` (`Tuning.Injury.LightThrowCap` with no legs), `fromDamage`, `values`, `broken`.
  - `DuelSession.applyDamage`, called from `publishHit` once per final contact, for every verdict. Arena contacts deal nothing. `Fighter.damagedSerial` refuses a repeated contact (`Swing.Hit.serial` only rises). `HitEvent.damage` records dealt, after, threshold, broke, down, ignored and dropped.
  - Consequences: a lost holding arm cancels the swing and the throw, and the item drops once. A lost leg calls `Controller.setLegs`. A head or torso break destroys the controller. `syncLimits` feeds `Swing.setLimits` and `throwCap`.
  - `FighterBody.boxes(…, { broken })` omits broken regions, so they stop intercepting cuts.
  - Throw cap: `DuelItems.stepHand` and `charge` take `cap`. Pickup: `applyRecord` takes `canPickUp`, and a refusal sets `lastRefusal = "no hand"`.
  - Restore: `restoreIfDue` runs after `Tuning.Duel.DisabledResetTime` (5 s) from the destroy. It builds a fresh injury, restores both legs, and drops the item. It cancels the swing and sends a rebase correction.
  - Wire `DuelNet.VERSION` 4: six u8 component damages per fighter, +6 bytes each. A two-fighter pose is 347/483/571 B.
- **Client.** `Prediction.mirrorInjury` applies the pose's legs and destroyed flag to the predicted controller. Limits and the throw cap are set at reconcile, `DuelEdges.Record.cap` feeds the replay, and `setBroken` hides broken parts. The grip hand is drawn, with a HUD notice and damage text on the hit cue. The `injurySkip` rebase heuristic is untested.
- **Known limits.** The views (`src/client/Duel.luau` and the rig views) are type-checked only. Thrown rocks deal no damage. One sword exists, so the grip, windup and trade tests give the attacker a stand-in hand index on B's sword (setup only).
- **Trade rule (fixed in review).** When a contact at sim time T breaks the victim's holding arm, `applyDamage` drops the victim's pending sweeps with t > T (from the severed swing). Sweeps at t <= T still resolve: an earlier or simultaneous trade lands. Covered by `duelinjury: a trade…` (before the fix, 6 of 18 scanned trades landed late).
- **Checks.**

| Command | Result |
|---|---|
| `run_tests.py --only duelinjury,duelcombat` | 49 pass, 0 fail |
| `run_tests.py` | 284 pass, 0 fail |
| `tools/check.py` | 7 of 8; the file scan fails only on untracked `assets/` |
| `git diff --check` | clean |

- **Founder Studio check — 6 min.** Break a grip during a charge and retrieve the weapon with the other client. Check leg loss, ordinary fall recovery, and a terminal hit.

### Phase A contact closure, Task 1 Phase 1: verified contact timeline (on `5ebe96a`)

**Status: checked offline. The Founder two-client check is pending. No gameplay source changed in this phase (test additions only).**

- **Verified baseline.** Smooth delivery gives one Quick Torso glance on B at attacker record 62, point (-6.140, 7.149, -6.985), t 0.5167. These cases agree with it on target, region, result, cut, record and point within 1e-3, with one hit, one cue and `timelineBreaks == 0` (asserted in the split tests): attacker bursts of 3/6/9 frames, both fighters bursting, defender late 9, defender splits 2/20 and 6/16, the 2/22 overlap with records 47-48 resent, and the late-start split.
- **Timing rules (`src/shared/DuelSession.luau`).**
  - Stamp: record `seq` sits at tick `seq + tickOffset`. The offset is set once at the first step after join or rebase, and never from later batch sizes. A step is never stamped after the current tick. Time the MaxLead clamp discards is a declared gap, counted as filed.
  - Coverage: a sweep at tick t resolves at once only when every opponent has `coveredTick >= t` (or is holding, unstarted or absent). Otherwise it waits in the attacker's pending queue (cap `MaxPending` = 32; overflow forces the oldest out).
  - Deadline: `contactDeadline = StaleTime + 2*STEP` = 0.2 + 2/120, about 0.217 s, checked only after all ticks of the update are processed.
- **Fallback.** The deadline verdict judges on the snapshots as filed, so a defender stale for 18 frames or more can differ from smooth (Head clean at record 61, 1.04 studs away). Accepted. Neutral steps stamp like real ones.
- **Cleanup paths, in `duelcombat: assignment cleanup…` unless noted.**
  - Target leaves or is replaced: resolves "departed", and the cue never names the newcomer (`a defender leaving with a verdict pending…`).
  - Attacker leaves: its queue is dropped and nothing is published.
  - Defender rebase: resolves the queue before its history is cleared. A scan of resync frames 25-33 gets verdict "rebase" at frames 31 and 32.
  - Attacker rebase: keeps its pending sweeps, which resolve later.
  - New swing reaching Active: drains the old queue with "deadline". With shipped tuning this is unreachable through input, because the silent defender is covered by StaleTime (0.2 s) or the MaxLead gap (0.3 s) before the next swing can reach Active (at least ~0.45 s later). The test widens `Tuning.Duel.MaxLead` to 1.0 and `StaleTime` to 3, disables the timed deadline, and restores them. Observed: swing 1 "deadline", swing 2 "deferred", one result per swing.
- **Checks.**

| Command | Result |
|---|---|
| `run_tests.py --only` (duelcombat, duel, duelitems, dueledges, pickups, throws, footwork, gait, steering, stride) | PASS 134/0 (before the new cleanup test; 135 with it) |
| `run_tests.py` | PASS 259/0 (duelcombat alone 24/0) |
| `tools/check.py` | 7 of 8; the file scan fails only on untracked `assets/` |
| `git diff --check` | clean |

- **Founder Studio check — 5 min.** In a two-client duel, land high and low cuts on a moving fighter, strike the crate, and left-click with throw power set. Both views should agree on each contact and the charged click throws exactly once.

### Phase A follow-up, Phase 1: late defender input changes the contact (on `f28af1d`)

**Status: reproduced offline, and the policy is agreed. No gameplay source changed. Phase 2 (the fix) awaits Founder approval.**

- **Reproduction.** The spec is `duelcombat: a late defender changes the contact today`. It uses `movingRig()`, the real input codec, and `runWithBurst(rig, 70, 2, 24, 9)`, which holds only the defender's records:
  - Smooth: one Quick Torso glance at attacker record 62, point (-6.140, 7.149, -6.985), t 0.5167.
  - Defender late 9 frames: one Quick **clean Head** hit at record **61**, point (-5.061, 7.216, -6.150), t 0.5083. That is **1.365 studs** from smooth.
  - Defender stale 18 and 30 frames: the same as late 9. A both-fighter burst matches smooth exactly.
  - The test is a characterization that stays green. `REQUIRE_LATE_DEFENDER_MATCH = false` turns it into the required match in Phase 2: same target, region, result and attack record, and a point within 1e-3.
- **Trace (`src/shared/DuelSession.luau`).**
  - `plan` steps the starved defender only when a record exists. Neutral steps wait for `StaleTime` (0.2 s), so its `boxHistory` freezes at t 0.3833.
  - Each attacker sweep's `boxesAt` takes the latest entry at or before t. That entry falls 0.058 s, then 0.092 s, then 0.125 s behind, and the hit is final at record 61 (`Swing.resolve`, then `lastHit` is written).
  - The late batch arrives two updates later. It is stamped with exactly the smooth-delivery timestamps and overwrites nothing. The data is right, but it arrives after the verdict.
- **Agreed policy for Phase 2.**
  - **Covered:** a defender is covered at t when its latest step is at or after t - STEP. A holding, unstarted, absent or reassigned defender always counts as covered.
  - **Pending:** a sweep against an uncovered opponent is recorded, not judged. A pending contact publishes no cue, writes no `hits` entry and increments no `Swing.hits`. Its retained entries are {seq, t, angle and waist range}, about 150 B each, capped at the active steps (at most 32), with overflow force-resolving the oldest. `Swing.sweep` is split into a pure contact test.
  - **Resolve:** in each timestamp pass, after the history insert, oldest first, stopping at the first uncovered entry. The earliest contact (the arena or the defender) wins, publishes one cue, and discards the rest.
  - **Swing state:** there is no rewind. The attacker's swing is set to the state the decided hit gives (Recovery from the hit angle, advanced by the elapsed steps), and only if the same swing is still running.
  - **Accepted approximations:**
    - Until the verdict, the attacker's provisional swing stays busy, which can refuse a power press that smooth delivery would allow within about 0.22 s.
    - In a trade, the other blade sees the provisional arm pose.
  - **Deadline:** an entry force-resolves at `t + StaleTime + 2*STEP`, a wait of about 0.22 s, against the existing `boxesAt` fallback. A stale defender normally resolves sooner, once its neutral steps cover t.
  - **Departures:**
    - The attacker leaves or is reassigned: its pending entries are dropped.
    - The target leaves or is reassigned: resolve at once against the arena only, so a cue never names a newcomer.
    - A rebase of the defender: force-resolve before its history is cleared.
    - A rebase of the attacker: keep the pending entries.
    - A new swing reaching Active: the old pending entries resolve first.
  - Movement, pickups and throws never wait. Both slots run the same code.
- **Cue review.** Clients show `lastHit` once per serial. Publishing only final contacts keeps both clients on one cue per cut. A provisional cue that is later replaced would show twice, so the policy forbids one.
- **Checks:** `python tools/run_tests.py --only duelcombat` and the full `python tools/run_tests.py` both pass (SCRIPT-RUNTIME).
- **Founder check (2 min, pending):** in a normal two-client duel, land one cut on a moving opponent and confirm both windows show the same contact.

### Phase 3, Phase A: authoritative sword contact (built on `b195713`)

**Status: checked offline. The Founder two-client check is pending.** No damage, shoves or dodges yet: a contact produces a hit event and cue only.

- **Input (`DuelNet` wire `VERSION` 3).**
  - Each record has a second flags byte `flags2` (7 bytes per record): `PRIMARY_UP_BIT` 1 and `SWING_CANCEL_BIT` 2. `SHOVE_BIT` 4 and `DODGE_BIT` 8 are reserved for Phase C.
  - `THROW_BIT` now means "left down", alias `PRIMARY_DOWN_BIT`.
  - Largest input packet: **290 bytes**.
- **Server rules (`DuelSession`, `DuelItems`, `Swing`).** Each stepped record applies, in order: movement, pickup, power, left down, left up, cancel, then the swing's timing.
  - **Left down** throws if a power is pending. Otherwise, with the sword held, it starts a swing. A cut starts only when no power was pending before or after the record and nothing was thrown, so throws keep priority.
  - **Left up:** a tap cuts Quick, and a hold past `HoldThreshold` cuts Committed.
  - **Refusals:** a power press is refused while a swing is busy.
  - **Swing cancels:**
    - a fall, or losing the item;
    - a cancel edge (M or focus loss while Held or in Windup);
    - a neutral (stale) step while Held;
    - a rebase.
  - **Aim:** the swing aims with the record's own yaw and pitch.
  - **Swing refactor:** `Swing` is split into `begin`, `advance`, `sweep` and `resolve` (plus `stepHeld`, and `capture`/`restore` snapshots). Solo `Swing.step` delegates to these, and the Pass 3 specs are unchanged.
- **Live hit regions (new `src/shared/FighterBody.luau`).**
  - The six regions' boxes come from the authoritative `Controller.State` and Tuning.Rig geometry, following RobotView's upright pose. The holding arm follows the swing pose. The practice target's boxes are unchanged; `PracticeTarget.segmentBox` is now exported.
  - **Approximations:**
    - lean is unsmoothed;
    - no arm pump or balance reach;
    - Fallen uses the kinematic fall pose, not the client ragdoll.
- **Consistent simulation time.**
  - In each server update, a fighter's j-th of n records is timestamped `time + (j - n) * STEP`. All fighters' steps are merged in timestamp order. At each timestamp:
    1. every due fighter steps;
    2. one box snapshot is taken;
    3. each active blade sweeps against the arena (including the crate) and the *other* fighters' boxes at that timestamp, from a per-fighter box history ring (cleared on a rebase or a new assignment);
    4. hits apply after all sweeps.
  - Slot order doesn't affect combat. The old `stepCount` rotation remains only for the Phase 2 pickup race.
- **Replication.**
  - `PoseFighter.swing`: a restorable `SwingState`, 6 bytes when idle and 50 in a swing.
  - `PoseFighter.lastHit`: a `HitCue` of 22 bytes (serial, swing, target slot or 0 for the arena, region, part, clean or glance, cut, point).
- **Client (`src/client/Duel.luau`, `src/shared/DuelEdges.luau`).**
  - Left up sends `primaryUp`. M or focus loss also sends `swingCancel`.
  - The own swing is predicted with the server's per-record rule (`DuelEdges.stepFighter`). It is rebuilt from the server's swing at `lastSeq` and the ring, and cleared on an assignment, a rebase or a reset.
  - Throw samples attach only to records `DuelEdges.predictsThrow` marks.
  - Opponent cuts are drawn from the replicated swing.
  - Hit cues show once per new serial on both clients; a fighter's first snapshot only records the serial.
  - F3 shows swing and hit state.
- **Specs (new `tests/spec/duelcombat.spec.luau`, 15 tests).** They run through the real input and pose codecs and `DuelSession`, and cover:
  - tap and hold;
  - a moving opponent;
  - high aim hitting Head and low aim hitting LeftLeg;
  - the crate intercepting a cut;
  - an arm shielding the torso;
  - one outcome per swing;
  - duplicate and replayed packets;
  - a click with power set throwing once and starting no cut;
  - a power press refused mid-swing;
  - swing cancel;
  - catch-up bursts of 3, 6 and 9 frames, which hit at the same record and point as smooth delivery (`point gap 0.000 studs`);
  - mirrored setups in swapped slots;
  - client edges;
  - client prediction against the server;
  - swing snapshot restore and replay;
  - pose round trips.

  Existing specs changed only for the v3 wire sizes: in `duel`, `duelitems` and `dueledges`, a plain click now sends only the left-down edge.
- **Checks:**

  | Command | Result |
  |---|---|
  | `python tools/run_tests.py --only duel,duelitems,dueledges,duelcombat,pickups,throws,charge,interrupts,injury,posture` | SCRIPT-RUNTIME: PASS, 129 passed, 0 failed |
  | `python tools/run_tests.py` | SCRIPT-RUNTIME: PASS, 250 passed, 0 failed, including the batched-throw (`1.801 -> 0.000`), hitch and reconnect regressions |
  | `python tools/check.py` | 7 passed, 1 failed. The failure is the file scan, which flags only the untracked `assets/` |
  | `git diff --check` | exit 0 |

- **Studio:** no playtest was run. Studio's synthetic mouse can't aim the camera or click, so it can't exercise a cut. The drawing of the own and opponent swings and the hit cues has only been type-checked.
- **Founder check (5 min, pending):**
  1. With two clients, land high and low cuts on a moving opponent.
  2. Swing through the crate's edge.
  3. Left-click with throw power set.

  Both views should agree on each contact (region, clean or glance), and the charged click should throw once with no cut.

### Phase 2 follow-up: the launch sample survives input batches (built on `283d499`)

**Status: checked offline; the Founder approved the two-client Studio check (2026-12-25).**

- **Bug.**
  - A packet's single hand report is the sample at its newest record.
  - A throw record that is *not* the newest record of a batch only got a provisional sample, from whichever overlapping batch queued it first.
  - **Before:** two overlapping batches, the same throw before the last record, different valid newest-record samples, delivered in both orders. Through the real codec this threw once per run, but the origin moved by **1.801 studs** and the velocity by **2.988 studs/s**. The review measured 2.819 with its own hands; the spec uses ±0.9-stud newest samples.
- **Wire (`src/shared/DuelNet.luau`, `VERSION` 2).**
  - `InputPacket.throws: { ThrowSample }?`, where `ThrowSample = { seq, hand }`. It rides after the optional 18-byte hand trailer as `u8 n`, then n × (`u8 offset from first`, 18-byte hand).
  - The trailer layout follows from the length alone:
    - 0 bytes after the ticks: no trailers.
    - 18 bytes: hand only.
    - 1 + 19n bytes: throws only.
    - 19(n + 1) bytes: both.
  - `MaxThrowSamples = 4`.
  - The decoder rejects a bad count or length. It drops single entries that are non-increasing, outside the batch, on a record without `THROW_BIT`, or that have a degenerate axis.
  - **Largest input packet: 266 bytes** (`MaxInputBytes`; 24 records + hand + 4 throw samples).
- **Client (`src/client/Duel.luau`).**
  - When a throw record is created, it captures once the quantized body-frame report the throw preview used (`previewReport`). If there is none, it uses that frame's hand pose.
  - Every batch that resends the record carries that same entry, never rebuilt at send time.
  - Samples are bounded like the replay ring and dropped once the server acknowledges the record.
  - They are cleared on a rebase, a reset or a rejoin. A replay correction drops those past `own.seq`.
  - M and focus-loss cancellation (`DuelEdges`) are unchanged.
- **Server (`src/shared/DuelSession.luau`, `src/shared/DuelItems.luau`).**
  - `fighter.throwSamples[seq]` is written once, only for a record in that packet that is still queued and has `THROW_BIT`, after `DuelItems.acceptHold`.
  - `applyRecord` launches from that record's own sample.
  - **Fallback:** a missing or invalid sample launches from the **default hold**. A throw never reads a movement report, so the fallback is the same in any arrival order.
  - Movement samples and `fighter.hold` still drive the drop on a fall or disconnect, exactly as before.
  - `clearQueue` (rebase, resync, leave) clears the throw samples too.
- **After:** `[throw batch] origin delta before 1.801 studs, after 0.000; velocity delta before 2.988, after 0.000`.
- **Specs (`tests/spec/duelitems.spec.luau`).** New tests, through the codec, cover:
  - both delivery orders;
  - loss of the first batch and a later resend;
  - loss of the newest-sample batch;
  - duplicates;
  - a resend after the step;
  - a missing and an invalid sample, each falling back to the default hold identically in both orders;
  - entries on a non-throw record or outside the packet;
  - a rebase and a rejoin;
  - codec round trips, the cap, and malformed trailers.

  The simulated client now sends `throws` for its throw records, like the real client. The two `283d499` exact-sample tests now send the throw record's entry, because a throw with no entry uses the default hold. Their assertions are unchanged: `[throw order] ... new rule: 0.000 studs` and `[dueledges] bug sequence throws: before=1 after=0` still hold.
- **Checks:**

  | Command | Result |
  |---|---|
  | `python tools/run_tests.py --only duel,duelitems,dueledges,pickups,throws,charge,interrupts,injury,posture` | SCRIPT-RUNTIME: PASS, 114 passed, 0 failed, including the hitch repro and the reconnect regressions |
  | `python tools/run_tests.py` | SCRIPT-RUNTIME: PASS, 235 passed, 0 failed |
  | `python tools/check.py` | 7 passed, 1 failed. The failure is the file scan, which flags only the untracked `assets/` |
  | `git diff --check` | exit 0 |

- **Studio:** no playtest was run. Studio's synthetic mouse can't aim the camera or click, so it can't exercise a batched throw.
- **Founder check (8 min, passed 2026-12-25):**
  1. In a two-client duel, race for the sword and confirm it has one holder. Let the other fighter take the rock.
  2. Set different throw powers, then jog and turn while throwing. Compare the preview, the visible release and the first impact from both clients.
  3. Charge again, then free the cursor (M) or switch focus before throwing. The item should stay held, and the next charge should start at zero.
  4. Check that a fall or a disconnect drops the held item once, and that the other fighter can retrieve it.

  Packet reordering and loss are covered by the offline regressions.

### Phase 2 follow-up: throw ordering and cancellation (built on `0a17170`)

The review found two bugs. This follow-up fixes both. It is checked offline, and the **Founder two-client check is pending**.

- **The launch sample belongs to its record (`src/shared/DuelSession.luau`).**
  - **Before:** `takeHold` replaced `fighter.hold` with every arriving packet's hand report. When the throw packet and the packet before it, with different in-bounds hand samples, arrived in reverse order, the launch origin moved by **0.602 studs**.
  - **Now:** a packet's report is the client's sample at its newest record, `L = first + #ticks - 1`. `takeRecords` stores it per seq in `fighter.samples`:
    - an exact sample (`seq == L`) is written once and never replaced;
    - a record first queued from a later packet keeps that packet's report only provisionally, until an exact one arrives;
    - duplicates, stepped records and out-of-bounds reports never write.
  - The stepper copies a record's sample into `fighter.hold` as it steps that record. So a throw launches from its own sample, else the last stepped valid sample, else the default hold. The drop on fall or disconnect uses the same step-ordered hold.
  - `clearQueue` (rebase, resync, leave) clears the samples. A pickup still clears the hold, and a rejoin starts as a new fighter.
  - The server checks are unchanged, and no wire format changed.
  - **After:** in order, reversed, duplicated, interleaved, and a resend of the throw with a moved camera give the same origin, velocity and charge. `[throw order] origin delta old rule (reversed vs in order): 0.602 studs; new rule: 0.000 studs`.
- **Cancellation beats queued input (`src/client/Duel.luau`, new `src/shared/DuelEdges.luau`).**
  - **Before:**
    - A left-click queued while charging, then M before the next fixed step, sent one record with the cancel's power release *and* the throw. `DuelItems.stepHand` set the power and then threw.
    - A charge pressed and then cursor-freed before the step also left the queued power press in place.
  - **Now:**
    - The per-step edge decision is the pure function `DuelEdges.build`, and the client uses it directly.
    - While a cancel is pending, a record never carries a throw, and never carries a power press other than the one that cancels a set power.
    - Freeing the cursor (M) clears the queued press, release and throw, and resets the power key. A focus loss already cleared every edge.
    - A press refused while the cursor is free, or while off the feet, clears the queued press and throw too.
    - A fresh charge starts at 0.
    - Tap, hold, release, throw from Charging or Set, and right-click to cancel a set power are unchanged.
  - **After:** `[dueledges] bug sequence throws: before=1 after=0`.
- **Specs:**
  - `tests/spec/duelitems.spec.luau` has 4 new tests:
    - arrival order, duplicates and resend;
    - an invalid sample, and a record without a sample;
    - a correction clearing samples so an old one can't reach the new numbering or another item;
    - a rejoin, where an old fighter's sample can't reach the new assignment.
    - One existing codec test now steps once, because the hold is set at step time.
  - `tests/spec/dueledges.spec.luau` has 8 new tests: the bug sequence, before and after, a click after the cancel, a cursor free with a queued charge, a fresh charge from zero, focus loss, a cancel from Set, and the normal gestures.
- **Checks:**

  | Command | Result |
  |---|---|
  | `python tools/run_tests.py --only duel,duelitems,dueledges,pickups,throws,charge,interrupts,injury,posture` | SCRIPT-RUNTIME: PASS, 110 passed, 0 failed, including the hitch repro (one correction each, no-hitch controls none) and the reconnect regressions |
  | `python tools/check.py` | 7 passed, 1 failed |
  | `git diff --check` | exit 0 |

  The `check.py` steps that pass (STATIC unless marked) are tool versions, the rojo build, the sourcemap, stylua, selene and luau-lsp strict, plus the offline tests (SCRIPT-RUNTIME, 231/231). The one failure is the file scan, which flags only the untracked `assets/`.
- **Studio:** no playtest was run for this follow-up. The Phase 2 smoke test showed that Studio's synthetic mouse can't aim the camera or click, so it couldn't exercise either bug.
- **Founder check (8 min, pending):**
  1. In a two-client duel, race for the sword and confirm there is one holder. The other fighter takes the rock.
  2. Charge while moving and turning, throw, and compare the preview with the launch and the first impact.
  3. Charge and press M, or switch focus, before releasing. The item should stay held and the preview should clear. A fresh charge should start at zero.
  4. Repeat a fall and a disconnect while charging. Each item should drop once and the other fighter should be able to retrieve it.

### Phase 2: shared sword and rock (built on `a810e5f`)

- **Actions ride the input records.** `DuelNet.Tick` flags:
  - `1` sprint and `2` Space, as before;
  - `4` power down and `8` power up (right mouse edges);
  - `16` throw (left mouse, sent only while a power is pending);
  - bits `32|64` the pickup item index (1 sword, 2 rock): E toward the cue target.
  - The record stays 6 bytes.
  - Each press belongs to one seq. The server steps it once, ignores duplicates, and drops it with old-generation records after a rebase, as with the Space press.
  - Charge time counts in fighter steps (1/120 s), so the client and server agree exactly.
- **Server-owned items (`src/shared/DuelItems.luau`, pure).** One pool wraps a `Pickups` instance for the items; its own single hand is unused. Each slot gets a hand: `held`, `mode` (Idle, Charging or Set), `throwHeld` and `setCharge`.
  - `stepHand` holds the Pass 2 throw rules and is shared with the client's prediction.
  - **Pickup** requires a Grounded item, an empty hand, the fighter on its feet, and `Pickups.reachable` (reach plus obstruction). The client's crosshair aim is not re-checked.
  - **Contested pickups:** records are stepped in order, and the starting slot alternates every `DuelSession.step`. Two presses for one item give one holder, and the second is refused. In the spec, each slot won 4 of 8 same-tick phases.
  - **Throws** go through `DuelItems.throwLaunch`, which wraps `ItemFlight.launch`, with:
    - the last valid hand report, in the body frame;
    - the record's quantized look (`DuelNet.lookOf`);
    - the server's velocity and charge.
  - Flights step once per server fixed step. An item that leaves the arena returns to its spawn, Grounded.
  - **A fall** (not on its feet) or **a leave** cancels the charge and drops the item once, with `ItemFlight.dropLaunch`, from the last valid hold pose and the server's velocity. It settles and either fighter can pick it up.
  - The server never clones or moves the Workspace assets. `DuelServer` lists the available items with `PickupAssets.find`.
- **Hand report (input packet):** an optional 18-byte trailer, attached while the server-confirmed hand holds an item.
  - It carries the held item's pivot, its right and up axes, and the camera origin, in the body frame of the predicted state.
  - The server accepts it within `Tuning.Duel.Items.MaxHoldOffset` (6) and `MaxViewOffset` (24), and keeps the last valid report.
  - The fallbacks are `DefaultHold` and `DefaultView`. A report is cleared on pickup, so a throw before the first report would use `DefaultHold`. The client attaches reports once the snapshot shows the item held, before it can charge.
- **Assignments:**
  - A new fighter starts at `generationFloor`, a generation above any earlier occupant's. A previous occupant's in-flight packets are therefore old-generation and cannot act; they cause at most one extra fresh state.
  - The "assign" message carries `assignment`. The client ignores own-slot snapshots of any other assignment (`ownLatest` in `Duel.luau`), so a late snapshot of the previous occupant never fills the new hand.
  - A new fighter starts empty-handed.
- **Snapshot:**
  - Per fighter, the server hand at `lastSeq`: u8 held, u8 mode, f32 throwHeld, f32 setCharge, after the assignment. `FIGHTER_BASE` is 156.
  - After the fighters, the items: 41 bytes each (index, status, holder slot, u16 throws, position, right, up).
  - Sizes: 249 bytes for one fighter with both items, 405 for both upright, and 629 for the worst case (both getting up, both items in flight). All fit the 900-byte unreliable budget.
- **Client (`Duel.luau`, `PoseBuffer`, `PickupView`):**
  - Input's existing E and mouse handlers set pending edges, and each fixed step puts them into exactly one record.
  - **Local hand:** a ring of own records. Each own snapshot copies its hand at `lastSeq` and replays the later records through `stepHand`.
    - After a rebase the ring is cleared, and after a replay the entries past the corrected seq are dropped.
    - A throw press lost to a rebase leaves the hand holding.
    - A `powerUp` lost to a rebase while the key is up is sent again.
  - **Items:** drawn from snapshots on the poses' render time, through a display mirror (`Pickups`).
    - A change of status, `throws` or holder snaps.
    - Items the player holds or has just thrown use the newest snapshot, so a confirmed pickup or throw shows without the 100 ms interpolation delay.
    - A held item is drawn at its holder's `getGrip("Right")`, on either robot. `PickupView.update` gained an optional `heldPoses` argument; the solo calls are unchanged.
  - **Pickup cue:** the solo `findTarget`, shown only when the server-confirmed hand is empty and the fighter is on its feet.
  - **Preview and meter:** `throwLaunch` with the wire-quantized hand report, the newest record's look, the predicted velocity and the local charge. They clear as soon as the predicted hand is Idle or empty, or the fighter is not standing.
  - The F3 `duel` line gains the hand, the server-held item and the item states.
- **Specs:** `tests/spec/duelitems.spec.luau` (16), SCRIPT-RUNTIME:
  - the codec, bad hand reports and the packet sizes;
  - the hand state machine;
  - simultaneous pickup, same-tick and a few ms apart, and the slot-order check;
  - two hands holding different items with independent charges, the server hand equal to the client replay;
  - sword and rock throws and retrieval by the other fighter, the launch equal to the client's within 1e-3;
  - a fall mid-charge;
  - a disconnect while charging, then a rejoin with empty hands and a normal pickup;
  - a duplicated THROW packet;
  - a rebase with an old-generation THROW and PICKUP, including the client reconcile;
  - a continue correction replaying a throw;
  - a leave and rejoin with packets in flight;
  - out of bounds;
  - refusals (out of reach, behind the crate, fallen).
  - `duel.spec` was updated only for the new flag mask, the pose size and `items` in hand-built poses.
- **Checks:**
  - `python tools/run_tests.py --only duel,duelitems,pickups,throws,charge,interrupts,injury,posture`: 98 passed, 0 failed, including the hitch and reconnect regressions.
  - `python tools/check.py`: 7 passed, 1 failed. Rojo build, sourcemap and wiring, stylua, selene and luau-lsp strict pass, and the offline tests pass 219/219. The one failure is the file scan of the untracked `assets/` only.
  - `git diff --check`: clean.
- **Studio smoke test (orchestrator, one client, Play):**
  - Rojo had synced the new modules.
  - Starting the game raised no script errors. The fighter was assigned P1, and the Workspace held exactly one sword and one rock at their spawns.
  - E presses, walking and F3 ran without errors. The F3 line showed 0 corrections, an empty server-confirmed hand, and both items grounded.
  - Not exercised: the pickup itself. The camera ignored the synthetic mouse, so the crosshair could not be put on an item.
  - Also not exercised: throws, two clients, drops and rejoins.
- **Pending (Founder, two clients):** one sword and one holder under a race; different powers on both; throw and retrieval by the other fighter; a fall and a disconnect mid-charge; a rejoin with empty hands.
  - The visual placement of held items in each robot's hand, especially the sword's hold axes on the opponent.
  - The cue and highlight feel, and the meter and preview under real latency.
- **Known limits:** `LightThrowCap` (legless throws) does not apply in the duel, because duel injuries come later. Hits from thrown items do no damage yet.

### Phase 1: two fighters and responsive replicated movement

- **Mode:** `Tuning.Duel.Mode` = `"Duel"` (default now) or `"Practice"` (the approved Pass 3 solo build, unchanged: practice robot, F3 damage keys, R reset). In duel mode `Main.client` hands over to `src/client/Duel.luau` and `Arena.server` starts `src/server/DuelServer.luau`. Same arena; no practice robot or debug damage keys in the duel.
- **Slots and spawns (`DuelSession.spawnsFor`):** slot 1 (P1, cyan visor) on the SpawnPad facing the crate; slot 2 (P2, pink visor) mirrored through the crate centre, facing back. Join order assigns; a third player waits and takes the first slot freed.
- **Server owns movement (`src/shared/DuelSession.luau`, pure):** one Controller per fighter, the movement rules unchanged, the kinematic fall (no client ragdoll feeds the server). A client sends one quantized record per 120 Hz step (`DuelNet.Tick`: move, sprint, aim yaw and pitch, the Space press). The server steps each fighter once per record, paced by server time (`MaxLead` 0.3 s banked at most). With no record for `StaleTime` (0.2 s) it steps neutral records (input cleared: the fighter stops) and flags it stale. Duplicates are ignored, records more than `MaxQueue` ahead dropped, and packets limited to 90/s per player. A disconnect drops the slot, queue and checks.
- **Prediction (`src/shared/Prediction.luau`):** the client steps its own Controller with the same record it sends, so movement and camera answer at once. Each packet carries every record the server has not acknowledged (at most 24) plus a check: the predicted position and mode after the newest. When the check disagrees with the server (`CheckTolerance` 0.02 studs, or the mode), the server sends its full state (`DuelNet.capture`, reliable), at most every 0.1 s. The client takes it and replays its later records. After a correction the server holds neutral steps for `StaleTime`, so a client that fell behind (a long hitch) catches up once instead of looping.
- **Fix Phase 1 (review: corrections looping after a client hitch).** Reviewed commit `fabdcb4`.
  - **Cause:** after a hitch, the server had stepped neutral records past the client's numbering, and it could not tell input built on a correction from packets already in flight. The fixed `StaleTime` grace after a correction was shorter than the round trip at 100-140 ms each way, so the server went back to neutral steps before the client's new records arrived, and corrected again.
  - **Now:** each correction carries a **generation**, and packets carry the generation applied (the `ack` field). A correction is one of two kinds:
    - *Continue:* the client has already sent records past S. Those records are kept, the client replays them, and there is no pause.
    - *Rebase:* the client is behind S, or restarted. The client drops its unconfirmed records and numbers on from S + 1. The server holds the fighter at S until the first packet of the new generation arrives, at most `RecoverTimeout` (1 s), after which neutral steps resume.
  - **Rules:** packets of an older generation never carry a check or end a hold. After a rebase their records are ignored, Space presses included. A packet claiming an unsent generation is refused, and the client ignores a duplicate or old correction. A client that keeps answering with an old generation gets at most one full state per `RecoverTimeout`. `resync` (client restart) is a rebase too.
  - **Repro (SCRIPT-RUNTIME, `duel.spec`):** a 350 ms and a 1 s hitch at 100 and 140 ms each way plus 10 ms jitter, 7 s runs, tested both with a long catch-up frame after the hitch (Roblox's `FixedStep`) and with the time lost outright.
    - Before the fix: 8 corrections and 2.1 s to resume (350 ms, 100 ms each way, time lost).
    - After: 1 correction in every case, held 217 / 283 ms, fresh input consumed 367-483 ms after the hitch ends.
    - Not stale at the end; 0.000000 studs between client and server at the same seq.
    - The other fighter steps 120/s throughout with no corrections; no-hitch controls have 0 corrections.
  - **Known effect:** during a rebase hold (about one round trip) the interrupted fighter stands still on every screen.
- **Fix Phase 2 (review: opponents could not see each other's vertical aim).** Done offline; **Founder two-client check pending.**
  - **Server (`DuelSession`):** the pose carries the fighter's last accepted aim: the yaw and pitch of the last record the server stepped (`fighter.last`).
    - A neutral step (stale input, a rebase hold, a resync) keeps that aim. A packet of an old generation never changes it.
    - A new fighter starts from `DuelNet.aimed(spawn.facing)`, which is its own spawn's facing with pitch 0. This covers a new join, a reused slot, a rejoin with the same userId, and a waiting player promoted into a free slot. Slot 2 therefore never starts at yaw 0, and never with the previous occupant's aim.
  - **Wire (`DuelNet`):** `PoseSource` gains `yaw` and `pitch`, the raw Tick units.
    - `PoseFighter` gains `aimYaw` (radians, [0, 2π), the CameraRig convention) and `aimPitch` (radians). `facing` stays the body facing.
    - The aim adds 3 bytes per fighter: u16 yaw at +15 and i8 pitch at +17. `FIGHTER_BASE` goes from 139 to 142 bytes (an earlier note said 138 to 141, which was a miscount), and the decoder clamps pitch to ±127. `VERSION` is unchanged, because client and server ship together.
  - **Client:** `PoseBuffer.sample` returns a third value, `Aim` = `{ direction, pitch }`.
    - It interpolates with the same snapshot pair and blend as the pose. Yaw takes the short way across the 0/2π wrap, pitch blends linearly, and a mode change snaps to the newer snapshot.
    - `Duel.luau` passes the aim into the existing `RobotView` posture path, so `Posture.step` applies the current neck and waist limits and smoothing.
    - When a slot's userId changes, or the slot disappears and comes back, the view's posture is reset with `Posture.reset`.
    - The player's own view, camera and solo path are unchanged.
  - **Pose sizes for two fighters (SCRIPT-RUNTIME):** 294 bytes upright, 430 bytes fallen, and 518 bytes getting up (the largest case).
  - **Known effect:** pitch alone never turns the body. A yaw change still turns the body toward the aim, as before (the Controller's facing target).
- **Fix Phase 3 (regression checks on `d43a664`).** Done offline; **Founder two-client and practice check pending.**
  - **`python tools/check.py`:** 7 passed, 1 failed.
    - Passed: tool versions, rojo build, rojo sourcemap and wiring, stylua, selene and `luau-lsp analyze src` (strict), all STATIC. The offline tests also passed (SCRIPT-RUNTIME, 198/198).
    - The one failure is the file scan's line-ending, whitespace and final-newline check. It flags only the Founder's untracked art in `assets/rock-pickup/` (14 files: `.blend`, `.glb`, `.png`, `.json` and `.py`), not gameplay code. Nothing outside `assets/` is flagged.
  - **`git diff --check`:** clean.
  - **Preserved behaviour (SCRIPT-RUNTIME, by spec):**
    - Independent movement: "each fighter's server movement is its own prediction, and neither affects the other".
    - Crate interaction: "both sprint into the crate from opposite sides …", plus the solo `crate` and `recovery` specs.
    - Fall and Space get-up: "a fall decided on the server reaches the client, Space gets it up, and both agree".
    - Disconnect and slot reuse: "a disconnect frees the slot …" and "a new fighter in a reused slot starts from its own spawn's aim".
    - Solo practice: Fix Phases 1-2 touched only the duel files (`DuelSession`, `DuelNet`, `Prediction`, `PoseBuffer`, `Duel.luau`, `duel.spec`, plus `Tuning.Duel.RecoverTimeout`, which only the duel reads), and every practice spec still passes (pickups, ragdoll, injury, swing, strike, throws, gait and the rest).
  - **Repro conditions, recovery results and aim changes** are recorded under Fix Phases 1 and 2 above. The focused hitch regressions re-ran unchanged: 1 correction in each of the 8 cases, fresh input resumed 367-483 ms after the hitch, 0 corrections in the no-hitch controls, and 0.000000 studs between client and server at the same seq.
- **Fix Phase 2 follow-up (review: a reconnecting opponent blended with its old pose).** Offline checks passed and the Founder approved the reconnect fix in Studio.
  - **Cause:** `PoseBuffer` dropped a slot's snapshots only when the userId changed or a snapshot left the slot out. When the same user reconnected to the same slot and the observer never received the empty-slot snapshot (the pose remote is unreliable), the fresh spawn blended with the old buffered pose. The review measured 5.7° of old pitch and 0.51 studs of old position.
  - **Repro (SCRIPT-RUNTIME, `duel.spec`):** an opponent moves for 1 s with a pitch of 0.6 rad while an observer receives its 30 Hz snapshots. The opponent then leaves without the empty-slot snapshot being delivered, the same user rejoins slot 2, the fresh pose is delivered, and the observer samples at `renderTime` for 24 frames.
    - With the old `PoseBuffer`, the worst sample was 4.284 studs, 122.7° of yaw and 34.7° of pitch off the fresh spawn.
    - After the fix: 0.000 studs, 0.00° and 0.00°.
  - **Fix: a server-issued assignment identity.**
    - `DuelSession` keeps a session-wide counter, `session.assignments`. Every `join` that creates a fighter increments it and stores it as `fighter.assignment`. That covers a new player, the same user rejoining, and a waiting player promoted into a free slot.
    - Corrections (continue and rebase), holds, `RecoverTimeout` and `resync` never change it.
    - `DuelNet` adds it as a u32 at fighter offset +18; the vectors start at +22. `FIGHTER_BASE` is now 146.
  - **Client:**
    - `PoseBuffer.push` drops a slot's entries when the assignment or the userId differs from the newest buffered entry. Within one assignment nothing changes: short-path yaw, linear pitch and mode-change snaps.
    - On a new assignment, `Duel.luau` calls `view:endRagdoll(false)`, which drops a leftover ragdoll without freezing its pose for a get-up blend. It also clears `view.getUpFrom` and runs `Posture.reset(view.posture)` before the first update.
    - The player's own camera and practice mode are unchanged.
  - **Specs:**
    - the assignment identity is stable for the same fighter and new for a new one;
    - a same-user reconnect with and without the empty-slot snapshot, checking rendered position and aim;
    - a different user taking the slot with the empty-slot snapshot missed;
    - corrections and rebases keep the observer's buffered snapshots;
    - the codec round-trip, with the u32 wrapping.
  - **Pose sizes for two fighters (SCRIPT-RUNTIME):** 302 bytes upright, 438 bytes fallen and 526 bytes getting up, each under the 900-byte unreliable budget.
  - **Checks:**
    - `python tools/run_tests.py --only duel,posture`: 42 passed, 0 failed.
    - `python tools/check.py`: 7 passed, 1 failed. Everything passes except the file scan, which flags only the untracked `assets/`. The offline tests pass 203/203.
    - `git diff --check`: clean.
  - **Studio only:** the visible rig on a reconnect (fresh spawn, own aim, no leftover ragdoll) and the camera behaviour.
    - Not reset on a reconnect: the view's short smoothing values (`leanView`, `pushOff`, `armPose`), which relax within a fraction of a second.
    - If an arm visibly pops on a reconnect, start there.
- **Opponent (`src/shared/PoseBuffer.luau`):** the server broadcasts every fighter's pose at 30 Hz (`DuelNet.encodePose`; since Phase 2, 405 bytes for two upright fighters with both items and 629 for the worst case). Clients draw others `InterpDelay` (0.1 s) behind the quickest-arrival estimate, blending positions, feet, lean and the fall; a mode change snaps to the newer snapshot. The pose feeds the same `RobotView` through a view-only source; a fall shows as the client-side ragdoll on both screens.
- **View (`RobotView`):** `RobotView.new(key)` makes one working copy per slot (`ShearForceRobotR15_Duel1`, `_Duel2`), cloned from the saved rig. Also new: `setVisible`, `setVisorColor`, and `viewOnly`, a `Source` that draws the ragdoll without feeding it back. An opponent carries a name board ("P2 · name").
- **Controls in the duel:** WASD, Shift, Space (get up, sent with the record), Q, M, F3 (adds a `duel` line: seq, server ack and lag, corrections, snapshots, opponent mode). R does nothing ("no reset in a duel"). Since Phase 2, E, right mouse and left mouse pick up and throw (see Phase 2). The 1-6/Z/X/C debug keys do nothing.
- **Remotes:** `ReplicatedStorage.ShearForceDuel` with `Input` and `Pose` (UnreliableRemoteEvent) and `Control` (RemoteEvent: assign, correction, waiting; the client sends "hello" on start, so a restarted client resyncs).
- **Checks:** `tests/spec/duel.spec.luau` (29 specs; Fix Phase 2 added the aim round-trip, the pose size when fallen or getting up, a stationary fighter looking up and down, a stale or held fighter keeping its aim, aim changing only with stepped records, slot reuse starting from the fighter's own spawn aim, the yaw-wrap and pitch interpolation, and a replacement never inheriting the old aim) runs the session with two or three simulated clients over a simulated network:
  - codecs: bounds, malformed and NaN packets, the pose size;
  - capture and restore are exact;
  - slots and opposing spawns, and the third player waits;
  - prediction equals the server step for step (latency plus 30 ms jitter, and 20% loss with resends), with no corrections;
  - each fighter's movement is independent of the other;
  - both clip the crate from opposite sides and pass through each other;
  - a stall stops the sprinter on the server, and the client is corrected and back in step;
  - a 1 s hitch is caught up with one correction;
  - a server-side knockdown reaches the client, Space gets it up, and both agree;
  - duplicates, the far future, a 2x-speed client and a packet flood;
  - a disconnect, with the waiting player getting a fresh fighter;
  - a resync, and the opponent's interpolation.
- **Not run anywhere:** the remotes, the client runtime, two robot views, camera and HUD; real-network timing; the server's kinematic fall against the local ragdoll (the ragdoll may come to rest a little away from where the server says the body lies; get-up blends from the ragdoll to the server's stand spot).

## Pass 3 — sword hits and limb damage (branch `claude/pass-03-sword-limb-damage`, from `6e79338`)

**Status. The Founder approved the Pass 3 build in Studio.** The tested implementation is recorded in `4e8d9fe`. Use this approved baseline for Pass 4, the two-player duel.

### Phase 4: fight through player injuries

- **Rules:** `src/shared/PlayerInjury.luau` gives the player its own `Damage` state (the Phase 3 rules, unchanged) and turns breaks into consequences:
  - **Holding arm lost:** `Swing.cancel` plus `Pickups.dropOnFall`, the Pass 2 drop path, so the item drops once and the charge clears. The grip moves to the other hand.
  - **One arm:** quick cuts only (`Swing.setLimits(side, allowCommitted, enabled)`); pickup and throws still work. No arms: no pickup, throw or swing.
  - **Legs:** `Controller.setLegs`.
  - **Head or torso lost:** `Controller.destroy` makes the robot fall, and Space answers "destroyed: press R to reset".
  - **No legs:** `Pickups.chargeCap` = `Tuning.Injury.LightThrowCap` (0.35).
- **Left-hand grip:** `Swing.poseAt` takes `aim.side`. -1 mirrors the whole attack pose: the right axis, the plane normal, and the grip offset across the palm. RobotView draws the side's arm and hand, and the held item uses `getGrip(gripName)`.
- **Legs (`Controller.luau`, `stepInjured`):** with fewer than two legs, the intact `stepOnFeet` gait is not run at all, so it is unchanged. `state.legMissing[i]` marks a foot that never plants, steps or counts as support.
  - **One leg:** the foot stands `HopStance` 0.1 s, then hops `HopTime` 0.3 s.
    - It lands under the hips at landing, `HopSideOffset` 0.25 toward its own side, half the stance's travel ahead, plus `HopBalanceGain` times the capture point.
    - Top speed is `HopSpeed` 6; in the air only `HopAirControl` 0.35 of the steering applies.
    - The torso is the same pendulum on the one footprint (in a hop, its landing relative to the hips at landing). It falls only past `MinFallTilt` when that support cannot bring it back.
    - Get-up keeps the missing leg and stands on the remaining one (`placeOneLegStance`).
  - **No legs:** the pelvis drops to the ground (at twice the crouch rate) and the robot crawls at `CrawlSpeed` 3. The body collides from 0.15 up, so the crate blocks it. There are no falls.
- **View:** `RobotView.setBroken` hides broken regions' parts; the shoulder ball stays as a stump, and a lost torso is not hidden (the robot is down). `Ragdoll.start(..., excluded)` leaves hidden parts, their riders and their joints out of the physics.
- **HUD:** a top-centre line ("LOST: right arm · quick cuts only", or "DESTROYED (Head lost) · press R to reset"). F3 adds a `player` line with the damage, grip, legs, limits and debug selection.
- **Debug control (F3 shown only):** 1-6 select Head, Torso, LeftArm, RightArm, LeftLeg, RightLeg; Z, X and C apply a glance, a clean quick cut and a clean committed cut through `PlayerInjury.apply`.
- **R:** after the existing resets, `PlayerInjury.reset` repairs every component, restores both legs and the right grip, and lifts the limits.
- **Checks:** `tests/spec/injury.spec.luau` (7 specs):
  - holding-arm loss drops once and clears a set power and a drawing swing; the free arm keeps the item;
  - the swapped grip picks up, makes only quick cuts, throws, and has a mirrored pose (grip, tip, wrist, shoulder);
  - no arms, no actions;
  - per leg: standing steady, hopping forward, sideways, back and stopping with no fall, speed capped, at most one contact, the missing foot never moving;
  - a leg lost at five points of a walking stride: the hop carries on;
  - the crawl: speed, low pelvis, capped charge, the crate face blocking it;
  - head and torso loss: down, no get-up, the R notice; R restores everything and the intact sprint with both feet stepping;
  - a one-legged robot that falls gets up on its one leg.
  - Also run in Studio's engine (Edit, temporary module copies, removed): hop 6 studs/s with no fall, crawl 3, head loss destroys, R gives back a 15 studs/s walk on two legs.
- **Known limits:**
  - A leg lost mid-sprint can end in a fall (the hop must shed 25 → 6 studs/s): one of four sampled timings fell offline.
  - Hops have no catch steps or stumble mode.
  - The player's broken parts are hidden, not shed as debris.
  - Ragdoll exclusion and the one-legged look have not been checked in a playtest.

### Phase 3: component damage and break rules

- **Rules (`src/shared/Damage.luau`, `Tuning.Damage`):**
  - Rig-independent: they know only the six region IDs, so Phase 4 can reuse them for the player.
  - Thresholds: head 2, torso 3, arms 3, legs 4. A glance deals 1, a clean quick cut 2, a clean committed cut 3.
  - Damage stops at the threshold. A region breaks once; later hits on it return `ignored = "already broken"`.
  - A head or torso break sets `down`; later hits return `"fight over"` and deal nothing. Arm and leg breaks leave the rest in play.
  - `fromHit(region, result, cut)` returns nil for arena hits. Swing and Strike already stop at the first contact, so one swing damages one region.
- **Wiring (`Main.client.luau`):** damage is applied on the fixed step, once per hit serial. A break calls `Strike.removeRegion`, so the blade passes where the region was. R runs `Damage.reset`, `Strike.restore` and `TargetView.restore`, besides the existing robot, item and swing resets.
- **Feedback:**
  - `TargetView.sync` (every frame): damaged parts scorch toward dark corroded metal with their damage share, and a hit throws sparks at the contact.
  - A break sheds the region's parts as tumbling debris (`DebrisTime` 2.5 s) and hides them; down greys the rest and darkens the visor.
  - A board over the head shows `[##.]` per region. The hit label adds `+2 · 2/3`, `BROKEN` or `TARGET DOWN`, and F3 adds a `damage` line.
- **Checks:** `tests/spec/damage.spec.luau` (8 specs):
  - every threshold boundary, per region and cut;
  - break once, and overflow capped at the threshold;
  - independent left and right; head or torso down;
  - arena hits deal nothing; reset;
  - real-swing Founder scenarios: one clean quick head cut, one clean committed torso cut, two clean quick arm cuts, two clean quick leg cuts, with the opposite side intact and the broken leg leaving the blade test;
  - a guard arm shielding the torso, then the torso being next once the arm breaks.
- **Studio (Edit, read-only smoke):** a temporary `TargetView` copy shed an arm (3 debris parts, originals hidden), faded the debris within 4 s, restored, and was removed.

### Phase 2: blade path and hit regions

- **Practice robot:** `src/shared/PracticeTarget.luau` (pure) builds the standing robot as 15 oriented boxes from `Tuning.Rig`, `ArmChain` and `Legs.solve`. Each box maps to one of six region IDs (`REGION_OF`):
  - `Head`;
  - `Torso` (torso and pelvis);
  - `LeftArm` and `RightArm` (upper arm, forearm and hand);
  - `LeftLeg` and `RightLeg` (thigh, shin and foot).

  `Tuning.Practice` puts it at (0, 0, −2.5), facing the spawn, just past the crate's far face, so a low cut from the near side meets the crate first.
- **Drawing the target:** `src/client/TargetView.luau` draws exactly those boxes as inert parts (no collision, queries or touches; each part has a `ShearForceRegion` attribute) plus a decorative visor, and flashes a hit region. The target is not in the `World`, so movement, the gait and thrown items ignore it. The player can walk through it.
- **Sweep (`src/shared/Strike.luau`, run from `Swing.step` on the fixed step during Active):**
  - The cutting blade (`BladeStart` 0.55 past the grip, to the tip) is sampled every 0.25 studs.
  - Each tick's arc, from the last swept pose to the current one, is split into sub-steps of at most 3° using the same `Swing.poseAt`. Each sample is swept as a 0.1-radius sphere (slab test) against the arena boxes and the target boxes.
  - The earliest contact wins. Ties go to the sample nearer the grip, then to the box listed first.
  - Any contact ends the active window: the blade stops at the contact angle (`recoverFrom`) and recovers from there. A swing resolves at most one contact; a crate, wall or floor contact names no region.
- **Clean or glance:**
  - Edge: the contact sample's motion against the leading edge must be ≥ `CleanEdge` 0.7.
  - Bite: the blade length inside the hit region, `BiteDistance` (0.3 studs) further along the arc, must be ≥ `CleanBite` 0.45. Arms and legs are 0.6 thick.
  - A blade that is already inside a box when its active window starts glances.
- **Aim height:** `Swing.aimPitch` now takes the crosshair ray's first hit in the scene (`Strike.raycast`). Within `AimReach` (6 studs ahead of the fan centre), the cut plane passes through that point; beyond it, the old `StrikeReach` rule applies. `MaxPitchDown` is now 65° (was 45°) so low cuts reach the shins and the crate top.
- **Feedback:** `src/client/StrikeView.luau` draws:
  - the tip's swept path (`Swing.trail`) during the cut, fading through recovery;
  - on each contact, once: a marker at the contact point and a label such as "LEFT ARM · CLEAN" or "BLOCKED · CRATE".

  The region flashes orange for a clean contact and yellow for a glance. F3 adds a `hit` line: cut, result, part, edge, bite and distance along the blade. R clears the cue and the flash.
- **Offline:** `tests/spec/strike.spec.luau` (9 specs):
  - region mapping, and the target clear of the World, the crate and the item spawns;
  - high cuts reach the head and low cuts a leg, from the front and both sides, quick and committed;
  - a guarding arm takes the contact in front of the torso;
  - a tip graze glances (the farthest contact, 7.8 studs out), a contact in range is clean, and the same input repeats exactly;
  - with the crate between, a low cut stops on the crate and a −30° cut goes over it into the target;
  - a cut short of the target has no contact;
  - a blade that starts inside glances, once, and repeated swings count one contact each;
  - the same first contact at 1/30 and 1/240 s steps, and a thin post on the arc is hit where a 40° chord would miss it;
  - the crosshair's hit sets the aim height.
- **Cost:** offline shim, 1.1 ms mean and 3.4 ms worst per active tick; the crosshair raycast is 0.07 ms. Native Roblox vectors are unmeasured.
- **Not run anywhere:** the target and strike views, and how the trail and cues read in both camera modes.
- **Fixes after the first Founder playtest:**
  - **Practice robot under the floor:** the saved place's arena sits higher (floor top Y = 14.4), and the robot was placed at a fixed Y = 0. It now stands on the World's ground at its planar spot (`PracticeTarget.default(world)`; covered by a raised-arena spec).
  - **Two swords:** the place holds two `ShearForceSword` models. During play the server keeps one copy of each item and moves the extras to `ServerStorage.ShearForceDuplicateAssets` with a warning; `PickupView` re-finds an asset whose copy left the Workspace. The saved place still has both until one is deleted.
  - **ModelStreamingMode warning:** `PickupAssets.makeInert` now sets `ModelStreamingMode` only on the server.
- **Crosshair pickup (Founder request):** `Pickups.findTarget` targets an item only when the camera's centre ray enters its bounds grown by `Tuning.Pickups.HoverPadding` (0.2), within `HoverDistance`, with no World box in front of it, and within reach as before. The nearest item along the ray wins. `AimCone` and `TieAngle` are gone. New reasons: "not under the crosshair", "behind <box>", "another item is nearer the crosshair". `pickups.spec` covers the floor beside the rock or blade (no target), the rock's edge, the nearest of two, and the crate in front.
- **Rig matched to the saved `ShearForceRobotR15` (Founder request):**
  - **From the saved rig:** arms (`UpperArmLength` 1.4, `ForeArmLength` 1.3), hand (`HandSize` 0.5 × 0.75 × 0.4), feet 0.31 forward of the ankle (`FootForward`; drawn, ragdoll, `RobotR15.build`, target foot boxes), and the 0.48 higher body (`HipHeight` 4.08, `BodyHeight` 8.2, `Body.CenterHeight` 5.08, `Camera.Height` 5.68).
  - **Legs lengthened and gait retuned (Founder request):** the saved rig's legs stand nearly locked, beyond the simulation's 98% reach. They are now 1.935 per segment (× 1.173), so standing keeps the old 86% knee bend.
    - Scaled by the same factor: `MaxCrouch` 1.29, `MaxStepReach` 3.05, `StepUpMax` 2.29, `StepDownMax` 2.8, `MaxLead` 3.17, `RecoveryReach` 3.17.
    - `KneeOut` 0.15 → 0.25, so the longer thighs keep the knees a leg's width apart.
  - **Fixes and test updates:**
    - `Legs.solve` takes the same 1e-6 reach slack as `Legs.canReach`: a foot exactly at reach counted as unreached.
    - `Swing.MaxPitchDown` 75°, so a low cut still reaches the crate top from its face.
    - The practice target moved to z −3.0, clear of the crate with its longer legs.
  - **Balance footprint:** still centred under the ankle. Shifting it 0.31 forward fails 6 balance and sprint specs.
  - **Specs:**
    - Hands hang 0.79 below the pelvis joint (0.773 on the saved rig).
    - The front low cut is taken from 4 studs, because closer in the long arms hang the target's hand in front of its thigh.
    - The ledge-clip test needs more than half of 18 runs to clip (11 do; the longer stride steps over the crate more often; every clip still falls for the right reason).
    - The stance shove uses `Legs.maxReach()`.

- **State:** `src/shared/Swing.luau` (pure, beside `Pickups`). `Idle → Held → Windup → Active → Recovery → Idle`. The left press chooses the action (`Swing.press`):
  - a throw pending (Charging or Set) → `Pickups.fire`, once; the release does nothing;
  - else the sword held → `Held` (draws back from `GuardAngle`);
  - else nothing (rock or empty hand).

  A release before `HoldThreshold` (0.18 s) is the quick cut; holding past it makes it the committed cut, which holds at full draw until released. The aim (yaw and height) follows the view until `Active` starts, then is locked through recovery. `Swing.powerPress` refuses the right button (`"blocked"`) in every phase but Idle. `Swing.step` runs on the fixed step right after `Pickups.step` and cancels on item loss or off the feet; `Main` also cancels on focus loss, M, a fall (`dropOnFall`) and R (`swing:reset`).
- **Attack pose:** `Swing.poseAt(waist, aim, roll, angle, weight)` is the one blade pose (grip, blade axis, leading edge, tip, hand frame, wrist). The blade fans about `Center` (near the right shoulder) at `GripRadius`, in a plane yawed to the aim, pitched toward the crosshair's height `StrikeReach` studs ahead (`Swing.aimPitch`, clamped) and rolled (quick 12° flat, committed 38° diagonal). `RobotView` draws the sword exactly there and solves the right arm to it (`ArmChain.reachTo`), blending from the carry pose by `weight` (1 throughout Active). Phase 2's hit sweep will use the same function.
- **Tuning (`Tuning.Swing`):** quick: windup 0.10 s after the release, active 0.12, recovery 0.22, arc 85° → −55°. Committed: full draw 0.40 s from the press, active 0.22, recovery 0.42, arc 140° → −65°. Measured on the 120 Hz step: tap press→active 0.167 s, idle at 0.517 s; committed released at 0.30 s → active at 0.400 s, idle at 1.050 s.
- **Input:** `Input` now also reports the left release (`onThrowReleased`). The HUD label names the cut when the sword is held; F3 adds a `swing` line (phase, kind, aim pitch, lock, counts, `ARM SHORT` if the drawn arm ever misses the wrist).
- **Offline:** `tests/spec/swing.spec.luau` has 11 specs:
  - tap and hold timings, and the threshold boundary;
  - throw priority from Charging and Set (thrown once, the release inert);
  - the swing blocking the throw through recovery, and no queued second cut;
  - rock and empty hand;
  - cancels (fall, item loss, reset, focus, cursor) in each of the four phases;
  - aim lock, and aim height high and low;
  - arm reach (farthest wrist 1.89 of 2.10) and no pops (tip ≤ 90 studs/s, wrist ≤ 20 studs/s outside the cut);
  - orthonormal frames, and the edge leading the cut.
- **Not run anywhere:** the client path (input events, arm IK drawing, sword placement, HUD and F3 text) and how the cut reads in both camera modes.

## Pass 2 — sword and rock pickups (branch `claude/pass-02-pickups-throws`, from `c7daa0e`)

**Status. The Founder approved the Pass 2 build in Studio.** The tested implementation is recorded in `8364e7f`. Pass 3 starts with sword swings, followed by hit regions and limb damage. README has the controls, item spawns and tuning paths.

Evidence (latest run of `python tools/check.py`): STATIC tool versions, rojo build, wiring (now including `ThrowView`), stylua, selene and luau-lsp strict all PASS; SCRIPT-RUNTIME offline tests 133/133 PASS (`pickups` 9, `throws` 8, `charge` 11, `interrupts` 5, plus the unchanged Pass 1 movement specs, including the walk-over and sprint-trip crate routes); the whitespace scan FAILS only on the untracked `assets/` Blender files (not part of the build). Nothing here ran in Studio: every client view, the camera, the bindings and the frame cost of the preview are Founder-checked only. Offline, the per-frame launch solve plus preview costs about 3.4 ms on the table-based Vector3 test shim (the solve 0.3 ms); Roblox's native Vector3 should be faster, but that is unmeasured.

**Phase 4 and the camera changes:**
- Fall: every frame the robot is not Upright or Stumble, `Main.client` calls `Pickups.dropOnFall`. It cancels any charge and drops the held item from the hand's pose with the body's velocity (`ItemFlight.dropLaunch`, tumble `Throw.DropSpin`); it flies and settles like a throw but does not count as one.
- Throw input (Founder request, replaces G): `Tuning.Bindings.PowerThrow` (right mouse) and `Throw` (left mouse). `Pickups.throwMode` is `Idle`, `Charging` (right held; charge rises after `Throw.TapTime`) or `Set` (right released; the charge is kept, meter and arc stay). `beginCharge` starts charging, or cancels a Set power ("cancelled"); `holdCharge` sets it; `fire` throws once from Charging or Set and returns to Idle, and does nothing from Idle.
- Aim (Founder request): `ItemFlight.launch` solves the launch so the path passes through the crosshair (`interceptTime`, on the fixed step's own discrete gravity path, allowing for the inherited velocity). In reach, the item's centre aims one `CollisionRadius` off the crosshair's surface point, so it lands on it. Out of reach, it aims through the farthest reachable point along the crosshair ray (from `Throw.MinThrough` studs out), so on screen it still crosses the crosshair. If that point is behind the hand (hugging a wall), the throw goes straight along the ray. `TossLoft` and `ChargedLoft` are gone; `power` returns speed and power fraction.
- Speed-ups that change no result: `World.sweep` skips boxes outside the swept segment's bounds, and `ItemFlight` depenetration skips boxes the sphere cannot touch.
- Cancels: `UserInputService.WindowFocusReleased` and M freeing the cursor call `Pickups.cancelThrow`; the right button off the feet or with the cursor free starts nothing, and the left button does nothing then. A left click after any cancel throws nothing; the next charge starts from zero.
- R (`resetToSpawn`) resets the controller, camera and `Pickups.reset` (both items to their spawn poses, hand empty, no pending throw, same records) from held, charging, flying, dropped or resting. An item below `Throw.KillY` returns to its spawn once (no duplicate), pickable there.
- Camera (Founder request): third person is now over the right shoulder (`Tuning.Camera.ShoulderRight` 3.0, `ShoulderUp` 0.6, `Distance` 14, down from 22) and looks along the aim, so the robot and the held item sit left of the crosshair. Q (`Tuning.Bindings.ViewToggle`) toggles first person from the head (`Tuning.Camera.FirstPerson`: eye offset, wider pitch for lobs, FOV 78), turning with the mouse directly; the head and visor are hidden locally (`RobotView.setHeadHidden`). First person applies only on the feet; while down the shoulder view is used. The arc and aim always use the current camera, so they follow the view in both modes.
- HUD (`ThrowView`): the reticle is now a crosshair in both views, with a label under it naming the held item and the G action.
- Teardown: `cleanup` disconnects the focus connection and destroys input, pickup view, throw view (dots, disc, HUD), debug view and robot view (which shows the head again), then releases the camera.
- Offline: `tests/spec/interrupts.spec.luau` (5 specs: a fall mid-charge with a real Controller knockdown, drop momentum by the crate, cancel then re-press, reset from four states, out-of-arena returns for a throw and a drop).

Pass 2 Studio regression checklist (about 8 min): see the Phase 4 report; in short, fall while charging, M and alt-tab while charging, R from held, charging and flying, a throw over the wall, Q in and out while charging, and WASD, Shift, Space, R, F3, M plus the walk-over and sprint-trip crate routes unchanged.

Phase 1 notes (spawn, target and carry; approved):
- State: `src/shared/Pickups.luau` (pure; `Grounded` or `Held`, one item in the right hand, camera-centre targeting, reach, occlusion, reset). Assets: `src/shared/PickupAssets.luau` (find and validate `Workspace.ShearForceSword` (Model) and `Workspace.ShearForceRock` (MeshPart), make them inert, build pose CFrames). View: `src/client/PickupView.luau` (pivots, Highlight, "E Pick up" hint). Wiring: `Main.client` and `Input` (E = `Tuning.Bindings.PickUp`). Server: `Arena.server` anchors the assets and parks them at their spawns, leaves them out of the overlap hiding, and sets `ReplicationFocus` to the arena floor because streaming is on and the rock cannot be Persistent.
- Tuning: `Tuning.Pickups` holds reach, aim cone, ties, and, per item, the recorded bounds, spawn, rest axes, aim segment, throw collision extents (Phase 2), grip point and hold axes. Spawns: sword (-3.8, -3.5), rock (3.6, -1.8), both beyond the crate's ends on its far side.
- Offline: `tests/spec/pickups.spec.luau` (9 specs).

Phase 3 notes (charge, aim and trajectory preview; approved):
- G: a release within `Throw.TapTime` (0.15 s) is the quick toss. Holding longer charges on the fixed step (`Pickups.throwHeld`, `charge`, `charging`). The charge rises evenly over the item's `ChargeTime` and clamps at 1 (`ItemFlight.chargeOf`). `ItemFlight.power` maps it to speed (`TossSpeed` to `MaxSpeed`, shaped by `ChargeCurve`) and loft (`TossLoft` to `ChargedLoft`). Sword: 30→62 studs/s over 1.0 s, curve 1.4. Rock: 36→80 over 0.8 s, curve 1.0. `Pickups.cancelThrow` drops a pending throw; Phase 4 wired it to falls, focus loss and M.
- `ItemFlight.launch` now takes the charge; `Main.client`'s `heldLaunch` builds both the throw and the preview from the hand's pose, the camera centre and the controller's velocity.
- Preview: `ItemFlight.predict` runs the same `start` and `step` on a scratch body at the fixed step, stopping at the first contact `step` reports (a swept hit or a push out) or after `Preview.MaxTime`. The arc's last point is that contact.
- `src/client/ThrowView.luau`: the centre reticle, a charge meter (cap mark, "MAX" at the cap), up to `Preview.MaxDots` reused neon dots spaced `DotSpacing` apart, and an impact disc. Dots and the disc live under the local camera.
- Offline: `tests/spec/charge.spec.luau` (7 specs).

Phase 2 notes (quick toss, contact and retrieval; approved):
- G (`Tuning.Bindings.Throw`): pressing arms a throw only while holding, and releasing throws once (`Pickups.pressThrow` and `releaseThrow`). Throws happen only on the feet.
- `src/shared/ItemFlight.luau` (pure) has the one launch calculation, `ItemFlight.launch`, which the Phase 3 preview will reuse. The aim point is the camera centre ray's first World hit beyond the hand, or the open-sky point at `Throw.AimDistance`. The throw goes from the held pose toward that point at `TossSpeed`, lifted by `TossLoft`, plus `Throw.InheritVelocity` of the robot's planar velocity, spinning end over end at `Spin`.
- The same file holds the one flight pipeline for both items: gravity `Throw.Gravity`, then collide-and-slide of the collision capsule's sample spheres against the World. Impacts are judged at the contact point (spin counts), with `Restitution`, `Friction` and `SpinKeep`; any overlap is pushed out. On the ground an item slides to a stop (`GroundDrag`) and a long item lies flat. It settles after `SettleTime` below `SettleSpeed` at its `RestHeight`. Below `KillY`, or past `MaxFlightTime` with no ground, it returns to spawn.
- `Pickups` stays the only owner of item state (`Grounded`, `Held`, `InFlight`). It is stepped right after the Controller in the same fixed step (`Main.client`). F3 shows each item's flight time and last impact.
- Offline: `tests/spec/throws.spec.luau` (8 specs).


## 1. Repository and workflow

- Origin is `https://github.com/kasotoru/Shear-Force.git`. The original baseline was `main` at `f76df4a` with a title-only README. Pass 1 branch `claude/pass-01-movement` starts from `origin/codex/pass-01-handoff` at `17306be` (bootstrap docs), because the docs had not yet landed on `main`.
- This is a separate Roblox project. Keep its sources and place in the Shear-Force workflow. Nothing here depends on TFM or Chassis Theory; the sibling `Game Dev` checkout was only read for its rokit pins and StyLua style.
- Edit on disk and keep Rojo on **34872**. **Do not use the Roblox Studio GUI, click Play, Run, or Start Server, or run a Studio playtest.** If a Studio-only change is needed, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps. Pass 1 needs none.
- Rojo layout: `src/shared` → `ReplicatedStorage.ShearForce` (tuning and the pure movement simulation), `src/server` → `ServerScriptService.ShearForce` (arena), `src/client` → `StarterPlayer.StarterPlayerScripts.ShearForceClient` (input, camera, robot view, debug). `default.project.json` also sets `Players.CharacterAutoLoads = false` and `StarterPlayer.EnableMouseLockOption = false` so the default character and Shift-lock do not compete with the robot.

## 2. Current task

**Pass 1 is the Founder-tested movement baseline for Pass 2.** The Founder confirmed the revised movement felt much better and requested this snapshot as the Pass 2 starting point. The graybox includes responsive steering and braking, procedural foot contacts, the low crate, and event-driven stumble, fall, and recovery. The focused Founder checks below remain available for cases beyond the movement playtest. Pass 2 begins with sword and rock pickup and carry.

### Setup

```powershell
rokit install
python tools/check.py
rojo serve default.project.json --port 34872
```

Then connect the Rojo plugin in the Shear-Force place and play solo.

### Controls

WASD camera-relative movement · mouse aims, the robot always turns to face the aim (idle or moving) and the camera is hooked behind the robot (cursor locked; **M** frees it) · **Left Shift** sprint · **Space** get up when down · **R** reset to spawn · **F3** debug display · Pass 2: **E** pick up, **right mouse** hold and release to set throw power (again to cancel), **left mouse** throw, **Q** first person; the shoulder camera sits right of the robot. Bindings are `Tuning.Bindings`.

### How it works

- **One movement owner.** `Controller` (shared, pure Luau and Vector3) owns velocity, facing, lean, both feet, and the mode: `Upright`, `Stumble`, `Fallen`, or `GettingUp`. The client steps it through `FixedStep` at 120 Hz whatever the frame rate, then poses the robot and camera.
- **Velocity.** `Locomotion` moves planar velocity toward the camera-relative intent with time-based acceleration (30) and braking (45). Speeding up along the travel direction is free. Turning, braking, and reversing must be held by **grip**, which falls from 60 at rest to 12 at sprint and scales with support (single support 0.8, no reachable support 0.4). Releasing input, or asking for less speed in the same direction, is a controlled stop that never adds lean.
- **Lean.** Demand beyond grip becomes lean in the direction momentum carries the body. Lean also comes from trips, body impacts, and missing support. While upright it decays. A stumble starts at 0.70 lean at walk speed and 0.50 at sprint speed (the threshold blends from walk speed 9 to 15 studs/s; a sprinter slips more easily); at 1.3 the robot falls.
- **Feet.** `Footing` keeps each foot `Planted`, `Stepping`, or `Recovering`. Landings come from the hip projected to landing time plus a lead, and are validated against the `World`: flat ground under the whole foot, step-up of 1.3 or less, step-down of 1.6 or less, and within reach (2.3). The swing arc is planned at lift-off from the ground profile under the path. A foot can only lift `LiftRate × swing time`, so a short sprint swing cannot clear the crate the way a walking swing can. Swinging feet are retargeted toward the moving body each tick, and each tick's swing segment is swept against the arena. A hit on a face below its top edge **catches** the foot. Above 11 studs/s that is a **trip**; below it, a scuff.
- **Stumble.** A stumble is not a timer or a rule about input. Lean is how far the body has tipped past its feet. At the stumble threshold (1.1 walking, 0.7 sprinting, blended between 9 and 11 studs/s) or more the legs must catch it, the torso pitches toward the lean, and the arms flail. A leaning body tips faster the further it leans (1.2/s), like an inverted pendulum. Each catch step (0.18 s) aims at where the fall will have carried the body when the foot lands, `lean × RecoveryReach / fall limit` studs ahead (2.6 studs of reach at the fall limit), and removes the share of the fall it actually covers. A foot that lands short leaves lean behind and the next catch step follows. The stumble ends when lean is under 0.15 and no foot is in the air. The robot falls when the lean outgrows leg reach (the fall limit: 1.7 walking, 1.8 sprinting, blended the same way and latched when the stumble starts, so slowing down mid-stumble does not move it), when no catch foothold exists, when its legs are overworked (below), or, as a backstop only, after 2.5 s. There is no fixed number of catch steps and no condition on input. **Leg strain** stops stumbling going on forever: every unit of lean a catch removes adds one strain, strained legs catch less (down to 60% at the limit), and strain eases off at 0.35/s only while the robot stands upright and steady. At 1.95 strain the next stumble ends in a fall ("legs overworked"). One cut or trip costs about 0.4 to 0.9, so single stumbles and walk-outs are unaffected, but sustained overcommitting falls within a few seconds. Input matters only through physics: asking for more than the grip can hold adds lean, so a careful player who keeps to the direction of travel (or steers with the fall) at a lower speed adds none and **can walk out of a stumble without stopping**. An overcommitting player adds lean faster than the catch steps remove it, and the robot tips over.
- **Fall as a ragdoll.** When the robot falls, `RobotView` turns the presentation parts into a physics ragdoll (`src/client/Ragdoll.luau`): the parts are snapped to the pose the robot was just in (so the fall continues the stumble), joined by constraints, unanchored, and launched with the robot's momentum plus a tipping spin about its feet. The ragdoll collides with the arena (floor, crate, walls), so it can land across the crate. Joints: spine, neck, two shoulders, two elbows (hinges that bend one way), two hips, two knees, two ankles; neighbouring parts do not collide. The Controller hands the knockdown over: `attachRagdoll` stops its kinematic knockdown, and each frame the view feeds `feedRagdoll(pelvis position, fastest part speed)`. The Controller follows the pelvis (camera and stand-up spot) and calls the robot down once the fastest of pelvis, torso, and head stays under 1 stud/s for 0.5 s (6 s backstop). The kinematic knockdown (Tuning.Fall, with the continuous-pose handling) remains as the fallback when `Tuning.Ragdoll.Enabled` is false, building the ragdoll fails, or the offline tests run.
- **Get-up.** Space after 0.8 s searches for a stand spot: flat ground under both feet, the leg volume clear (so never inside the crate), and the body cylinder clear, trying rings at 1, 2, and 3 studs when the spot under the body is blocked. The ragdoll is frozen where it lies and blended to a standing pose over 0.6 s while the body moves to the stand spot, then the controller ends in a fresh stance: velocity, lean, swing targets, and stumble state are cleared.
- **Reset (R).** Rebuilds the state at the spawn pad facing down the lane, clears the fixed-step accumulator, and snaps the camera behind. Counters persist for review.
- **No duplicates.** `Main` binds one render step and tears everything down on `script.Destroying`, for example after a Rojo live sync. Each view module removes leftovers by name on start. Reset reuses the same controller and connections.
- **Aim and camera.** The mouse sets an aim direction. The robot always turns toward it (idle or moving, through the turning spring below), so it can never face away from the camera, and WASD is relative to the aim. The camera sits behind the robot's actual facing while it is Upright or Stumble, and eases to the aim while it is down. `Input.aim` is optional (specs that omit it face their travel direction). Pending Founder verification: camera feel at sprint (the camera lags a fast flick by the robot's turn rate) and walking sideways or backward with a fixed facing.
- **Legs do not cross.** Each foot's desired landing is kept at least `Footing.MinSideOffset` (0.45) on its own side of the body's centreline, in the facing frame, so sideways and diagonal movement (the facing follows the aim) does not swap the feet. Spec: feet land on their own side moving sideways and diagonally, walking and sprinting.
- **Change of direction 30% easier.** `TurnAuthority`/`TurnSpeedKeep` (walk 2.0/0.2, sprint 1.0/0.3) are 1.3x (2.6/0.26 and 1.3/0.39): the body redirects faster and loses less speed. Grip and the lean cost of a turn are unchanged, so the stumble thresholds still mean the same thing.
- **Faster recovery when slow.** Catch steps last `RecoveryStepTime` (0.18 s) at sprint speed and shorten linearly to `RecoveryStepTimeStill` (0.10 s) at standstill.
- **Sprint FOV.** The camera field of view is 70 and widens by up to 5 degrees with speed (walk to sprint), through a critically damped spring (`Camera.FovSharpness`), so it accelerates smoothly in and out. Not run in Studio.
- **Turning.** Facing is a spring, not a constant rate (`Locomotion.turnSpring`): the turn speed builds up at `FacingTurnAccel` (60 rad/s² walking, 26 sprinting), is capped by the old turn rates, eases out as the angle closes (`FacingTurnStiffness`), never overshoots, and coasts to a stop when input is released (halved while stumbling). The view banks the body into the turn (more at speed), twists the torso toward it and leads with the head. These are visual only and fade out when the robot falls. Velocity itself still ramps linearly; only the facing and the body language changed.
- **Momentum.** The body carries less momentum than before: acceleration 42 and braking 65 (were 30 and 45), grip scaled by 1.4 (and `LeanPerExcess` by 1/1.4, so the balance cost of a turn is unchanged), and `Movement.TurnAuthority` lets the feet redirect the body harder than they can hold it (2.0 times grip walking, 1.0 at full sprint, blended by speed; only the part grip could hold counts as lean). A turn that does not ask for a lower speed brakes along the old direction at only `TurnSpeedKeep` of the usual rate (0.2 walking, 0.3 sprinting). So a walking turn is quick and light, while a sprint turn is heavy again: a 90° sprint turn keeps about 17 studs/s and points within 20° after about 1.2 s (the original was 14 and 1.22 s; the light version was 18 and 0.67 s), and a 135° sprint cut stumbles twice and falls. Walking 90° turns keep about 8 studs/s and take 0.27 s.
- **Smooth stumble.** `stumbleBlend` eases from 0 to 1 over 0.2 s when a stumble starts and back over 0.5 s when it ends. Grip, control, turning rate, the tipping rate, the crouch and the arm flail all follow it, so nothing switches on at the threshold.
- **Legs never stretch.** Superseded by Phase 3 (the shared stance frame): the simulation keeps every planted foot in reach of the hips the view draws, and the ankle is pulled in only for a foot in the air.
- **Presentation.** Every limb is an anchored (until a fall turns it into a ragdoll), non-colliding, non-queryable part posed with `BulkMoveTo`, and legs use two-bone IK to the simulated contacts. Collision is the logical body cylinder (radius 1.0, starting 1.2 above the support height), drawn as a translucent red cylinder when debug is on.

### Pass 1 follow-up: articulation and physical balance (Phases 1-4, branch `claude/pass-01-articulation-balance`)

This section supersedes the older lean, strain and threshold descriptions above wherever they disagree.

**Motion owner per stage.**

| Stage | Owner of body motion |
| --- | --- |
| Upright and Stumble, hips (planar velocity) | `Locomotion` (momentum model), run by `Controller` |
| Upright and Stumble, torso tilt | `TorsoBody` (inverted pendulum on the hips: gravity, compliant upright drive, limited restoring torque), stepped by `Controller` |
| Feet | `Footing` (planted, swing, retarget) planned by `Controller` |
| Camera aim, neck, waist | `Posture` (view only; bounded while unstable; cannot topple a planted robot) |
| Arms | `ArmChain` + `ArmBalance` (view only, driven by tilt) |
| Fallen | the Roblox ragdoll (`Ragdoll`), started with the measured linear and angular velocity (`fall.linearVelocity`, `fall.angularVelocity = UP x tiltRate`) |
| Get-up | the blend in `RobotView`, then a fresh `Controller` stance |

**Physics.** `Controller.stepOnFeet` computes `room`, the studs of planted-foot support along the lean (3D, so feet on the crate count), then `TorsoBody.step`. The drive (`Body.DriveKp/DriveKd`) saturates at `Gravity * room / CenterHeight`, so little support means little restoring torque. Braking and turning the feet cannot hold (`excess`) and a missing support push the torso (`ExcessTorque`, `UnsupportedTip`). `state.lean = tilt / TorsoPitchPerLean` is kept for display and arms only. Recovery no longer touches the hips' speed (Recovery-momentum pass, Phase 1): `CatchBrake`, `CatchBraceBehind`, `stumbleCeiling` and `StumbleControl` are gone, so a catch only changes balance and the next step. Stumble still lowers grip (`StumbleGripFactor`) and a fully released stick coasts (`StumbleCoastDecel`).

**Catch and fall.** Each tick of a stumble `TorsoBody.arrests` simulates `ArrestHorizon` (1 s) with the current support. If it fails, `planCatch` forecasts, per candidate foot, the capture point at landing time (`TorsoBody.capture`), the best reachable landing (`Footing.findLanding`), the time the foot needs (`FootMaxSpeed`, `CatchMinTime`), and whether the swing is obstructed (`Footing.requiredArc`). A foot already in flight is retargeted if it can still plant. The rear foot (relative to travel) swings; the front foot is the support. The fall is inevitable when the support cannot arrest and no catch is viable, and then only once the torso is at least 45 degrees over (`Balance.MinFallTilt`), or at `Body.HardFallTilt`. The reason is `"<cause> -> no catch: <why>"` with `why` one of: no foothold, out of reach (studs short), too late (past `PointOfNoReturn`), swing blocked.

**Tuning paths.** `Tuning.Body` (physics, catch forecast), `Tuning.Balance` (when a stumble starts, trips, kicks, `MinFallTilt`), `Tuning.Footing` (gait, steps), `Tuning.Rig` (leg and arm sizes, `MaxCrouch`), `Tuning.Posture`, `Tuning.Arm`, `Tuning.Movement` (walk 15, sprint 25, sprint floor 8, `Momentum` 0.5, `ReleaseDecel`).

**F3 diagnostics.** Torso tilt and rate, support room and planted count, grip, arrested, catch viable, distance needed, time, inevitable, and the failed-catch reason. Markers: the capture point and the best reachable landing.

**Legs and torso lead.** The legs are 1.65 + 1.65 and the pelvis crouches (`Legs`) so the legs reach the feet instead of dragging them. A planted foot keeps its yaw (`foot.facing`) until it lifts; a foot steps when its yaw error passes `YawTolerance`. Feet are drawn exactly where the simulation puts them (no smoothing). `Footing.RunLean` and `PushOffLean` pitch the torso along travel, so the torso leads and the feet follow.

**Evidence (2026-12-22).** `python tools/check.py`: 7 of 8 pass (tool versions, rojo build, rojo sourcemap wiring, stylua, selene, luau-lsp strict, offline tests: 74 specs). The eighth, the whitespace scan, fails only on the untracked `assets/sword-pickup/` files, which are not part of this work. SCRIPT-RUNTIME scenarios (60 fps): sprint straight is stable; a 90 degree sprint cut stumbles and is caught (speed never under 10); a trip over the crate at sprint recovers when the player keeps running and falls when they cut away; running off a ledge falls within `MaxStepReach + 2.5` of the edge; repeated 0.4 s reversals stumble and are caught (they no longer fall: with half the momentum the catch steps hold); the same tip is caught on open floor and falls where no floor exists ahead (`balance.spec`); reset clears tilt, tilt rate and the balance info. **Not run anywhere:** client scripts (`RobotView`, `Ragdoll`, `CameraRig`, `DebugView`), the ragdoll handoff with real physics, and every question of feel.

**Remaining Founder checks (about 12 minutes, F3 on):** sprint straight, then cut and brake on open floor: a visible stumble that is usually saved. Sprint into the crate: a trip and catch steps; keep running to recover, cut away to fall. Sprint with the crate blocking where the recovery step would land and expect an attempted catch, then a continuous fall only when the F3 panel shows no viable catch. Aim the camera downward while standing and while walking: the robot must stay up. Fall beside the crate, Space to get up, R to reset several times. Watch the legs for foot slide and for the torso leading the legs.

### Phase 2: the planted legs determine balance (awaiting Founder approval)

This supersedes the `room`/disk description in **Physics** and **Catch and fall** above.

**Support is the footprint of valid contacts.** One rule decides whether a contact counts, for gait, support, catches, landings and stranding: `contactValid` = planted and `Legs.canReach(baseY, hip, sole)` (planar reach and vertical reach with the crouch). Support is the convex hull of the four footprint corners of every valid contact (`supportHull`, relative to the hips; `TorsoBody.hull`). One planted foot is a full support for a normal stride.
- **Drive (`TorsoBody.stepSupported`)**: centre-of-pressure model. The drive asks for `p = (H/G)(Kp·tilt + Kd·rate)`, gets its projection onto the hull, and the torso feels `-(G/H)p`. The residual is a hip strategy, capped at `HipAuthority × (1 - outside/HipOutTolerance)`. A bunched stance (both feet on one side) therefore holds almost nothing toward the other side.
- **Stride support (`strideSupport`)**: valid planted contacts plus the landing target of an in-flight gait swing whose leg reaches it at landing. A catch swing counts only once it lands.
- **Forecast (`supportForecast`, `TorsoBody.arrestsWith/forecastWith`)**: the planted contacts while the hips move on at their velocity. A swing foot joins only from its landing time, and only if reachable and unobstructed.

**Footwork (`idealLanding`)**: each landing is the hip at landing plus the stride lead (`StanceLead` 0.42) and three adjustments, then `keepOnOwnSide` (no crossing):
- a brace against the requested acceleration (`BraceGain`, `BraceMax`), so turns land outside and braking lands ahead;
- sideways widening with lateral speed (`WidenPerSpeed`, `WidenMax`);
- the torso's capture point (`BalanceGain` 1.0).

Other footwork rules:
- **Backward start:** a backward first step reaches further (`FirstStepLengthBack` 1.5), and the view tips the torso forward when backpedalling or starting backward (`BackpedalLean`, `BackStartLean`).
- **Quick step:** when the hips are asked for at least `QuickStepDemand` (18 studs/s²) sideways and the inside foot is in the air, it comes down within `QuickStepTime` (0.05 s). The outside foot can then brace a stride sooner whichever foot was airborne at the cut. This removed most of the left/right and stride-phase luck.
- **Grip:** scales with footwork (`braceFactor`, 0.55 to 1.25): how far the stride hull reaches past the centre of mass against the push.
- **Speed by direction:** strafing runs at 0.85 and backpedalling at 0.65 of the forward speed.
- **Stranding:** a planted foot the leg will lose within `StrandLookahead` lifts for a replacement step at once, in both modes.

**Stumbling is overload, not luck.**
- A stumble starts only when tilt passes `stumbleTilt(speed)` (0.14 walking, 0.20 sprinting) *and* the forecast with current support cannot bring it back.
- It ends when tilt is under `StumbleExit` (0.11), the rate is low and the planted support holds. The gait runs during a stumble when no catch is in flight, and a catch swing still in the air on exit becomes an ordinary stride, so stumbles no longer hang open at a run.
- `planCatch` evaluates both feet and takes the lowest `tiltAtLanding + time × CatchTimeWeight`.
- While stumbling at speed the hips drift under the sideways fall, keeping their speed (`FallDrift*`).
- **Walls:** the part of the input into a wall or crate side touched in the last 0.15 s (up to two normals, so corners work) is not asked of the feet. Running into a wall, or pinned in a corner, slides or stands instead of reading as a turn beyond grip. The impact kick above `WallImpactSpeed` is unchanged.

**Tuning changed:**
- `Balance`: `StumbleTilt` 0.14, `StumbleTiltSprint` 0.20, `StumbleExit` 0.11, `StumbleGripFactor` 0.85, `RecoveryReach` 2.7.
- `Body`: `ExcessTorque` 0.3, `FootMaxSpeed` 48, and new `HipAuthority`, `HipOutTolerance`, `FallDrift*`, `CatchTimeWeight`.
- `Movement`: `GripAtSprint` 40, plus `StrafeSpeedScale`, `BackpedalSpeedScale`, `GripBrace*`.
- `Footing`: `StanceLead` 0.42, plus the placement, quick-step and stranding keys listed above.

**Evidence (2026-12-22).**
- `python tools/check.py`: 7 of 8 pass, including offline tests at 79 specs. The whitespace scan fails only on the untracked `assets/` files.
- New `tests/spec/footwork.spec.luau` covers:
  - walking cuts (±45 to 180°), 0.25 s zigzags and 0.25 s reversals never stumble;
  - sprint cuts, each tried at six stride phases per side: 60° never stumbles, 90° stumbles 1 of 6 per side, 135° 4 of 6 per side, none fall, all settle, and left matches right;
  - strafing, cuts and backpedal starts never leave both planted feet on one side of the hips;
  - running into a wall and into a corner stays upright.

Open-floor battery at sprint:

| Manoeuvre | Result |
| --- | --- |
| 45° and 90° cuts | Lean, peak tilt 0.09 and 0.18 |
| 135° cut | Short stumble (4 catches) |
| 180° | Braking stop |
| 0.5 s and 0.25 s zigzags | Upright |
| 0.4 s reversals | Absorbed |
| 0.25 s reversal spam | Stumbles |
| Crate trip followed by a hard cut away | Still falls |

**Studio playtest (run by Claude through Studio MCP, keyboard only).** No script errors. Seen working:
- a wide stance, feet on their own sides, while sprinting diagonally;
- pinned upright in a corner with sprint held;
- a backward-diagonal sprint followed by a hard opposite strafe, with no stumble;
- a crate trip caught.

Two falls seen before their fixes: backing into the wall, and the corner. Both are now covered by specs.

**Not done here:** jumping and crouching are not implemented in this pass.

**Founder Studio check (6 min, pending):** F3 on. Sharp left and right cuts at jog and at sprint, then 135° and reversal cuts at sprint (expect a short stumble and no fall). Sprint with the crate blocking the catch landing (expect a trip, catches, or a continuous fall only when F3 shows no viable catch). Strafe and backpedal, watching for a wide stance, no crossing, and the forward torso tip on the first backward step. Run into a wall and a corner.

### Phase 3: one stance frame for the simulation and the view (awaiting Founder approval)

**Shared frame (`Legs.luau`).** The simulation and `RobotView` take their leg geometry from the same functions:
- **Hips:** `Legs.hipAnchor` (planar) and `Legs.hipJoint`/`Legs.hipY` (3D, at the crouch) give the hip joints. `Footing.hipAnchor` is now an alias.
- **Crouch:** `state.crouch` is computed by the `Controller` each tick (`Legs.neededCrouch`). It drops at once to whatever the legs need for the feet where they are, and rises back at `Rig.CrouchRiseSharpness`. The view draws this crouch plus `Rig.StumbleCrouch × stumbleBlend`, which only brings the hips closer to the feet. The view's own smoothed crouch is gone.
- **Leg pose:** `Legs.solve` is the one two-bone solution. The knee bends forward (body and foot facing blended) and `Rig.KneeOut` toward its own side. The leg never folds under `Rig.MinLegFold` (0.38 of its length). An ankle out of reach is pulled in and reported (`reached = false`).
- **Pelvis and torso:** the pelvis is drawn level, turning with the facing, so its hip joints are exactly `Legs.hipJoint`. The torso tilt (the simulation's pendulum on the hips) and the bank pivot at the waist.

**Reach is decided by the simulation, not faked in the view.**
- `Legs.canReach` from the same hips at most `MaxCrouch` is the contact rule (Phase 2).
- A planted foot the leg will lose within `StrandLookahead` lifts for a replacement step.
- **New:** a planted foot the body has turned over, so it sits more than `Footing.CrossTolerance` (0.05) past the centreline, steps back out as soon as the other foot is a valid contact.
- The view's clamp is only a guard for a foot in the air.

**Evidence (2026-12-22).**
- `python tools/check.py`: 7 of 8 pass, including offline tests at 82 specs. The whitespace scan fails only on the untracked `assets/` files.
- New `tests/spec/stance.spec.luau` audits 8,066 ticks as the view would pose them: walking and sprint cuts both ways, strafes, backpedal starts and diagonals, and the arena crate. Results:
  - no planted foot unreached;
  - one swing foot pulled in mid-air, once;
  - knees never closer than 0.76 studs apart, so never touching or crossing (legs are 0.6 thick);
  - no knee past the other leg's hip;
  - knees never bend backward;
  - tightest fold 0.40 of leg length;
  - planted-foot slide 0;
  - crouch within `MaxCrouch`.
- The view's hip joints equal the simulation's anchors at the shared crouch.
- Shoving the hips 3 studs away from either foot makes that foot stop counting and lift for a replacement step, without being dragged.

**Studio playtest (Claude, keyboard only):** no script errors. Seen working:
- a strafe with the legs apart and knees bowed slightly outward;
- a sprint cut with knees forward and no crossing, the torso tilting over a level pelvis;
- a backpedal start.

The standing knee splay was reduced to `KneeOut` 0.15 after it looked bow-legged.

**Founder Studio check (8 min, pending):** F3 on.
1. Stand, walk, then strafe left and right. Look for level hips, knees bending forward and slightly out, and no knee crossing.
2. Sprint cuts both ways and a backpedal start. The torso should tilt from the waist, and planted feet should not slide.
3. Walk onto the crate top and sprint into the crate. Look for deep but unbroken knee bends and catches landing within reach.
4. Fast mouse turns while walking: a foot the turn carries across should step back out.
5. Fall, get up, and reset with R. Look for a clean stance.

### Responsive movement follow-up, Phase 1: steering, braking and reversals (approved)

Prompt: `docs/milestones/PASS-01/RESPONSIVE-MOVEMENT-PROMPT.md`. This section supersedes the older **Velocity**, **Momentum**, grip, sprint floor and roll-out descriptions above.

- **One response (`Locomotion.step(velocity, desired, dt, control)`).** Speed moves toward the request at `Acceleration` (60) and brakes at `Braking + BrakingPerSpeed x speed` (40 + 3.05 v). The heading rotates at the lateral acceleration `Steering` (130 at walk and below, `SteeringSprint` 85 at sprint). A cut sharper than `KeepAngle` (30°) asks for less speed while it comes round, down to `TurnSpeedKeep` (0.35) at `ReverseAngle` (150°). At 150° or more the robot brakes straight through zero and pushes off (`PivotSpeed` 1.5). Releasing input uses the same braking: no roll-out.
- **Removed:** grip and `excess`, `Momentum`, `TurnAuthority*`, `GripBrace*` and `braceFactor`, single-support grip, the release roll-out (`ReleaseDecel*`), the sprint speed floor (`MinSprintSpeed`, `sprintEngaged`), the stumble coast (`StumbleCoastDecel`), and `Body.ExcessTorque`. Steering demand no longer touches the torso. `control` is `state.support` (1, or `UnsupportedControl` 0.4 with nothing in reach) times `Balance.StumbleControl` (0.85) blended by the stumble. F3 shows it as "control".
- **No steering away from input:** `FallDrift` runs only while the mode is `Stumble`, not during the blend out.
- **Camera turns:** the strafe and backpedal speed scale is judged against the aim (the input's frame), not the lagging facing.
- **Routes to a stumble that remain:** a crate trip (swing foot caught at speed), body impact above `WallImpactSpeed`, no planted foot in reach, and no foothold ahead. Falls on clear ground now need loss of ground. A crate trip followed by a hard cut away is caught, where it used to fall. Phase 3 adds blocked-catch and hard-collision falls. Specs that need a fall at a chosen spot use `Drive.knockOver` and `Drive.runToFall` (test-only stand-ins for a hard hit).

**Measured (SCRIPT-RUNTIME, `tests/spec/steering.spec.luau`, 60 fps, open floor; times until planar speed < 0.25):**

| Probe | Before (audit) | Now |
| --- | --- | --- |
| Release from walk | 0.72 s, 4.6 studs | 0.242 s, 1.44 studs |
| Release from sprint | 0.98 s, 9.8 studs | 0.342 s, 3.26 studs |
| Walk 90° / 135° / 180° cut, on the new heading (10°) | | 0.133 / 0.175 / 0.250 s, no stumble |
| Sprint 90° / 135° / 180° cut | 90° and 135° could stumble | 0.267 / 0.300 / 0.350 s, slowest 16.7 / 12.1 / 0 studs/s, no stumble |
| Reversal through zero, walk / sprint | | 0.242 / 0.342 s, 80% backpedal speed at 0.375 / 0.558 s |
| Camera flick ±90° and 180°, W + Shift held | | on the new heading in 0.33 to 0.35 s, back at 25 studs/s, no stumble |
| Sprint strafe and backpedal alternation, reversal spam every 0.25 s | stumbled | no stumble |

Specs updated because they required the old behaviour: long roll-out and grip excess (`units`), the sprint floor and momentum halving (`gait`), clear-floor sprint-cut and reversal-spam stumbles (`scenarios`, `footwork`), and falls reached by cutting after a crate trip (`ragdoll`, `scenarios`, `gait`). `python tools/check.py`: 7 of 8 pass, offline tests 88 of 88. The whitespace scan fails only on the untracked `assets/`.

**Founder Studio check (5 min, pending):** walk and sprint on clear floor and release beside a landmark. Repeat with a 90° turn and a full reversal. Hold W and Shift while turning the camera quickly. The robot should stop where you intended, change direction promptly, and steer without a wobble taking over. Note that cuts no longer tip the torso (only the view's run lean shows), and a crate trip followed by a cut away is now caught.

### Responsive movement follow-up, Phase 2: smooth procedural gait (approved)

- **Stable landings.** An ordinary swing keeps its landing. It moves only when the landing becomes invalid (beyond the comfortable reach `Footing.ComfortCrouch` 0.35, or crossing the centreline) or the ideal moves more than `RetargetMaterial` (1.0 stud). The move uses `Footing.redirect`, which keeps the swing's timing and arc and re-solves its start so the foot does not jump. It is not allowed past `RetargetLimit` (0.7 of the swing, or 0.85 when reach is at stake). A swing changes surface (for example from the crate top to the floor) only if it cannot reach the old one, and then `Footing.replanArc` replans the arc.
- **Quick step removed.** `QuickStepDemand` and `QuickStepTime` are gone, so no ordinary swing is shorter than `MinStepTime` (0.1 s). Emergency correction stays in `planCatch`.
- **Landings follow the body's actual motion.** `predictedHip` uses velocity, acceleration and the turn (`predictedFacing`). `ordinaryLanding` tries, in order: a landing within comfortable reach, then `MaxStepReach`, then a step under the current hip. Each falls back to a shorter step (`LandingQuery.shorten`).
- **Replant earlier.**
  - A planted foot the leg will soon need more than the comfortable crouch for steps now (`ReplantLookahead` 0.06 s).
  - A planted foot that would need the hips to drop faster than the stance frame can smoothly lower them lifts at once, even with the other foot in the air.
- **Pelvis height (`nextCrouch`).** The crouch is planned just in time from the planted and landing feet, and drops at most `Rig.CrouchDropRate` (3 studs/s). It rises at `CrouchRiseSharpness` (8). Stepping down, the body lowers with the swing instead of crouching to reach the lower foot. The instant guard (drop to whatever keeps a planted foot reached) stays as a safety net, and none of the stride probes reach it.

**Measured (SCRIPT-RUNTIME, `tests/spec/stride.spec.luau`, 60 fps):**

| Probe | Before | Now |
| --- | --- | --- |
| Hip drop rate | up to 40 studs/s | 3.0 studs/s in every probe |
| Deepest crouch: starts/stops, cuts, figure eights, crate | 0.67 (sideways sprint start), 0.85 (cut), 0.74 (crate) | 0.33, 0.54, 0.48, 0.72 |
| Shortest ordinary swing | 0.05 s (quick step) | 0.10 s |
| Landing moves on the walking figure eight | up to 137 ticks, up to 2.1 studs | 14 ticks, up to 1.13 studs |
| Planted-foot slip, repeated steps, first lift | 0, 0, 0.033 s | unchanged |

`stance` audit: no planted foot left unreached, swing pull-ins reduced from 141 to 58 ticks, closest knee gap 0.62 studs. `scenarios` now expects at least one crate trip where it expected exactly one: cutting left catches the other foot on the crate face too.

**Founder Studio check (7 min, pending):**
1. Run a figure eight around the crate at a walk and at a sprint.
2. Stop beside the crate, restart sideways, then reverse.
3. Walk across the top of the crate.

Expect alternating feet that stay put while planted, swings that land where they were aimed, and hips that lower and rise smoothly with no sudden dip in cuts or on the crate.

### Responsive movement follow-up, Phase 3: stumbles only for readable physical events (awaiting Founder approval)

This section supersedes the older stumble-entry descriptions above ("A stumble starts when the torso is tipped...", `demandReason`).

- **Events.** `state.disruption` (`{time, kind, detail}`) records the last event that disrupted support. `kind` is one of:
  - `trip`: a swing foot caught at `TripMinSpeed` (17) or above. It always stumbles at once.
  - `collision`: the body hits a box at `WallImpactSpeed` (12) or above, naming the box (`World.pushOut` now also returns the box it touched). From `HardImpactSpeed` (18) it always stumbles.
  - `ground`: no planted foot within reach, or no foothold ahead. A lasting condition is logged once per `EventWindow`.

  A light scuff (a caught foot below trip speed) only kicks the torso a little and logs `scuff`. It never starts a stumble.
- **Stumble entry.** Upright, a tip the support cannot arrest starts a stumble only within `Balance.EventWindow` (0.6 s) of an event. Without an event it is weight that the drive and gait bring back. `UnexplainedStumbleTilt` (0.45 rad) is a safety net, shown on F3 as "torso tipped with no event"; no offline probe reaches it.
- **Recovery.**
  - A stumble lasts at least `StumbleMinTime` (0.3 s). It needs a landed recovery step unless the support holds it for `StumbleMaxStepWait` (0.8 s); the outcome then reads "held by support".
  - There is no catch brake: the held sprint carries on at 25 studs/s.
  - Catch swings now count toward the support hull like ordinary swings (`strideSupport`).
  - A planted foot lifts for a catch only if the landing is at least `Body.CatchRestepMin` (0.6) away. Before this, a just-landed catch foot stuttered through 0.03 s re-steps and never took load. That made a stumble weaker than ordinary stepping, so 19 of 48 frontal sprint clips fell.
  - A failed catch goes into the existing knockdown and ragdoll with the stumble's motion.
- **F3.**
  - `event` shows the disruption and how long ago it happened.
  - `outcome` shows how the catch went: `stepping`, `landed ...`, `held by support`, `blocked: catch foot caught on X`, `no reachable ground: ...` or `too late: ...`.
  - Both survive a get-up. The fall reason ends in the outcome, for example "trip: swing foot caught on Crate edge at 25 studs/s -> no catch: no reachable ground: ...". The counters line adds scuffs.
- **Gait fix found here (Phase 2 regression).** With one foot on the crate top, the Phase 2 early replant for a stretched leg re-lifted the floor foot every step. That caused a long double flight, a stumble with no event and a stumble that never ended (sprint past the crate edge at x = 2.5 to 3).
  - Stretch is now judged on the stride alone: a sole below the body is taken at body height.
  - Stranded feet lift first. A stretched foot never lifts on the same tick as the other.
  - `CrouchPlanShare` is 0.5 (was 0.6). The stride spec now measures rescue dips in studs (`maxDip`, at most 0.02); every probe measures 0.000.

**Measured (SCRIPT-RUNTIME, `tests/spec/events.spec.luau` plus sweeps, 60 fps):**

| Probe | Before | Now |
| --- | --- | --- |
| Clear-floor drills, walk and sprint (cuts, reversal, stop, sideways restart) | no stumble | no stumble, no event |
| Near pass at x = ±4, walk and sprint | | no contact, no stumble |
| Walking into the crate face | scuff | scuff, no stumble |
| Frontal sprint clip, 48 stride phases and offsets | 19 to 21 fell; others 0.01 to 0.6 s | every clip stumbles; 0.30 s with a landed catch, at 25 studs/s; no fall |
| Sprint at the crate from 12 headings and 5 offsets (240 runs, 200 clips) | | no fall |
| Sprint past the crate edge (x = 2.5, 3) | stumble with no event that never ended | clean |
| Sprint into the north wall / walk into it | trip on the wall foot | collision stumble, recovers / no stumble |
| Clip at a ledge (floor ends past the crate) | | 17 of 17 fall: "no reachable ground", keeping their speed |
| Walk off a 3-stud platform edge | | falls: "no foothold ahead (drop too deep) -> no catch: no reachable ground" |
| Knocked toward a wall | | F3 shows "blocked: catch foot caught on Wall", then falls |

Phase 1 and 2 probes are unchanged: `steering` and `stride` pass. The specs that sprinted for 3 s now stop short of the north wall, because a sprint into it is now a hard collision: the crate near pass, stumble-end independence, and recovery after a trip. `python tools/check.py`: 7 of 8 pass, offline tests 100 of 100. The whitespace scan fails only on the untracked `assets/`.

**Founder Studio check (10 min, pending).** The arena has no edge to run off. For the missing-ground part, add a temporary platform beside the lane with this Edit-mode Command Bar snippet. It is not saved in the repo; delete it afterwards.

```lua
local arena = assert(workspace:FindFirstChild("ShearForceArena"), "ShearForceArena missing") for _, s in ipairs({ { "TestStep1", Vector3.new(6, 1, 3), Vector3.new(20, 0.5, 8) }, { "TestStep2", Vector3.new(6, 2, 3), Vector3.new(20, 1, 5) }, { "TestLedge", Vector3.new(6, 3, 9), Vector3.new(20, 1.5, -1) } }) do local old = arena:FindFirstChild(s[1]) if old then old:Destroy() end local p = Instance.new("Part") p.Name, p.Anchored, p.Size, p.Position = s[1], true, s[2], s[3] p.Color, p.Material = Color3.fromRGB(176, 128, 72), Enum.Material.WoodPlanks p:SetAttribute("ShearForceKind", "crate") p.Parent = arena end
```

1. In Edit mode, paste the snippet into the Command Bar and press Enter.
2. Play and run the check:
   - Figure eight, stop and reversal on clear floor.
   - Sprint past the crate cleanly, then clip its face at speed.
   - Walk up the steps at x = 20 and off the far edge of the platform.
   - Press Space to get up, then R to reset.
3. Stop, then delete TestStep1, TestStep2 and TestLedge from ShearForceArena (or undo) before saving.

**Expected:**
- A near pass feels normal.
- A clip gives a short, readable stumble with a recovery step, and the run carries on.
- Running off the platform edge falls into the ragdoll.
- F3 names the event (trip, collision or ground) and the outcome (landed, held by support, blocked or no reachable ground).
- Sprinting into an arena wall is now a short collision stumble.

### Test scene

The floor is 80 × 80 with its top at Y = 0, inside 4-stud walls. The spawn pad is at (0, 0, 30), facing −Z down a marked 6-stud lane. The **crate** sits at the origin: 5 wide (X) × 1 tall × 2.5 deep (Z), top at Y = 1.0, near face at Z = +1.25. There is open floor on every side for turns. **The arena and the robot live in the place.** The Workspace holds the model `ShearForceArena` (floor, crate, four walls, lane lines, spawn pad) and the model `ShearForceRobot`, saved with the place and used always:
- **Arena.** `Shared/Arena.luau` builds the model (`Arena.build`) and reads collision back out of it (`Arena.layoutFrom`: every part tagged with the `ShearForceKind` attribute, `floor`, `crate` or `wall`, as its axis-aligned bounding box). The client's collision `World` is built from the model's own parts, so moving or resizing one in Studio changes the real collision. `Arena.server` never rebuilds or replaces it; it only warns and builds a copy from `Tuning.Arena` if the model was deleted or has no floor. `Tuning.Arena.Boxes` is the seed for that copy and what the offline tests run on, so edit the two together.
- **Robot.** The game's robot is the R15 rig `ShearForceRobotR15` in the Workspace, built by `Shared/RobotR15.luau` (`RobotR15.build(source, parent, at)`; `source` only lends colours and materials and may be nil). It is a standard R15 rig: 15 body parts plus an invisible HumanoidRootPart, `AnimationConstraint` joints (Root, Waist, Neck, Left/RightShoulder, Elbow, Wrist, Hip, Knee, Ankle), standard `<Joint>RigAttachment`s, a Humanoid with RigType R15, and welded joint balls and a visor. The legs rest in the game's standing pose (`Legs.solve`, bent knees, thigh and shin `Tuning.Rig` lengths), each leg part running along its local Y. `RobotView.new` waits for the rig, clones it into a local working copy (attribute `ShearForceLocal`; the saved model is server-owned and cannot be simulated from a client), removes the original and the old code-built `ShearForceRobot` from its own view, and poses the rig every frame: the pose maths (`uprightPose`) still produces 23 named poses, `R15_PART` maps each to its R15 part, `FRAMES` turns the leg poses into the R15 leg axis, and the root part follows the pelvis (`RobotR15.ROOT_FROM_PELVIS`). All parts are anchored and non-colliding; the Humanoid's state machine is off and the AnimationConstraints are disabled (they would hold a ragdoll rigid). The ragdoll (`Ragdoll.start(..., frames)`) unanchors the same R15 parts and joins them with its own constraints. The debug `BodyCollider` cylinder is added at runtime. If the rig is missing or incomplete, `RobotView.new` builds one (with a warning) from `RobotView.build`, the old primitive builder, which now only provides the look. Rebuild the saved rig after changing `Tuning.Rig`: `RobotR15.build(workspace.ShearForceRobot, workspace, Vector3.new(x, floorY, z))`, deleting the old `ShearForceRobotR15` first. `HipHeight` is the hip-to-sole height plus `FLOOR_SAG` (0.35): the rig measurably stood 0.35 below its HipHeight when unanchored (cause not found; a stock avatar does not), which only matters if the rig is used as a Humanoid character.
- Both were put into the place from Edit mode; **the place must be saved to keep them.** During play only, the server hides any pre-existing Workspace part that overlaps the arena (such as a template Baseplate or SpawnLocation) and prints which ones. The saved place is not changed.

Rig starting values (`Tuning.Rig`): hip height 3.6, thigh and shin 1.5 each (legs nearly straight standing), stance half-width 0.75, foot 0.98 x 0.45 x 1.5, pelvis 2.1 x 0.75 x 1.35, torso 2.7 x 2.5 x 1.65 (longer than the 1.5x-scaled size would give), head 1.5 x 1.2 x 1.5 (about 7.75 studs tall in total, under the game's 8-stud avatar limit), arms with two joints (shoulder and elbow): upper arm and forearm 1.4 long each, 0.65 thick, with 0.8 joint caps, body collider radius 1.4 and height 7.7. Only the joint balls and the pelvis are 50% transparent; the legs are solid. The gait was scaled 1.5x with the legs (step reach 3.45, triggers 0.68/0.45, lead 2.7, step up/down 1.95/2.4, foot probes, catch reach 3.9); `LiftRate` was deliberately left at 5.5 because the crate is still 1 stud tall and the sprint trip depends on it. Movement speeds were not rescaled. Stride and step-up feel at this size are pending Founder verification. Feet are drawn through a short low-pass (`FOOT_SMOOTHING`, view only) so swings blend into the body motion; the simulated contacts are unchanged. Sprint facing turns at up to 10 rad/s (was 5), so the camera trails a mouse flick less.

### Changed paths

- `rokit.toml` — pins rojo 7.7.1, StyLua 2.6.0, selene 0.32.0, luau-lsp 1.70.1, and luau 0.748.0, matching `../Game Dev/rokit.toml` (actionlint is left out because there is no CI here).
- `default.project.json`, `.luaurc` (strict), `tests/.luaurc` (nonstrict), `.stylua.toml`, `.styluaignore`, `selene.toml`, `shear.yml`, `.gitignore`.
- `src/shared/` — `Tuning`, `Arena`, `World`, `Locomotion`, `Footing`, `Controller`, `FixedStep`, `Posture`, `ArmChain`, `ArmBalance`, `Legs`, `TorsoBody`.
- `src/server/Arena.server.luau`.
- `src/client/` — `Main.client`, `Input`, `CameraRig`, `RobotView`, `Ragdoll`, `DebugView`.
- `tests/support/` — `Vector3` shim, `framework`, scenario `drive`. `tests/spec/` — `units.spec`, `scenarios.spec`, `gait.spec`, `posture.spec`, `arms.spec`, `balance.spec`, `ragdoll.spec`, `footwork.spec`, `stance.spec`.
- `tools/` — `check.py`, `run_tests.py`, `update_luau_types.py`, `luau/globalTypes.None.d.luau` (luau-lsp Roblox definitions, downloaded 2026-12-21).
- `README.md`, `HANDOFF.md`.

## 3. Evidence and continuity

Commands were run on Windows from the repo root on 2026-12-21.

- `rokit install`: exit 0. The tools resolve through the rokit shims as Rojo 7.7.1, stylua 2.6.0, selene 0.32.0, and luau-lsp 1.70.1, plus luau 0.748.0 from rokit tool storage. Note that `C:\Users\Lumi\bin\luau.exe` (unpinned) comes before the rokit shim on PATH, so the scripts call `~/.rokit/bin/luau` explicitly.
- `python tools/check.py`: **8 passed, 0 failed.**
  - **STATIC** `rojo build` → `tmp/build/ShearForce.rbxl` (about 40 KB).
  - **STATIC** `rojo sourcemap` wiring. All 13 expected instances have the right classes: 6 shared ModuleScripts, the `Arena` Script, the `Main` LocalScript, and 4 client ModuleScripts.
  - **STATIC** `stylua --check src tests` passes, `selene src tests` reports 0 errors and 0 warnings, and `luau-lsp analyze` (strict, Roblox definitions, 12 files) reports no diagnostics. A negative control with an injected error made that step fail.
  - **STATIC** `git diff --check` plus a scan of new files: no trailing whitespace. Committed files are LF; the CRLF working copies come from `core.autocrlf`.
  - **SCRIPT-RUNTIME (offline Luau CLI, Vector3 shim, analytic box collision): 39/39 specs pass.** The specs cover World queries, acceleration and braking times, the controlled stop, grip at walk versus sprint, facing turn rate, edge and void landing rejection, walk versus sprint swing clearance with the caught sprint foot, and the fixed-step time total. Scenario measurements at 60 fps:
    - Recovery margin (tipping point 1.0 → 1.3, strain limit 1.5 → 1.95; about 30% more room): the shortest reversal hold that falls went from 0.5 s to 0.7 s, the shortest 90° cut hold from 0.95 s to 1.35 s, and sustained sprint circling from first fall at 2.0 s and 3.2 s to 2.3 s and 3.3 s. A 0.3 s reversal tap is unchanged (peak lean 0.84). The ledge fall point is unchanged because `UnsupportedLeanRate` scales with the threshold.
    - Jog with release and direction changes: upright, stops to 0, feet alternate, planted feet slide 0.
    - Straight sprint: reaches 20, lean 0.00.
    - Lean limits: stumble 1.1 / fall 1.7 at walk speed, 0.7 / 1.8 from 11 studs/s up (`StumbleThreshold`, `FallThreshold`, `StumbleThresholdSprint`, `FallThresholdSprint`, `StumbleSprintSpeed`). Sprint turns stumble more easily than walking ones, and sharper turns more than gentle ones. Peak lean at sprint: a 45° cut 0.25, a 90° cut 0.72 (stumbles, just past 0.7), a 135° cut 1.18 (stumbles, caught with two steps), a full reversal 1.05 (stumbles, caught). Repeated reversals every 0.5 s fall ("legs overworked", 6 catches), and a trip followed by cutting away falls too. `UnsupportedLeanRate` is 9 so running off a ledge still falls within leg reach of the edge. Walking turns and walking up to the crate do not stumble.
    - Walking out: after a stumble starts, walking on along the direction of travel, steering into the fall, or walking on after a reversal all end with one stumble, no fall, never slower than 8 studs/s, and still walking at 9.
    - A held sprint reversal falls ("tipped past what the legs can catch"). A caught crate trip recovers whether sprint, walk, or no input is held afterwards.
    - Wide sprint circles (1.5 and 3 rad/s) never get stuck stumbling. At the looser limits the gentler circles no longer stumble at all, so the earlier "circles always fall" claim is dropped. Stumbles spaced 6 s apart across 24 s never fall, and strain returns to under 0.2 while steady.
    - A 0.15 s reversal tap is absorbed; a 0.3 s tap now stumbles and is caught. Repeated 0.5 s reversals fall after 2 stumbles.
    - Walk at the crate plants a foot on the top (Y = 1.00) with no trip.
    - Sprint into the crate: 1 trip ("swing foot caught on Crate edge"), 1 catch covering 97%, recovered while running on at sprint speed. Cutting away mid-trip falls.
    - Near pass at X = 4: no contact and no stumble. A diagonal walk across a crate corner does not fall.
    - Ledge with no floor: no foot is placed over the void, and the fall starts 3.4 studs past the edge (about leg reach).
    - Fall beside the crate, then Space: stands clear of the crate with a fresh stance and walks at 9. Four resets from mid-run states each return a clean spawn state. Space pressed too early is ignored.
    - The same script at 30, 60, and 144 fps gives identical event sequences and identical final positions.
  - Rojo serve smoke test: port 34872 was free. `rojo serve default.project.json --port 34872` answered `/api/rojo` as project `ShearForce`, server 7.7.1. I stopped it afterwards and the port was released.
- **Evidence gaps.** The offline runs exercise the shared simulation only. Client and server scripts (`Input`, `CameraRig`, `RobotView`, `Ragdoll`, `DebugView`, `Main`, `Arena`) are type-checked and lint-clean but have **not executed anywhere**; there is no offline Roblox engine. Input Action System behaviour, camera feel, pose correctness (IK knee direction, arm swing and elbow bend), the ragdoll itself (how it tumbles and lands, joint limits, whether the elbow hinge bends the right way, how long it takes to lie still, any jitter), the ragdoll-to-standing blend, BulkMoveTo, and template-part hiding all need a Studio run.
- **FOUNDER VERIFICATION (pending).** Live movement feel, foot contact appearance, crate collisions, camera behaviour, and fall and recovery timing.

### Founder acceptance checklist (solo play, debug on with F3 when useful)

1. **Jog the lane:** walk from the spawn pad, release, turn left and right at walk. It should settle, feet should alternate and hold still while planted, and there should be no stumble.
2. **Sprint and cut:** sprint (Shift) down open floor, then press S+A or S+D (a 135° cut) or reverse with S. Expect a visible stumble with catch steps; a plain A or D 90° cut should now also stumble briefly (a small, easily caught one). Repeat reversals every half second and expect a fall. Do the same at walk speed: no stumble. Check that turns now ease in and out, with the body leaning into them.
3. **Walk out of it:** repeat the cut, and as soon as the stumble starts let go of Shift and keep walking in the direction you are travelling (or lean the way the torso tips). You should stay upright and never have to stop. Sprint at the crate, trip, then keep cutting instead and it should tip over.
4. **Crate:** walk into the crate. A foot should step onto its top. Sprint straight into it: trip, then catch steps (keep running to recover; cut away to fall). Sprint past its end at X ≈ 4: no contact.
5. **Fall as a ragdoll:** trip over the crate and then cut away at sprint. The robot should go limp from the pose it was in, keep its momentum, and flop onto the floor (or across the crate) with its joints bending and the arms folding at the elbows; it should not pass through the floor or crate. When it stops moving, press Space after about 1 s: it blends to standing beside the crate, never inside it, with responsive controls. Press R several times, including mid-tumble: clean stance at the spawn pad each time.

### Assumptions and limitations

- The robot is client-local and single-player. The server builds the arena only and does not see the robot. Multiplayer and Server Authority need rework in a later pass.
- Collision queries use axis-aligned boxes from `Tuning.Arena.Boxes`, not engine raycasts. Rotated or non-box geometry needs an engine-backed `World` adapter with the same interface (`groundAt`, `sweep`, `pushOut`, `isClear`).
- The ragdoll is client-local like the rest of the prototype. Its joint limits and part masses are first guesses (`Tuning.Ragdoll`). The get-up blends part positions linearly from the lying pose, so limbs can pass through each other for a moment. Elbow limits assume the hinge turns about the attachment X axis in the same direction as the posed elbow; if the forearm folds backwards, swap the signs of `ElbowMin` and `ElbowMax`.
- Keyboard and mouse only; no gamepad or touch bindings.
- The hide-overlapping-parts step only looks at direct children of Workspace.

Stop at Pass 1. Later passes can feed hit impulses (as lean) and limb availability (as reach, grip, and catch steps) into the same `Controller`.
