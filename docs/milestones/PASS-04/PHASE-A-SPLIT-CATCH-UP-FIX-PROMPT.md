Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force Pass 4, Phase A follow-up — Fix sword contact across split defender catch-up

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort**. Agent 1 owns the server timeline and pending-sweep implementation. Agent 2 owns the packet-codec reproductions and offline regressions. Agree on the timing contract first, assign one owner per file, and review the integrated output.

Work in `kasotoru/Shear-Force`. Fetch `origin/claude/pass-04-two-player-duel` and `origin/codex/pass-04-phase-a-split-catch-up-fix-prompt`. The exact reviewed Phase 2 build is **`248a5063f560d8e006ba4872e2647b4354bb1578`** on the duel branch. Verify the starting commit and read `HANDOFF.md` and the current `DuelSession`, `Swing`, and duel combat specs. Use a separate worktree at the pinned commit for a clean start or comparison. Preserve unrelated edits and assets.

Start with Phase 1 only. **At each stop, report what changed, offline commands and results, any scoped Studio observations, and the timed Founder check. Wait for explicit approval before advancing.** If the pass is on track to exceed **20% of the current prompt’s available usage**, stop at the nearest safe checkpoint. Briefly report what drove the usage, what is complete, what remains, and where to resume. Use the actual meter if available and label any estimate.

## Phase 1 — Reproduce split delivery

- Use `movingRig()` and the real input codec. Keep attacker delivery smooth. Hold the defender’s records on frames 24–32. On frame 33 deliver only defender records 47–48. On frame 34 deliver records 49–68, then resume normal delivery. Repeat with a 6/16 split.
- Smooth delivery and the existing single-burst case give one Quick torso glance on attacker record 62. The 2/20 split gives a clean head hit on record 61, 1.365 studs away. The 6/16 split also gives a clean head hit, despite the chosen pose timestamp matching the sweep timestamp. Trace which defender record actually supplied each pose.
- Agree on how to map each fighter’s records to a shared combat timeline across partial delivery, late neutral steps, and rebases.

**Founder Studio check — 2 min.** Land one normal moving cut in a two-client duel and confirm both views show one cue. Use the offline fixture for the exact packet split. **Stop and wait.**

## Phase 2 — Fix coverage across partial catch-up

- Keep an accepted record’s combat time stable when the same input sequence arrives in different batch sizes. Require coverage of the relevant segment of the defender’s timeline before finalizing a pending sweep. A newer timestamp by itself cannot establish coverage across missing history.
- Keep the existing bounded wait and deterministic stale fallback. Check coverage after the eligible catch-up steps have been processed before using the deadline fallback. Preserve first contact, exactly one final cue, and cleanup on rebase, disconnect, or reassignment.
- Require the 2/20 and 6/16 splits to match smooth delivery on target, region, clean or glance, attack record, and contact point within `0.001` studs. Include an overlapping resend and preserve the single-burst, one-step boundary, stale deadline, and slot-symmetry cases. Keep movement, pickups, and throwing responsive while a verdict waits.

**Founder Studio check — 6 min.** Alternate attackers while the defender strafes. Confirm both views agree on contacts and show one cue per cut. Check that movement, pickups, and charged throws stay responsive. Use the offline regressions for exact packet timing. **Stop and wait.**

## Phase 3 — Verify and hand off

- Run the focused duel combat, movement, pickup, and throw specs, then `python tools/check.py` and `git diff --check`. Update `HANDOFF.md` with the before-and-after split-delivery result, timing rules, and fallback behavior.
- Keep this follow-up scoped to contact timing and cues. Limb damage stays gated on Phase A approval.

**Founder Studio check — 5 min.** Try high and low cuts against a moving opponent, a cut stopped by the crate, and a charged left-click throw. Confirm both clients agree on contacts and the charged click throws once. **Stop and wait for approval before starting Phase B.**
