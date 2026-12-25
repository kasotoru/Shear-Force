Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force — Close deferred damage and rock impact cue gaps

You are the **Opus 5.5 orchestrator**. Use **three Sonnet 5.5 agents at medium effort**, with at most three active for this prompt. Agent 1 owns server swing and injury integration. Agent 2 owns impact replication and client cue consumption. Agent 3 owns offline regressions and the handoff. Agree on shared interfaces, assign one owner per file, and delegate only within the approved phase. You own integration and the Founder report.

Work in `kasotoru/Shear-Force` on `claude/pass-04-two-player-duel`. The reviewed Phases 2–4 were on disk above **`5ebe96a9f52438f094e3e7a30a74e9cc5657a513`**. Fetch `origin/codex/pass-04-phase-04-contact-and-cue-fix-prompt` for this prompt. Use the existing checkout with the Phase 2–4 changes, verify that it contains `DuelInjury.luau` and the Phase 4 rock-impact code, and preserve local work and assets. The pinned commit is their committed base. Read the current sections of `HANDOFF.md`.

**Start with Phase 1 only. Stop after each phase and wait for explicit Founder approval.** Report changes, commands and results, scoped Studio observations, and the timed Founder check. If this pass is on track to exceed **20% of the current prompt’s available usage**, stop at the nearest safe checkpoint and briefly report the usage drivers, completed work, remaining work, and where to resume. Use the actual meter when available and label any estimate.

## Phase 1 — Stop deferred cuts after terminal damage

- Extend the existing two-sword trade fixture in `tests/spec/duelinjury.spec.luau`. Use `swordRig()`, attacker A pitch `0.30`, B aim `Vector3.new(-3.2, 0, -2.4).Unit` and pitch `0.1`, and put B’s head and torso one point short of breaking. Tap A at record 40 and B at 44. Delay A with `runWithBurst(rig, 80, 1, 28, 10, nil)`. The current build lets A destroy B’s head at record 63 (t = 0.5250), then publishes a deferred cut from B at record 65 (t = 0.5417) that damages A.
- When a head or torso break disables a fighter at simulation time T, invalidate that fighter’s queued sweeps after T before they can publish a cue or apply damage. Preserve valid earlier and simultaneous trades. Reuse the existing grip-loss timing rule where practical. Cover a terminal hit, an earlier or simultaneous trade, and grip loss.

**Founder Studio check — 4 min.** In a two-client duel, land a terminal sword hit while the other fighter holds or charges the rock. Confirm both views show the disabled fighter and their action ends. Use the offline stand-in fixture for the two-sword trade. **Stop and wait.**

## Phase 2 — Preserve consecutive impact cues

- Add a codec regression in which a rock hits the arena and then a fighter between two pose broadcasts. Seed an observing client before impact. One offline setup starts the rock at `(0, 0.42, 12)` with velocity `(42, -20, 0)` and zero spin. Use the arena floor and a test foot box for slot 2 centered at `(0.72, 0.5, 12)` with half extents `(0.1, 0.45, 0.25)`. Step four times at 120 Hz and send the next pose. The server publishes two events, but the client only receives serial 2 because the pose carries the latest impact.
- Carry enough recent impact data for active observers to draw both events in order, exactly once. Keep history and packet size bounded. Test successive impacts in one broadcast window, duplicate and reordered snapshots, a skipped snapshot followed by one that still contains both events, and late join without historical effects. Preserve current impact physics. Rock damage and interruption stay deferred.

**Founder Studio check — 6 min.** Throw rocks into the floor near a fighter and directly at the fighter. Compare dust and fighter cues in both windows. Use the offline fixture for exact timing and duplicates. **Stop and wait.**

## Phase 3 — Verify and close the Phase 4 gate

- Run the duel combat, injury, replication, item-impact, movement, pickup, and throw specs, then `python tools/check.py` and `git diff --check`. Preserve the split catch-up and batched-throw regressions. Update `HANDOFF.md` with both reproductions, the fixes, the impact payload bounds, and results.
- Close Phase 4 before the next roadmap slice. **Phase 5 is the third-person combat camera.**

**Founder Studio check — 8 min.** Watch a quick cut, a committed cut, a crate-stopped cut, a terminal hit, and a rock impact from both clients. Check that the windup, active cut, and recovery read clearly, and that both clients agree on the impact cues. **Stop and wait for approval before starting Phase 5.**
