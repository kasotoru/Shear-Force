Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Claude implementation prompt — Shear-Force Pass 4, Phase 2 follow-up — Throw ordering and cancellation

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort**. Delegate implementation and offline checks, coordinate shared input fields, and review the integrated output.

## 1. Baseline and scope

- Work in `kasotoru/Shear-Force`. Fetch `origin/claude/pass-04-two-player-duel` and `origin/codex/pass-04-phase-02-throw-fix-prompt`. Start from the exact reviewed Phase 2 commit `0a17170a79927d933ec1b591fccbacda0968ce1e` (`0a17170`). Verify the starting commit and copy only `docs/milestones/PASS-04/PHASE-02-THROW-FIX-PROMPT.md` from the prompt branch. Use a separate worktree if needed to preserve local work. Read `HANDOFF.md` and the shared-pickup brief on `origin/codex/pass-04-phase-02-pickups-prompt`.
- Fix the two cases below. Preserve single ownership, independent charges, preview and flight, drop on fall or disconnect, movement recovery, reconnect handling, and solo practice. Leave hits, shoves, dodges, and rematches for later phases.
- If this pass is on track to exceed **20% of the current prompt's available usage**, stop at the nearest safe checkpoint. Briefly report what drove the usage, what is complete, what remains, and where to resume. Use the actual usage meter if available and label any estimate.

## 2. Delegate the fixes

**Sonnet agent 1 — Order launch samples by input sequence**

- Own `DuelSession.luau` and server-side duel item coverage. The review delivered the same two adjacent input packets in both orders. The earlier packet and the throw packet had different, in-bounds hand samples. Reversing their arrival changed the launch origin by 0.602 studs because `takeHold` replaced the latest report before the queued throw ran.
- Associate the launch sample with the throw record or an explicitly defined sequence-matched sample. Duplicate and out-of-order packets must not replace the sample selected for that throw. Resending a throw record must retain the same sample even if the player has since moved the camera. Keep the existing server checks and use a consistent fallback if a sample is unavailable or invalid.
- Add an offline test that compares launch origin, direction, and charge for the same records delivered in order, reversed, and duplicated. Include a correction or rejoin case to verify that an old sample cannot carry into a different held item or fighter assignment.

**Sonnet agent 2 — Make cancellation win over queued input**

- Own the duel client's input and preview path in `Duel.luau`. The review traced a left-click queued while charging, followed by M before the next fixed step. The current cancellation emits a power release while leaving the throw queued. The shared hand logic accepts both and throws.
- Clear queued throw and charge edges when the cursor is freed or focus is lost. Give cancellation precedence if it shares a simulation step with a throw or charge edge. Verify that starting a charge and freeing the cursor before the next step cannot leave a hidden charge active. A fresh charge after returning to the game should start at zero. Preserve the normal right-click tap, hold, release, and cancel gestures.
- Agree on any `DuelNet` or `DuelItems` changes with agent 1 before editing. Assign one owner per shared file. Test the actual edge-building path or an extracted helper so the regression covers the ordering that produced the bug.

## 3. Integrate and stop

Run the focused duel, duel item, charge, throw, and interruption specs. Include the hitch and reconnect regressions. Run `python tools/check.py` and `git diff --check`. Update `HANDOFF.md` with the before-and-after results for both bugs, exact commands, and any remaining Studio checks. If you run a scoped Studio playtest, record what you observed.

**Founder Studio check — 8 min.** In a two-client duel, race for the sword and confirm one holder. Let the other fighter take the rock. Charge while moving and turning, throw, and compare the preview with the launch and first impact. Then charge and press M or switch focus before releasing. Verify the item stays held, the preview clears, and a fresh charge starts at zero. Repeat a fall and a disconnect while charging. Each item should drop once and be retrievable by the other fighter.

**Stop and report. Wait for explicit Founder approval before starting duel hits, shoves, or dodges.**
