Edit on disk and keep Rojo on **34872**. **Do not use the Roblox Studio GUI, click Play, Run, or Start Server, or run a Studio playtest.** If a Studio-only change is needed, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Claude implementation prompt — Shear-Force Pass 4, Phase 1 fixes

## Start here

Work in `kasotoru/Shear-Force`. Fetch `origin/claude/pass-04-two-player-duel` and `origin/codex/pass-04-phase-01-fix-prompt`. Start the fixes from the exact reviewed Phase 1 commit `fabdcb44a6639c743b63be9bbb9ce739644c86d7` (`fabdcb4`). Verify the starting commit and copy only `docs/milestones/PASS-04/PHASE-01-FIX-PROMPT.md` from the prompt branch. Preserve any local work by using a separate worktree if needed. Read `HANDOFF.md` and the Phase 1 section of `docs/milestones/PASS-04/PROMPT.md`.

Fix two findings from the Phase 1 review. A fighter can get stuck receiving corrections after a brief client hitch, and opponents cannot see each other's vertical aim. Finish with the full offline check suite. Shared pickups, hits, and rematches belong to later Pass 4 phases.

## Phase gates and reporting

**Start with Fix Phase 1 only. Stop after each fix phase and wait for explicit Founder approval before continuing.** If the Founder reports a problem, fix it within the current phase and stop again.

At each stop, report the changed behavior and key paths, exact offline commands and results, and the timed Founder Studio check below. Label build and source checks **STATIC** and executed offline tests **SCRIPT-RUNTIME**. The Founder runs the two-client checks. Leave their results pending.

## Fix Phase 1 — Recover cleanly after a client hitch

- Start in `DuelSession.luau`, `Prediction.luau`, `DuelNet.luau`, and `tests/spec/duel.spec.luau`. Reproduce the review case with a **350 ms client hitch**, **100 ms and 140 ms of simulated latency each way**, and small jitter. The review saw 10 corrections at 100 ms and 17 at 140 ms. At 140 ms the server still marked the fighter stale at the end of the 7-second run. The same setup without a hitch produced zero corrections.
- Replace the fixed post-correction grace period as the sole recovery mechanism. Give the correction an explicit acknowledgment or generation so the server can distinguish new input based on the corrected snapshot from packets already in flight. Resume from a mutually understood input sequence. Delayed input from before the correction must not restart the old sequence, clear recovery early, or replay a Space press.
- Keep server-owned movement, bounded input history, packet limits, and neutral input while the client is unavailable. The other fighter should continue moving normally during recovery. Handle duplicate or delayed acknowledgments and a client restart without unbounded queues or repeated full-state sends.
- Extend the existing duel harness. Cover the review case, a 1-second hitch, and a no-hitch control under comparable latency. Assert that fresh input is consumed again, the fighter stops being stale, and corrections settle. Compare client and server positions **at the same input sequence**. Report correction counts and time to resume.

**Founder Studio check — 6 min.** Start a local server with two clients. Enable F3, move with both fighters, then introduce a brief network delay or interruption for one client if the test setup supports it. Resume movement on that client. The other fighter should keep responding, the interrupted fighter should resume server-confirmed movement, and the correction counter should settle. Record the test conditions.

**Stop and report.**

## Fix Phase 2 — Show the opponent's aim

- Trace aim from the quantized input record through `DuelSession`, the pose codec, `PoseBuffer`, and `Duel.luau`. Reuse the accepted aim direction and pitch. Replicate both in the opponent's pose snapshot and pass them into the existing `RobotView` posture path.
- Keep body facing and look direction distinct. Interpolate aim with the opponent's pose, handle yaw wrap, and respect existing neck and waist limits. An opponent should see the head and torso look up and down even while the fighter stands still. Keep each camera local to its own player.
- Add offline cases for a stationary fighter looking up and down, yaw wrap, and slot reuse. Verify that pose packets remain bounded even when both fighters are down or getting up. Preserve the existing solo posture path.

**Founder Studio check — 4 min.** Stand still on one client and aim up, down, and across the shoulder. Watch from the other client. Repeat with the roles swapped and toggle Q on the aiming client. The observer should see the head and torso follow smoothly, while their own camera stays on their own fighter.

**Stop and report.**

## Fix Phase 3 — Run the regression checks

- Run `python tools/check.py`, including the focused duel regressions, and `git diff --check`. Report the actual result of each. If the existing whitespace scan flags unrelated untracked art files, report the affected paths and keep that result distinct from gameplay checks.
- Confirm the changes preserve independent movement, crate interaction, fall and Space get-up, disconnect and slot reuse, and solo practice. Record the repro conditions, recovery results, and aim replication changes in `HANDOFF.md`.

**Founder Studio check — 6 min.** In two-client duel mode, sprint around the crate on both fighters, clip it, fall, and get up with Space. Verify opponent aim while standing and moving. Disconnect and rejoin one client, then confirm the replacement fighter can move and aim with a clean slot. Finally, open practice mode and verify its usual controls and reset.

**Stop, report, and wait for final Founder approval before starting shared pickups.**
