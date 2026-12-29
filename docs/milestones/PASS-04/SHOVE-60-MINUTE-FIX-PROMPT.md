Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force — Close the two shove fixes in 60 minutes

You are the **Opus 5.5 orchestrator**. Start **two Sonnet 5.5 agents at medium effort in parallel**. Work in `kasotoru/Shear-Force` from **`17da0de4ee023ab04e3acdfd2c75fd94cccaeb5c`**. The prompt commit is a child of that baseline. Preserve the completed blade fixes, existing local work, and imported assets. If `tests/spec/shoverecovery.spec.luau` is already on disk, inspect and reuse it where it covers the repro. Keep held-sword interception and active deflection outside this pass.

Assign one owner per file. Agent A owns `DuelSession.luau` and the server recovery specs. Agent B owns `Duel.luau`, `Prediction.luau`, and correction tests. If the correction needs an authoritative shove field from the server, agree on the minimal interface before editing and have Agent A make the server-side change. Opus integrates and owns the final handoff.

**Use wall-clock time.** At the **20% usage checkpoint**, briefly report the usage driver, what is done, what remains, and where to resume. Label estimates if there is no meter. Continue while the scope is clear and a safe handoff fits. The first two phases advance automatically when their checks pass. Founder approval is requested only at the end.

## 0–30 min — Implement both fixes in parallel

- **Agent A — Delayed cut verdict and shove strength.** Reproduce the committed hilt hit on record **93** followed by the opposing shove on **94**. The same contact and shove currently produce **2.70 rad/s** on time and **1.80 rad/s** when the cut settles late. Use authoritative cut recovery at the shove timestamp. Verify matching results and kick on time and under delayed or split delivery, plus the records just before and after the recovery boundary. Preserve the deadline, terminal damage and rebase handling, mutual shove order, repeat limits, and the lack of a bonus for feints and rock interruptions.
- **Agent B — Correction replay ordering.** Reproduce the refused shove predicted at record **2** with the owner at **30**. The correction at **2** arrives before the pose at **20**, leaving the owner **0.325 studs** off after both messages. Make replay adopt authoritative shove timing and update the live controller state. Check both arrival orders, accepted and refused shoves, stale or missing poses, duplicate corrections, and rebase. Assert convergence after both messages and after the next step. Preserve swing and throw replay. Keep version 8 if packet layouts stay the same. If a packet layout changes, version it and verify old-version rejection.
- Each agent runs its exact repro and the nearest regression specs. Avoid running the full suite in each workstream. At minute 30, report each fix's status, test results, and any blocker. If a repro is still failing, state the smallest remaining change before proceeding.

## 30–45 min — Integrate and verify once

- Review both diffs and run the two repros together on the integrated tree, along with the directly affected shove, prediction, and protocol specs. Run **one** full offline validation using `python tools/check.py` and run `git diff --check`. If a failure needs another iteration, rerun the failing check first. Report any checkout-only failure separately and leave local assets in place.
- Update `HANDOFF.md` with before/after repro results, elapsed time, validation, and any remaining issues. Commit a review candidate and give both reviewers its exact SHA. If you cannot produce a reviewable build by minute 45, checkpoint the verified changes and state the blocker and exact resume point.

## 45–60 min — Hand off for parallel review

- **Founder Studio check (10 minutes).** Use two clients on the exact candidate. Check a hilt hit into a shove, an idle defender versus a recovering one, and movement after a refused shove. Spot-check a repeat shove and normal pickup and throw release. Report what you saw and any failed scenarios.
- **Codex offline review.** Hand over the same SHA, the two timing repros, and check output so Codex can rerun both delivery-order cases while the Founder tests. The last 15 minutes are reserved for this review. If reviewers are still working at minute 60, report the handoff status and stop implementation safely.
- **Stop for Founder approval and Codex review.** Wait for both before starting held-sword interception.
