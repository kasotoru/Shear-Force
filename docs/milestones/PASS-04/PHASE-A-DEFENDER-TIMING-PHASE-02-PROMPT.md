Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force Pass 4, Phase A follow-up — Implement the defender timing fix

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort**. Agent 1 owns server contact timing and swing resolution. Agent 2 owns the offline regressions and cue review. Agree on the timing contract before editing, assign one owner per file, and review the integrated result.

Work in `kasotoru/Shear-Force`. Fetch `origin/claude/pass-04-two-player-duel` and `origin/codex/pass-04-phase-a-defender-timing-phase-02-prompt`. The exact reviewed starting commit is **`39a2edad03eaaa568acc0c51a17324192de2b47e`** on the duel branch. It contains the reproduction in `tests/spec/duelcombat.spec.luau` and the policy in `HANDOFF.md`. Verify the commit and read both files. Use a separate worktree at the pinned commit for a clean start or comparison. Preserve unrelated work and assets. This continues the existing follow-up at Phase 2 once the Founder approves the Phase 1 gate. The repro is already complete.

At each stop, report changes, offline check results, any scoped Studio observations, and the timed Founder check. Wait for explicit approval before advancing. If the pass is on track to exceed **20% of the current prompt’s available usage**, stop at the nearest safe checkpoint. Briefly report what drove the usage, what is complete, what remains, and where to resume. Use the actual meter if available and label any estimate.

## Phase 2 — Implement and verify the contact timeline

- Hold unresolved sword sweeps in a bounded queue. Resolve them oldest first against authoritative poses for their simulation time. Preserve the earliest valid contact, including arena interception. Publish one final result and cue per swing.
- Tighten the proposed readiness rule. At sweep time `t`, a defender pose at `t - STEP` alone cannot establish readiness. If the defender is catching up and its pose for `t` will be inserted later in the same update, wait for that pose. Add a regression for this boundary.
- Define a bounded deadline and deterministic fallback for a stale defender. Handle disconnect, reassignment, and rebase so queued sweeps cannot hit a new slot occupant. Keep movement, pickups, and throwing responsive while a verdict is pending.
- Replace `REQUIRE_LATE_DEFENDER_MATCH = false` and its known-gap assertion with a permanent matching regression. Through the real codec, `runWithBurst(rig, 70, 2, 24, 9)` must match smooth delivery on target, region, clean or glance, attack record, and contact point within `0.001` studs. The baseline is one Quick torso glance on record 62. Cover attacker-only and both-fighter delay, deadline fallback, and exactly one final cue.

**Founder Studio check — 6 min.** Alternate attackers while the defender strafes. Confirm both clients agree on the region and clean or glance, with one cue per cut. Check that movement and pickups stay responsive. Use the offline regressions for exact packet timing. **Stop and wait.**

## Phase 3 — Run regressions and hand off

- Run the focused duel combat, movement, pickup, and throw specs, then `python tools/check.py` and `git diff --check`. Confirm crate interception, arm shielding, slot symmetry, and batched throws still pass.
- Update `HANDOFF.md` with the before-and-after contact, the deadline and fallback, and the verification results. Keep this follow-up scoped to contact and cues.

**Founder Studio check — 5 min.** Try high and low cuts against a moving opponent, a cut stopped by the crate, and a charged left-click throw. Confirm both clients agree on each result and the charged click throws once. **Stop and wait for approval before starting Phase B limb damage.**
