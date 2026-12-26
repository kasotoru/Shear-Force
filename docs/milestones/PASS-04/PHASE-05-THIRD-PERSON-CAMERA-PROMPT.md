Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force — Roadmap Phase 5: Third-person combat camera

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort**. Agent 1 owns camera, aim integration, and the robot-view cleanup. Agent 2 owns offline tests, regression review, and the handoff. Assign one owner per file, delegate only within the approved step, and review the integrated output.

Work in `kasotoru/Shear-Force`. Fetch `origin/claude/pass-04-two-player-duel` and `origin/codex/pass-04-phase-05-third-person-camera-prompt`. The exact reviewed starting commit is **`b77b49fce339e3d32eb743c74e431999ec81642f`** on the duel branch. It contains the fighter reassignment cue fix. Verify the starting commit and read the Phase 4 follow-up in `HANDOFF.md` and Phase 5 on `origin/codex/pass-04-duel-to-shove-roadmap-prompt`. Use a separate worktree at the pinned commit for a clean start or comparison. Preserve local work and assets. Start with Step 1.

**Stop after each step and wait for explicit Founder approval.** Report what changed, test commands and results, any scoped Studio observations, and the timed Founder check. If this pass is on track to exceed **20% of the current prompt’s available usage**, stop at the nearest safe checkpoint. Briefly report what drove the usage, what is complete, what remains, and where to resume. Use the actual meter when available and label any estimate.

## Step 1 — Close the Phase 4 visual cleanup

- Clear an active region flash and restore the part colors when a duel view is hidden for an empty slot or reused for a different fighter assignment. Check both local and opponent assignment paths. Reuse the existing flash cleanup in `RobotView`.
- Preserve per-item impact cursors, world-space cue positions, and assignment checks for new flashes. Exercise the sequence hit → flash starts → slot empties or is replaced → new fighter appears. Verify the replacement starts untinted and the old impact does not replay.
- Verify and record the Phase 4 test results in `HANDOFF.md`.

**Founder Studio check — 6 min.** Hit a fighter with a rock, then replace or reconnect that fighter while the other client stays connected. Check that the replacement has no lingering tint, the old cue does not replay, and a fresh hit still shows. Briefly compare quick, committed, and crate-stopped cuts from both clients. **Stop and wait.**

## Step 2 — Establish the default duel framing

- Build on `CameraRig` and `Tuning.Camera`. Tune a moderately pulled-back shoulder view so the player can see their stance, injured limbs, held item, nearby opponent, and swing clearance. Keep the fighter facing the combat aim through the existing movement and aim path. Preserve responsive mouse aim during turns, falls, get-up, and reassignment.
- Check the camera against the crate and arena walls. If geometry obstructs the camera, shorten its offset and restore framing smoothly when clear. Reuse the existing arena geometry wherever practical.
- Keep Q first person experimental and preserve solo practice framing. Touch controls belong to roadmap Phase 6.

**Founder Studio check — 7 min.** Circle the crate, fight near a wall, turn quickly, fall and get up, and toggle Q. Check that the shoulder view stays readable and recovers smoothly near cover. **Stop and wait.**

## Step 3 — Verify aim, cover, and combat readability

- Verify that the crosshair communicates aim intent while the actual hand, swept blade, and arena geometry determine reach and obstruction. Compare near and far throws, high and low cuts, and charged throws beside the crate. Keep the reticle and throw preview consistent with the final camera pose. Preserve server contact and throw authority.
- Run the duel combat, injury, item-impact, pickup, and throw specs, then `python tools/check.py` and `git diff --check`. Record the camera tuning, results, and remaining Studio observations in `HANDOFF.md`.

**Founder Studio check — 8 min.** From both clients, take high and low cuts at a moving opponent, fight at the crate edge, and throw with power set beside cover. Check that players can read spacing, tell what stopped an action, and see the held item and injuries. **Stop and wait for approval before Phase 6’s two-thumb layout.**
