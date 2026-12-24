Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Claude implementation prompt — Shear-Force Pass 4, Fix Phase 2 — Replicate opponent aim

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort** for this fix phase. Delegate the implementation and offline checks. Coordinate the interfaces, review the integrated output, and report to the Founder.

## Baseline and phase gate

- Work in `kasotoru/Shear-Force`. Fetch `origin/claude/pass-04-two-player-duel` and `origin/codex/pass-04-phase-02-aim-prompt`. Start from the exact reviewed hitch-fix commit `3c47b9152d93b068a6eec66666a2df08c1b71e94` (`3c47b91`). Verify the starting commit and copy only `docs/milestones/PASS-04/PHASE-02-AIM-PROMPT.md` from the prompt branch. Preserve local work. Read `HANDOFF.md` and the Fix Phase 2 section of `docs/milestones/PASS-04/PHASE-01-FIX-PROMPT.md` on `origin/codex/pass-04-phase-01-fix-prompt` if that file is absent locally.
- Begin when the Founder explicitly approves moving to Fix Phase 2. The hitch fix passed offline review. Preserve its correction generations, input acknowledgment, and replay behavior. Stop for Founder approval after opponent aim replication. The full regression phase and shared pickups come later.
- If this pass is on track to exceed **20% of the current prompt's available usage**, stop at the nearest safe checkpoint. Report what drove the usage, what is complete, what remains, and where to resume. Use the actual usage meter if available and label any estimate.

## 1. Delegate accepted aim and pose encoding

Assign the first Sonnet agent `DuelSession`, `DuelNet`, and the duel spec. Trace accepted aim yaw and pitch from the server-consumed input. Carry both through opponent pose snapshots, alongside body facing. Use the last accepted aim during neutral input and initialize aim correctly for a new fighter in a reused slot.

Define the pose fields with the second agent before editing. Add offline coverage for aim round-trip, a stationary fighter looking up and down, slot reuse, and packet size when both fighters are down or getting up. Run the existing hitch cases again.

## 2. Delegate interpolation and rendering

Assign the second Sonnet agent `PoseBuffer` and `Duel.luau`. Interpolate replicated aim with the opponent's pose, taking the short path across yaw wrap. Feed it into the existing `RobotView` head and waist articulation, using the current joint limits. An opponent should visibly look up and down while the fighter stands still. Each player's camera and local aim stay responsive.

Give the first agent the interpolation cases to add to the duel spec so both agents have clear file ownership. Cover yaw wrap and confirm a replacement fighter never inherits the prior occupant's aim.

## 3. Integrate and stop

Review the two agents' work together. Run focused duel and posture specs, the relevant Rojo and static checks, and `git diff --check`. Report changed paths, exact commands and results, packet size, and any remaining gaps. Update `HANDOFF.md`. If you run a scoped Studio playtest, record what you observed. Keep Founder verification pending until the Founder reports it.

**Founder Studio check — 4 min.** Open a two-client duel. On one client, stand still and aim up, down, and across the shoulder. Watch from the other client. Swap roles, toggle Q, and repeat while jogging. The observer should see the opponent's head and torso track smoothly, and both cameras should keep following their own fighter. If time allows, reconnect one client and confirm the new fighter starts with its own aim.

**Stop and report. Wait for explicit Founder approval before starting Fix Phase 3.**
