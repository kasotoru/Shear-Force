Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force Pass 4, Phase A follow-up — Resolve sword contact when defender input arrives late

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort**. Agent 1 owns server contact timing and implementation. Agent 2 owns the offline reproduction, regression tests, and review of the replicated cues. Agree on the timing contract before editing. Assign one owner per file and integrate the work yourself.

Work in `kasotoru/Shear-Force`. Fetch `origin/claude/pass-04-two-player-duel` and `origin/codex/pass-04-phase-a-defender-timing-fix-prompt`. The exact reviewed Phase A baseline is **`f28af1db025c62ba5648b79022fd7ba7ea390d62`** on the duel branch. Verify the starting commit and read `HANDOFF.md` and `docs/milestones/PASS-04/PHASE-A-DEFENDER-TIMING-FIX-PROMPT.md` from the prompt branch. Use a separate worktree at the pinned commit for a clean start or comparison. Preserve unrelated edits and assets. If serving, use `rojo serve default.project.json --port 34872`.

Start with Phase 1 only. **At each stop, report what changed, offline commands and results, any scoped Studio observations, and the timed Founder check. Wait for explicit approval before advancing.** If the pass is on track to exceed **20% of the current prompt’s available usage**, stop at the nearest safe checkpoint. Briefly report what drove the usage, what is complete, what remains, and where to resume. Use the actual meter if available and label any estimate.

## Phase 1 — Reproduce the defender-only delay

- Use `movingRig()` and the real input codec in `tests/spec/duelcombat.spec.luau`. Compare smooth delivery with `runWithBurst(rig, 70, 2, 24, 9)`. Keep the attacker’s input delivery smooth and hold only the defender’s records before delivering them in one batch.
- Capture the failing comparison. Smooth delivery gives one Quick torso glance at attacker record 62. The delayed defender gives one Quick clean head hit at record 61. Record the contact points and trace where `DuelSession.contacts` picks the defender’s pose.
- Agree on a bounded policy for contact decisions when one fighter’s input is late. Specify when the server can finalize a contact and what happens if the defender stalls or disconnects.

**Founder Studio check — 2 min.** In a normal two-client duel, land one cut on a moving opponent and check that both windows show the same contact. The scripted regression covers the exact packet delay. **Stop and wait.**

## Phase 2 — Fix the contact timeline

- Resolve each sweep against authoritative fighter poses for the same simulation time. Give in-window late defender input a chance to provide the matching pose before finalizing a hit. Preserve the earliest valid contact in the swing and publish one final cue.
- Keep the waiting window and retained state bounded. Define deterministic behavior at the deadline, clear pending state on assignment changes or disconnect, and keep ordinary movement, pickups, and throwing responsive while a contact waits.
- Require the defender-only regression to match smooth delivery on target, region, clean or glance, attack record, and contact point within the existing tolerance. Cover the existing attacker-only and both-fighter cases, plus a defender who stays stale. Preserve crate interception, arm shielding, slot symmetry, and one result per swing.

**Founder Studio check — 6 min.** With two clients, alternate who attacks while the defender strafes. Compare both views for region, clean or glance, and one cue per cut. Check that movement and pickups stay responsive. **Stop and wait.**

## Phase 3 — Verify and hand off

- Run the focused duel combat, movement, pickup, and throw specs, then `python tools/check.py` and `git diff --check`. Update `HANDOFF.md` with the before-and-after results, the contact window and fallback behavior, and the Founder check.
- Keep this follow-up scoped to contact and cues. Limb damage, shoves, dodges, and rematches remain later phases.

**Founder Studio check — 5 min.** Repeat a high and low cut on a moving opponent, a cut stopped by the crate, and a charged left-click throw. Confirm both clients agree on each result and the charged click throws once. **Stop and wait for approval before starting Phase B.**
