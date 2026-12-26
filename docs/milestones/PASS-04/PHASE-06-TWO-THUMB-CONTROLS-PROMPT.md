Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force — Phase 6: Two-thumb duel controls

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort**. Agent 1 owns input, camera integration, and the touch layout. Agent 2 owns offline tests, desktop regression review, and the handoff. Agree on the input contract before editing, assign one owner per file, and review the integrated output.

Work in `kasotoru/Shear-Force`. Fetch `origin/claude/pass-04-two-player-duel` and `origin/codex/pass-04-phase-06-two-thumb-controls-prompt`. The exact starting commit is **`7315f88db7cabe1fd4a37a2b2f7948264a9f3d28`** on the duel branch. Verify the commit, read `HANDOFF.md` and the Phase 6 roadmap, and preserve unrelated work and assets. Use a separate worktree at the pinned commit for a clean start or comparison.

**Run all steps automatically in order. Ask for Founder Studio approval once, at the end of Phase 6.** Include changes, commands and results, scoped Studio observations, and the timed check in the final report. If this pass is on track to exceed **20% of the current prompt’s available usage**, stop at the nearest safe checkpoint. Briefly report what drove the usage, what is complete, what remains, and where to resume. Use the actual meter when available and label any estimate.

## Step 1 — Use one camera sample for throw release

- Close the remaining Phase 5 edge case before wiring touch Attack. `Duel.luau` can use the current tick’s yaw and pitch with the previous frame’s `previewReport` camera origin. Reproduce a fast turn and release on the same frame with different old and new camera positions. Compare the actual release aim point against the visible reticle ray. Include a shortened-boom case.
- Capture the camera origin and aim direction from the same sample. Define how a release is associated with that sample on frames with zero or multiple fixed steps. Keep the throw sample frozen across resends. Preserve server authority, physical obstruction, charge, and desktop behavior.

## Step 2 — Build the two-thumb layout

- Use the left thumb for aim-relative movement and a right-side drag area for camera aim. Feed touch aim through the same sampling path as mouse aim. Track finger ownership so movement and aiming work together and a drag crossing a button cannot activate it.
- Reuse the existing action paths. **Attack** taps for a quick cut or holds and releases for a committed cut. With throw power pending, Attack throws once. **Throw Prep** charges and sets power so players can adjust aim before throwing. Preserve the existing cancellation behavior. **Interact** picks up the indicated item. Show **Recover** when the current stance permits get-up. Reserve room for the later shove action.
- Prototype aiming by dragging the Attack finger while it stays held. Keep charge and set-power aim usable with two thumbs. If sprint needs a touch affordance, try a stick threshold or toggle. Keep dedicated dodge, block, parry, catch, and attack-direction buttons deferred.

## Step 3 — Test overlapping gestures and close the phase

- Cover movement plus aim, tap and hold Attack, aiming during the hold, set-power throws, and contextual recovery. Exercise finger cancellation, focus loss, reassignment, and switching between mouse and touch. Require each press or release to reach the existing action path once, with no stuck movement, swing, charge, or accidental throw.
- Verify that the layout leaves the reticle, trajectory preview, held item, and combat cues readable on phone-sized screens. Preserve desktop bindings, Q’s experimental first-person view, and solo practice behavior.
- Run the camera, input, duel combat, injury, item-impact, pickup, and throw specs, then `python tools/check.py` and `git diff --check`. Record the layout, the same-frame release regression, and any gesture limitations in `HANDOFF.md`. Distinguish emulator results from real-phone results.

**Founder Studio and phone check — 12–15 min, once at the end.** In a two-client duel, move and aim simultaneously, tap for a quick cut, aim while holding a committed cut, and set throw power before adjusting aim and releasing beside cover. Fall and use Recover, then switch to mouse and check the existing bindings. Repeat the two-thumb gestures on a real phone if available. Mark real-device testing pending if hardware is unavailable. **Wait for Phase 6 approval before starting Phase 7’s commitment and spacing work.**
