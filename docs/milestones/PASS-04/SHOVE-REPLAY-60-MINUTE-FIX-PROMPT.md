Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force — Close the two shove replay bugs in 60 minutes

You are the **Opus 5.5 orchestrator**. Start **two Sonnet 5.5 agents at medium effort in parallel**. Work in `kasotoru/Shear-Force` from **`fe20a9a22235b5e740ce890668379e2537a67626`**. The prompt commit is a child of that baseline. Preserve local changes and imported assets. Keep blade tuning, shove balance, and held-sword interception outside this pass.

Agent A owns movement-scale history in `Prediction.luau` and its regression tests. Agent B owns the correction and pose freshness check at the client boundary and its regression tests. Agree first on how a correction and a pose identify the same record across a rebase. Assign one owner per file. If Agent B needs a change inside `Prediction.luau`, Agent A integrates that hook. Opus integrates both tracks and owns the final handoff.

**Use wall-clock time.** At the **20% usage checkpoint**, report what drove usage, what is done, what remains, and where to resume. Label estimates if no meter is available. Continue while scope is clear and a safe handoff fits. The first two phases advance automatically when their checks pass. Founder approval is requested once, at the end.

## 0–30 min — Fix both repros in parallel

- **Agent A — Keep confirmed shove recovery when cooldown expires.** Accept a shove on record **2**, apply an authoritative correction at **35** while recovery still affects movement, and advance the moving owner and server through **146**. The owner matches at the pose from **145**. The pose at **146** reports zero cooldown, rewrites record **36** from scale **0.60** to **1.00**, and leaves the owner **0.450 studs** off. Keep the confirmed movement scales for replayable records when a newer timer snapshot can no longer describe their history. Preserve the ability to replace a wrongly predicted slowdown after a refused shove. Verify position and velocity at expiry and on the next record. Cover a subsequent accepted shove while earlier recovery records are still replayable.
- **Agent B — Reject pre-rebase shove state at the same sequence.** Give the owner a pose from record **30** with **0.117 seconds** of recovery left. Apply a rebase correction also at **30** with zero timers, then deliver that old pose. It currently restores the recovery. Use an authoritative freshness rule that works for both arrival orders, including rebase with an old pose already buffered. Verify timers and movement after the next step. Include a genuinely fresh post-rebase pose, duplicate corrections, and stale or missing poses. Preserve the handling of accepted and refused shoves. Keep wire version 8 if packet layouts stay the same. If a packet layout changes, version it and verify rejection of older packets.
- Each agent runs its exact repro and the closest regression specs. At minute 30, report what passes and the smallest unresolved blocker. Save the verified work at a safe checkpoint if either track needs more time.

## 30–45 min — Integrate and verify once

- Review both diffs and run both new repros plus the existing correction-order, delayed shove recovery, and protocol specs. Confirm the original record 2 refused-shove case still converges in both orders and the record 93/94 hilt-and-shove case still gives **2.70 rad/s** on time and when delayed.
- Run `git diff --check` and start **one** full `python tools/check.py` run on the integrated candidate. It can overlap the review window. Report checkout-only failures separately. If a check fails, rerun the failing check first. Record before/after results, elapsed time, and any open issues in `HANDOFF.md`. Commit and report the exact candidate SHA. If no reviewable build exists at minute 45, checkpoint what is verified and report the blocker and exact resume point.

## 45–60 min — Hand off for parallel review

- **Founder Studio check (10 minutes).** Use two clients on the exact candidate. Keep moving through an accepted shove's recovery and cooldown expiry, then try refused shoves while moving. Check for a second slowdown or a position snap when cooldown ends. Try a round reset or reconnect and confirm there is no leftover shove slowdown. Spot-check a normal sword cut and throw release.
- **Codex offline review.** Give Codex the same SHA, both repros, and check output so the replay and arrival-order checks can run while the Founder tests. At minute 60, report whether the full suite and the reviews have finished. If any are pending, leave the candidate at a safe handoff and identify what is still running or blocked.
- **Stop for Founder approval and Codex offline review.** Wait for both reviews and the full offline result before starting held-sword interception.
