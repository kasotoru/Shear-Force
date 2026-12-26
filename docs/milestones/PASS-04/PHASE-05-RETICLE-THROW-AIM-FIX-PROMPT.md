Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force — Phase 5 follow-up: Align the reticle, throw preview, and release

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort**. Agent 1 owns camera, input sampling, and throw aim integration. Agent 2 owns the regressions, offline checks, and handoff. Agree on the aim contract before editing, assign one owner per file, and review the integrated output.

Work in `kasotoru/Shear-Force`. Fetch `origin/claude/pass-04-two-player-duel` and `origin/codex/pass-04-phase-05-reticle-throw-aim-fix-prompt`. The exact reviewed starting commit is **`7e7ae034b7dac0c046e23b5671ea3f7b773f9538`** on the duel branch. Verify the commit and read `HANDOFF.md`, `CameraFraming.luau`, the duel shoulder profile, and the camera specs. Use a separate worktree at the pinned commit for a clean start or comparison. Preserve local work and assets.

**Run all three steps automatically in order. Ask for Founder Studio approval once, at the end of Phase 5.** Include changes, test commands and results, any scoped Studio observations, and the timed check in the final report. If the pass is on track to exceed **20% of the current prompt’s available usage**, stop at the nearest safe checkpoint and briefly report the usage drivers, what is complete, what remains, and where to resume. Use the actual meter when available and label any estimate.

## Step 1 — Reproduce the mismatch

- In the duel shoulder path, `CameraRig` uses the fighter’s eased facing for rendered yaw. `Duel.luau` uses the input aim for the throw preview and release. It also reads pitch for the input record before `CameraRig.update` consumes that frame’s mouse delta.
- Add a regression that turns the aim 90° from an idle stance and steps the real movement controller twice. Compare the rendered center ray with the ray passed to the throw calculation while body facing is still catching up. The reviewed build differs by about 89.3°. Use separate body and aim directions in the fixture.

## Step 2 — Align aim through turns and cover

- Make the rendered reticle, preview, and accepted throw use a consistent aim sample. Define how mouse input, fixed-step records, camera rendering, and the release sample line up when a render frame has zero or multiple simulation steps.
- Keep the robot’s eased turn and the existing aim-relative movement. Preserve the duel shoulder framing and boom collision. A shortened boom may move the camera origin, and the actual hand, blade, and arena still govern reach and obstruction.
- Keep the server authoritative and preserve the frozen throw sample across batched resends. Preserve solo practice and the experimental Q view. Leave touch input for Phase 6.

## Step 3 — Verify and close Phase 5

- Cover fast yaw and pitch changes, full and shortened boom, and a charged release during a turn. Require the rendered center ray and the preview and release aim to agree within the existing input quantization. Preserve crate interception, high and low cuts, the server view bound, and batched-throw ordering.
- Run the camera, duel combat, injury, item-impact, pickup, and throw specs, then `python tools/check.py` and `git diff --check`. Update `HANDOFF.md` with the before-and-after ray error, the aim sampling rule, and the results.

**Founder Studio check — 10 min, once at the end.** In a two-client duel, set throw power, turn quickly, and release while the body is still turning. Repeat while changing pitch and near the crate or wall. Confirm that the preview and release follow the visible aim, cover still blocks contact, and the camera returns smoothly when clear. Check high and low cuts on a moving fighter, then fall, get up, and toggle Q. **Wait for Phase 5 approval before starting Phase 6’s two-thumb controls.**
