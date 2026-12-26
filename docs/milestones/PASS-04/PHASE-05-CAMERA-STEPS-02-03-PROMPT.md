Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force — Finish Phase 5’s third-person combat camera

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort**. Agent 1 owns camera framing, cover handling, and aim integration. Agent 2 owns offline tests, regression review, and handoff updates. Assign one owner per file, delegate only within the approved step, and review the integrated output.

Work in `kasotoru/Shear-Force`. Fetch `origin/claude/pass-04-two-player-duel` and `origin/codex/pass-04-phase-05-camera-steps-02-03-prompt`. The exact starting commit is **`c899d8b533d966d4fd2f1417342710b2a50e8c96`** on the duel branch. It contains the reviewed Step 1 flash cleanup. Verify the commit, read `HANDOFF.md`, and consult the Phase 5 prompt on `origin/codex/pass-04-phase-05-third-person-camera-prompt`. Preserve local work and assets. Use a separate worktree at the pinned commit for a clean start or comparison. Resume at Step 2 after the Founder approves Step 1.

**Stop after each step and wait for explicit Founder approval.** Report changes, commands and results, scoped Studio observations, and the timed Founder check. If this pass is on track to exceed **20% of the current prompt’s available usage**, stop at the nearest safe checkpoint and briefly report the usage drivers, completed work, remaining work, and where to resume. Use the actual meter when available and label any estimate.

## Existing Step 1 gate — Lingering flash cleanup

**Founder Studio check — 6 min.** Hit a fighter with a rock, then replace or reconnect that fighter while the other client stays connected. Check that the replacement starts untinted, the old cue does not replay, and a fresh hit still shows. Briefly compare quick, committed, and crate-stopped cuts from both clients. Once approved, continue to Step 2.

## Step 2 — Establish the default duel framing

- Build on `CameraRig` and `Tuning.Camera`. Tune a moderately pulled-back shoulder view so players can see their stance, injured limbs, held item, nearby opponent, and swing clearance. Keep the fighter facing combat aim through the existing movement path.
- Use the existing arena geometry to shorten the camera offset when the crate or a wall obstructs it. Restore the offset smoothly once clear. Check rapid turns, falls, get-up, and reassignment for snapping or clipping.
- Keep **Q** first person experimental and preserve solo practice framing. Leave touch input for Phase 6.

**Founder Studio check — 7 min.** Circle the crate, fight near a wall, turn quickly, fall and get up, and toggle Q. Check that the shoulder view stays readable and recovers smoothly near cover. **Stop and wait.**

## Step 3 — Verify aim, cover, and readability

- Verify that the reticle and throw preview follow the rendered camera’s aim, including when cover shortens the camera offset. The hand, swept blade, and arena geometry still govern reach and obstruction. Preserve server contact and throw authority.
- Run the duel combat, injury, item-impact, pickup, and throw specs, then `python tools/check.py` and `git diff --check`. Record camera tuning, aim behavior, and verification results in `HANDOFF.md`.

**Founder Studio check — 8 min.** From both clients, land high and low cuts on a moving opponent, fight at the crate edge, and try near and far charged throws beside cover. Check that players can read spacing, see injuries and held gear, and tell what stopped an action. **Stop and wait for approval before Phase 6’s two-thumb controls.**
