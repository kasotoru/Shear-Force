Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force Pass 4, Phase A follow-up — Implement the split catch-up fix

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort**. Agent 1 owns the server combat timeline and pending-sweep logic. Agent 2 owns the packet-codec regressions and offline verification. Agree on the timeline contract before editing, assign one owner per file, and review the integrated output.

Work in `kasotoru/Shear-Force`. Fetch `origin/claude/pass-04-two-player-duel` and `origin/codex/pass-04-phase-a-split-catch-up-phase-02-prompt`. The exact starting commit is **`0762f656caaddee795181fd1c9edf5ab58d3d300`** on the duel branch. It contains the reviewed split-delivery fixture and `poseSeq` diagnostics in `tests/spec/duelcombat.spec.luau` and `src/shared/DuelSession.luau`. Verify the commit and read both files and `HANDOFF.md`. Use a separate worktree at the pinned commit for a clean start or comparison. Preserve unrelated work and assets. Resume at Phase 2 once the Founder approves the Phase 1 gate. The reproduction is complete.

**At each stop, report what changed, offline commands and results, any scoped Studio observations, and the timed Founder check. Wait for explicit approval before advancing.** If the pass is on track to exceed **20% of the current prompt’s available usage**, stop at the nearest safe checkpoint. Briefly report what drove the usage, what is complete, what remains, and where to resume. Use the actual meter if available and label any estimate.

## Phase 2 — Fix the combat timeline across split delivery

- Give accepted records stable combat times across different batch sizes. The current scheduler anchors each update’s last processed record to that update’s time. In the 6/16 split it stamps defender record 47 at the time of attacker record 61. Replace that behavior for contact timing with a stable mapping onto a shared simulation timeline. Account for fighters starting at different times, neutral steps, and rebases.
- Finalize a pending sweep once the defender’s history covers its simulation time. A later snapshot alone cannot establish coverage across a gap. Process eligible catch-up steps before taking the bounded deadline fallback. Preserve earliest contact, one final cue, and cleanup on disconnect, rebase, or reassignment. Keep movement, pickups, and throwing responsive.
- Replace `REQUIRE_SPLIT_DEFENDER_MATCH = false` and the known-gap branch with permanent assertions. The 2/20 split, 6/16 split, and overlapping resend must each match smooth delivery on target, region, clean or glance, attack record, and contact point within `0.001` studs. In this synchronized fixture, assert that the selected defender record also matches smooth delivery. Preserve the single-burst, one-step boundary, stale-deadline, and slot-symmetry cases.

**Founder Studio check — 6 min.** Alternate attackers while the defender strafes. Confirm both views agree on contacts and show one cue per cut. Check that movement, pickups, and charged throws stay responsive. Use the offline fixture for the exact packet splits. **Stop and wait.**

## Phase 3 — Verify and hand off

- Run the focused duel combat, movement, pickup, and throw specs, then `python tools/check.py` and `git diff --check`. Confirm crate interception, arm shielding, and batched throws still pass.
- Update `HANDOFF.md` with the before-and-after results for both splits and the overlapping resend, the timeline and fallback rules, and the verification results. Keep this follow-up scoped to contact timing and cues.

**Founder Studio check — 5 min.** Try high and low cuts against a moving opponent, a cut stopped by the crate, and a charged left-click throw. Confirm both clients agree on contacts and the charged click throws once. **Stop and wait for approval before starting Phase B limb damage.**
