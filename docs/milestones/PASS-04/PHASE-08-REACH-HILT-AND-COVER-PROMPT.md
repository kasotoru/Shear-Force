Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force — Phase 8: Sword reach, hilt contact, and cover

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort**. Agent 1 owns contact classification, recovery rules, and server integration. Agent 2 owns cue presentation, offline regressions, and handoff. Agree on the contact contract first, assign one owner per file, and review the integrated output.

Work in `kasotoru/Shear-Force`. Fetch `origin/codex/pass-04-phase-08-reach-hilt-and-cover-prompt`. The exact starting commit is **`5698f7798b39ac3897a856ff5e0e6d27ddfd31ef`**, the parent of the prompt commit on that branch. It includes the Founder-approved feint and release order fix. Verify the SHA and read the Phase 7 handoff and Phase 8 of the 12-phase roadmap. Use the matching local checkout or an isolated worktree. Preserve unrelated work and assets.

**Run all three steps automatically in order. Ask for Founder Studio approval once, at the end of Phase 8.** Report changes, commands and results, scoped Studio observations, and the timed check. If this pass is on track to exceed **20% of the current prompt’s available usage**, stop at the nearest safe checkpoint and briefly report the usage drivers, what is complete, what remains, and where to resume. Use the actual meter when available and label any estimate.

## Step 1 — Establish the spacing baseline

- Trace `Strike.firstContact`, the swing sweep, and server damage resolution. Record the contact distance along the blade, region, result, and recovery for three repeatable setups: crowded near the grip, normal sword reach, and a crate edge intercepting a cut.
- Use the existing broad body regions and sword geometry. Choose one tunable near-grip boundary and a simple consequence that makes crowding the swing matter. Use the current timings and bait-and-counter test as the comparison baseline.

## Step 2 — Tune hilt contact and cover

- Use the existing contact's distance along the blade to reduce the effectiveness of near-grip fighter hits. Keep normal blade contact on the existing clean/glance and limb-damage rules. A near-grip hit still consumes the swing's one contact, so it cannot turn into a second hit farther down the blade.
- Keep the crate and arena as authoritative first-contact blockers. Give a crate-stopped cut a readable impact and recovery using the existing cue and recovery paths. Match the authority and presentation for immediate and deferred contacts. Preserve arm shielding, the approved feint/release boundary, throw priority, and mouse and touch input.
- Keep the slice focused on spacing and cover. Rock interruption is Phase 9.

## Step 3 — Verify and close Phase 8

- Add offline cases for a crowded hit and a normal-reach hit, contacts on both sides of the near-grip threshold, and a crate intercept before a fighter. Check one result per swing, no damage through cover, and equivalent results for immediate and deferred contacts with matching poses. Verify recovery and cue agreement on both clients through the existing replication contract.
- Run the focused strike, swing, commitment, duel combat, injury, touch, and throw specs, then `python tools/check.py` and `git diff --check`. Update `HANDOFF.md` with the before-and-after spacing cases, tuning, and verification.

**Founder Studio check — 8 min, once at the end.** In a two-client duel, compare a crowded swing with a cut at normal reach, then repeat at the crate edge. Check that both players can tell when the hilt took the contact or cover stopped the blade, and recognize when the attacker is free again. Try one quick cut and one committed cut in each setup. **Wait for Phase 8 approval before starting Phase 9’s rock interruption.**
