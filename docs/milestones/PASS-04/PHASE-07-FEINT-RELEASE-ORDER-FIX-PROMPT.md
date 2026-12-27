Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force — Phase 7 follow-up: Preserve feint and release order

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort**. Agent 1 owns input ordering and swing integration. Agent 2 owns regression tests and the handoff. Agree on the action contract, give each file one owner, and review the integrated result.

Work in `kasotoru/Shear-Force`. Fetch `origin/codex/pass-04-phase-07-feint-release-order-fix-prompt`. The exact starting commit is **`3ce6a50ca238e3d49cf5badaea63a09eb414deba`**, the parent of the prompt commit on that branch. Verify the SHA and read the Phase 7 section of `HANDOFF.md`. Use the matching local checkout or an isolated worktree. Preserve unrelated work and assets.

**Run all three steps automatically in order. Ask for Founder Studio approval once, at the end of Phase 7.** Report changes, commands and results, scoped Studio observations, and the timed check. If this pass is on track to exceed **20% of the current prompt’s available usage**, stop at the nearest safe checkpoint and briefly report the usage drivers, what is complete, what remains, and where to resume. Use the actual meter when available and label any estimate.

## Step 1 — Reproduce both input orders

- While a cut is Held, press Throw Prep and then lift Attack before the next fixed step. The current client queues both `pendingFeint` and `pendingPrimaryUp`. The record processes release first and the cut enters Windup. Repeat with Attack released first. The current path treats both orders alike.
- Use the production edge path in the regression. The existing same-record spec covers release followed by feint. Add the inverse order, including a frame with no simulation step between callbacks.

## Step 2 — Preserve the commitment boundary

- For the same held attack, a deliberate feint received before release should cancel the preparation, enter the existing lowering recovery, and start no cut or charge. A release received first should commit the cut. Handle both mouse and touch callbacks before their order is lost in the fixed-step flags. Keep the existing server behavior for a late cancel after commitment.
- Prefer the existing input record format if the client can send the correct intent unambiguously. Preserve throw priority, focus and touch interruption behavior, injury restrictions, recovery tuning, one contact per swing, and frozen throw samples.

## Step 3 — Verify and close Phase 7

- Run tests for both input orders in one tick and across ticks, tap and hold, touch cancellation, focus loss, recovery, delayed and duplicate records, and a set-power throw. Verify prediction and server agree. Run the focused swing, duel combat, touch, and throw specs, then `python tools/check.py` and `git diff --check`. Update `HANDOFF.md` with the before-and-after behavior and results.

**Founder Studio check — 8 min, once at the end.** In a two-client duel, cancel just before lifting Attack, then reverse the order. Repeat on touch if available. Compare quick and committed misses, punish committed recovery, and verify a set-power throw still takes priority. **Wait for Phase 7 approval before starting Phase 8’s reach, hilt contact, and cover tuning.**
