Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force — Phase 7: Sword commitment and spacing

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort**. Agent 1 owns swing timing, server action rules, and prediction parity. Agent 2 owns mouse and touch feedback, offline regression review, and handoff. Agree on the action contract, give each file one owner, and review the integrated output.

Work in `kasotoru/Shear-Force`. Fetch `origin/claude/pass-04-two-player-duel` and `origin/codex/pass-04-phase-07-commitment-and-spacing-prompt`. This prompt is pinned to the reviewed Phase 6 baseline **`e5fdfebda3d1e8841764a1f5e3e89f5add043873`**. Phase 7 starts from the exact **Founder-approved descendant** that includes the responsive touch layout fix. Verify its SHA against the handoff or the Founder’s approval before editing. If Phase 6 is still pending, stop at that existing gate. Preserve unrelated work and assets. Read `HANDOFF.md` and Phase 7 of the 12-phase roadmap.

**Run all three steps automatically in order. Ask for Founder Studio approval once, at the end of Phase 7.** Report changes, commands and results, scoped Studio observations, and the timed check. If this pass is on track to exceed **20% of the current prompt’s available usage**, stop at the nearest safe checkpoint and briefly report the usage drivers, what is complete, what remains, and where to resume. Use the actual meter when available and label any estimate.

## Step 1 — Establish the current timing and action rules

- Trace tap, hold and release, and cancel through `Swing`, `DuelEdges`, and the server. Record current windup, active, and recovery times for quick and committed cuts. Identify when a player can cancel, accept a fresh action, or throw with power pending.
- Use the existing timing and feedback as the baseline. Pick a clear commitment point and one repeatable bait-and-counter scenario. Keep any tuning changes driven by that scenario.

## Step 2 — Tune commitment and recovery

- Give quick cuts short commitment and modest consequence. Give committed cuts a readable preparation, greater consequence under the existing damage rules, and a recovery window the opponent can punish. Keep quick cuts useful at close pressure and committed cuts useful when the attacker creates an opening.
- Make cancellation during preparation deliberate and readable on mouse and touch using the existing controls. A cancellation before the commitment point ends the preparation without contact. After commitment, the cut follows its normal active and recovery windows. Keep input cancellation on focus loss and gesture interruption safe.
- Keep server and prediction rules aligned. Preserve throw priority, one result per swing, the approved contact timeline, and injury restrictions. Preserve the Phase 6 touch layout and same-frame throw release. Hilt effectiveness, scenery recovery tuning, and rock interruption belong to later phases.

## Step 3 — Verify and close Phase 7

- Add or update offline cases for tap versus hold, cancellation on either side of the commitment point, recovery and the next legal action, repeated input, and a cut-versus-throw conflict. Verify that delayed or duplicated records do not extend the active window or produce extra hits. Keep the existing desktop, touch, injury, and split catch-up regressions passing.
- Run the focused swing, duel combat, injury, touch, and throw specs, then `python tools/check.py` and `git diff --check`. Record the before-and-after timing, cancel rule, and verification results in `HANDOFF.md`.

**Founder Studio check — 7 min, once at the end.** In a two-client duel, compare repeated quick cuts with a committed cut. Try cancelling just before and after commitment, bait a miss, and counter during recovery. Try a set-power throw afterward and repeat the basic tap, hold, and cancel gestures with the touch layout if available. Confirm that both players can tell when a cut is committed and when they can act again. **Wait for Phase 7 approval before starting Phase 8’s reach, hilt contact, and cover tuning.**
