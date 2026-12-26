Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force — Phase 6 follow-up: Fit the two-thumb controls to phone viewports

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort**. Agent 1 owns layout and touch integration. Agent 2 owns the geometry and gesture regressions, offline checks, and handoff. Agree on the layout contract first and give each file one owner. Review the integrated result.

Work in `kasotoru/Shear-Force`. Fetch `origin/codex/pass-04-phase-06-responsive-touch-fix-prompt`. The exact starting commit is **`e5fdfebda3d1e8841764a1f5e3e89f5add043873`**, the parent of the prompt commit on that branch. Verify the commit and use an isolated worktree or continue from the matching local checkout. Read the Phase 6 section of `HANDOFF.md`. Preserve unrelated work and assets.

**Run all three steps automatically in order. Ask for Founder Studio approval once, at the end of Phase 6.** Report changes, commands and results, any scoped Studio observations, and the timed check. If this pass is on track to exceed **20% of the current prompt’s available usage**, stop at the nearest safe checkpoint and briefly report the usage drivers, what is complete, what remains, and where to resume. Use the actual meter when available and label any estimate.

## Step 1 — Reproduce the viewport failure

- Use the actual layout math in `TouchControls.luau` and `Tuning.Touch`. At 390 × 844, Throw Prep spans x = −99.5 to 69.3 px, Interact starts at x = −36.2 px, and Attack overlaps the movement zone. At 600 × 800, Throw Prep and Interact also intrude into the movement zone. The 844 × 390 landscape layout keeps these controls on-screen.
- Add an offline regression that exercises production layout math for those sizes. Include a safe-area inset and a viewport resize during an active gesture.

## Step 2 — Keep visuals and hit targets in the same usable area

- Fit the button arc to the available width and height. Keep active buttons fully visible, separately tappable, and clear of the movement stick, central reticle, and charge meter. Give the aim region enough space to drag and preserve aiming while holding Attack or Throw Prep. Keep the intended landscape layout where it works.
- Use the same coordinate space and safe-area bounds for drawing and hit testing. Preserve finger ownership across drags and define a clean reset if a resize invalidates an active gesture. Preserve quick and committed cuts, set-power throws, pickup, contextual recovery, and existing desktop bindings.
- Keep this follow-up scoped to the touch layout and its integration. Preserve the same-frame camera sample and frozen throw resends.

## Step 3 — Verify and close Phase 6

- Test movement plus aim, held-button drag, touch cancellation, and switching to mouse. Verify that controls fit, draw and hit-test in the same place, and route each action once. Rerun the release-sample, camera, touch, duel input, and batched-throw specs, then `python tools/check.py` and `git diff --check`.
- Update `HANDOFF.md` with tested viewport sizes, results, and remaining device observations. Distinguish offline geometry checks, Studio emulation, and real-phone results.

**Founder Studio and phone check — 12–15 min, once at the end.** In a two-client duel, check narrow and wide layouts in the Device Emulator. Move and aim together, hold and drag Attack, set throw power and release beside cover, pick up an item, and use Recover. Rotate or resize between exchanges and switch back to mouse. Repeat on a real phone if available and record that result separately. **Wait for Phase 6 approval before starting Phase 7’s commitment and spacing work.**
