Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force — Preserve rock impact cues across fighter reassignment

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort**. Agent 1 owns client impact tracking and any required target identity changes. Agent 2 owns the offline reproduction, regression tests, and handoff. Agree on the contract, assign one owner per file, and review the integrated output.

Work in `kasotoru/Shear-Force`. Fetch `origin/claude/pass-04-two-player-duel` and `origin/codex/pass-04-fighter-reassignment-cue-fix-prompt`. The exact reviewed Phase 4 closure is **`34c2bacc4e57e3bdef54b5e16b9c3d084bceba91`** on the duel branch. Verify the starting commit and read the Phase 4 closure in `HANDOFF.md`. Use a separate worktree at the pinned commit for a clean start or comparison. Preserve unrelated edits and assets.

**Start with Phase 1 only. Stop after each phase and wait for explicit Founder approval.** Report changes, commands and results, scoped Studio observations, and the timed Founder check. If this pass is on track to exceed **20% of the current prompt’s available usage**, stop at the nearest safe checkpoint. Briefly report what drove the usage, what is complete, what remains, and where to resume. Use the actual meter when available and label any estimate.

## Phase 1 — Reproduce the assignment reset

- Use the existing floor-then-foot fixture in `tests/spec/duelitemimpact.spec.luau`. Seed an active observer with a decoded pose before either impact. Apply the same impact cursor reset that `Duel.luau` uses on fighter reassignment, then deliver the decoded pose containing impact serials 1 and 2.
- Confirm the current behavior. A continuous observer draws `1,2`. The reassignment path draws neither and records serial 2, so the next snapshot cannot recover the cues. Trace both the local assignment message and the opponent slot change.

**Founder Studio check — 2 min.** With two clients, throw a rock into the floor near a fighter and identify the dust and fighter cues. Use the offline fixture for the exact reassignment timing. **Stop and wait.**

## Phase 2 — Preserve the observer’s impact cursor

- Keep per-item impact cursors for active observers across fighter assignment changes within the same duel session. Keep first-snapshot history suppression for a genuinely new observer. Preserve fighter-specific resets for sword cues, injuries, and poses.
- Keep world-space impact effects at their recorded points. Flash a fighter’s region only when the impact can be attributed to the same fighter assignment. A delayed impact must never flash the replacement in a reused slot. Keep any wire changes bounded.
- Test both assignment paths. Require fresh serials `1,2` to draw in order once for a continuing observer, older cues to stay suppressed, and a late observer to skip history. Preserve duplicate, reordered, and skipped-snapshot coverage.

**Founder Studio check — 6 min.** Keep one client connected while the other leaves and rejoins. Compare fresh rock cues before and after the change. Check that old impacts do not replay and the replacement fighter does not flash from a prior hit. **Stop and wait.**

## Phase 3 — Close Phase 4

- Run the duel combat, injury, replication, item-impact, pickup, and throw specs, then `python tools/check.py` and `git diff --check`. Confirm the terminal-hit, valid-trade, split catch-up, and batched-throw regressions still pass.
- Update `HANDOFF.md` with the before-and-after cue counts, assignment behavior, and verification results. Keep this follow-up scoped to cue handling.

**Founder Studio check — 8 min.** Watch a quick cut, a committed cut, a crate-stopped cut, a terminal hit, and a rock impact from both clients. Confirm the cut phases read clearly and the clients agree on impact cues. **Stop and wait for approval before starting Phase 5’s third-person combat camera.**
