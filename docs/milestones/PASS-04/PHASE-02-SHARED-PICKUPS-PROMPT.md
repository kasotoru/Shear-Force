Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Claude implementation prompt — Shear-Force Pass 4, Phase 2 — Shared sword and rock pickups

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort** for this phase. Delegate implementation and offline checks, coordinate shared interfaces, and review the integrated output.

## 1. Baseline and approval

- Work in `kasotoru/Shear-Force`. Fetch `origin/claude/pass-04-two-player-duel` and `origin/codex/pass-04-phase-02-pickups-prompt`. The exact Studio-approved reconnect baseline is `a810e5f32ebd69c1afbc7002220068a13f77ffa3` (`a810e5f`). Start from that commit. If the duel branch already points there, continue on it. If it has moved, use a separate worktree based on the pinned commit and preserve existing work. Copy only `docs/milestones/PASS-04/PHASE-02-SHARED-PICKUPS-PROMPT.md` from the prompt branch. Read `HANDOFF.md` and Phase 2 of `docs/milestones/PASS-04/PROMPT.md`.
- Implement shared pickups and throwing for the duel. Use the existing `Workspace.ShearForceSword` and `Workspace.ShearForceRock`, the existing arena, and the Pass 2 mouse controls. Keep the solo practice path available. Sword hits, thrown-item damage, shove, dodge, and rematches are later work.
- If this pass is on track to exceed **20% of the current prompt's available usage**, stop at the nearest safe checkpoint. Report what drove the usage, what is complete, what remains, and where to resume. Use the actual usage meter if available and label any estimate.

## 2. Delegate server ownership and client presentation

**Sonnet agent 1 — Server item state, action handling, and offline specs**

- Use one server-owned pool for the sword and rock. Give each fighter an independent held-item and throw-charge state. Reuse the existing pickup and `ItemFlight` rules where possible. Process competing pickup requests against current server state so the same item can have one owner only.
- Check pickup reach, obstruction, current item state, and fighter eligibility on the server. Tie actions to the current fighter assignment and make each action apply once. A duplicate request, delayed request from a previous occupant, or movement rebase must not pick up or throw a second time.
- The server determines charge timing, accepted launch, flight, impacts, settling, and out-of-bounds return. On a fall or disconnect, use the last valid held pose and velocity to drop the item once and clear charge. The other fighter can pick it up after it settles. Keep one live instance of each authored asset.
- Add offline cases for simultaneous pickup, both fighters holding and charging different items, a throw and retrieval, a fall or disconnect mid-charge, and stale or duplicate actions after a rejoin or rebase.

**Sonnet agent 2 — Duel controls, item views, and trajectory preview**

- Wire **E** to pick up, **right mouse** to charge or set power, and **left mouse** to throw when power is pending. Preserve cancel behavior, both camera views, and local input responsiveness.
- Show a pickup cue when the item is eligible. Display held and thrown items from server-confirmed state. Display both fighters' held items on the correct hands. Reuse the existing launch and flight math for a responsive local trajectory preview and clear it when a throw is confirmed, canceled, or invalidated. The server resolves all ownership and impacts.
- Agree on action and snapshot fields with agent 1 before editing. Give agent 1 the client-state regression cases that belong in the shared spec. Keep file ownership distinct.

## 3. Integrate and stop

Review the two agents' work together. Run focused pickup, throw, charge, interruption, and duel specs. Include the hitch and reconnect regressions. Run `python tools/check.py` and `git diff --check`. Update `HANDOFF.md` with changed paths, exact commands and results, any tuning decisions, and the remaining Founder checks. If you run a scoped Studio playtest, record what you observed.

**Founder Studio check — 8 min.** In a two-client duel, race for the sword and press E on both clients. Confirm there is one sword and one holder. Have the other fighter pick up the rock, then set different throw powers on both clients. Throw and retrieve each item with the opposite fighter. Fall while charging, then repeat by disconnecting a holder. Both views should agree on the drop, charge should clear, and each item should still exist exactly once. Rejoin and verify the returning fighter starts with empty hands and can pick up normally.

**Stop and report. Wait for explicit Founder approval before starting duel hits, shoves, or dodges.**
