Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force Pass 4, Phase 3 — Duel sword hits, shoves, and dodges

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort**. Agent 1 owns server simulation and shared combat rules. Agent 2 owns client input, presentation, and offline specs. Agree on the input, pose, and event contracts first. Assign one owner per file, parallelize independent work only within the approved phase, and review the integrated results yourself.

Work in `kasotoru/Shear-Force`. Fetch `origin/claude/pass-04-two-player-duel` and `origin/codex/pass-04-phase-03-duel-combat-prompt`. The exact Founder-approved baseline is **`b195713c02fee717b4cb604075291f583867d89e`** (`b195713`) on the duel branch. Verify the commit and read `HANDOFF.md`, the Phase 3 section of `docs/milestones/PASS-04/PROMPT.md`, and `docs/milestones/PASS-04/PHASE-03-DUEL-COMBAT-PROMPT.md` from the prompt branch. The Founder approved the batched-throw fix in Studio. If Phase A work is already in progress, review it against this baseline and continue it in place. Use a separate worktree at the pinned commit for a clean start or comparison. Preserve local changes and untracked assets. If serving, use `rojo serve default.project.json --port 34872`.

Start with Phase A only. **At each stop, report what changed, offline commands and results, any scoped Studio observations, and the timed Founder check. Wait for explicit approval before starting the next phase.** Label source and build checks STATIC and executed specs SCRIPT-RUNTIME. If this pass is on track to exceed **20% of the current prompt’s available usage**, stop at the nearest safe checkpoint and briefly report the usage drivers, what’s complete, what remains, and where to resume. Use the actual meter if available and label any estimate.

## Phase A — Authoritative sword contact

- Reuse the Pass 3 `Swing`, `Strike`, `Damage`, and `PlayerInjury` rules. Adapt their practice-specific dependencies where needed. Drive sword windup, active contact, and recovery from accepted input. Preserve left-click tap and hold for cuts and give a pending throw priority over a cut.
- Derive all six live hit regions from the authoritative fighter pose and shared rig geometry. The server resolves the swept blade’s first contact against arena geometry or the opponent, including an arm shielding the torso. Preserve one outcome per swing and clean versus glance. Resolve contact against both fighters at a consistent simulation time, including when a fighter processes several queued inputs in one server update. Check that swapping fighter slots does not change equivalent outcomes.
- Replicate swing and impact cues to both clients. Add offline coverage for a moving opponent, high and low aim, crate interception, arm shielding, duplicate input, and conflicting cut and throw inputs.

**Founder Studio check — 5 min.** With two clients, land high and low cuts on a moving opponent, swing through the crate’s edge, and use left click with throw power set. Check that both views agree on contacts and the charged click throws once. **Stop and wait.**

## Phase B — Component damage and item consequences

- Apply the existing Pass 3 thresholds and injury effects on the server. Replicate broken regions and movement consequences. Verify that one surviving arm can still fight and that leg loss preserves the existing hop and crawl behavior.
- Break the holding arm during a charge or windup. Cancel the interrupted action, drop the weapon exactly once, and let either eligible fighter retrieve it after it settles. A head or torso break disables the fighter and exposes the terminal state for the later round lifecycle. Keep ordinary falls recoverable and practice damage controls scoped to solo.
- Add offline cases for repeated contact, a broken grip during charge, retrieval after the drop, and terminal damage. Preserve the batched-throw regressions.

**Founder Studio check — 6 min.** Break the sword holder’s gripping arm mid-charge, retrieve the sword with the other client, then check leg loss and a head or torso break. Confirm both clients agree on the drop and visible injuries. **Stop and wait.**

## Phase C — Shove and dodge

- Prototype **F to shove**. Validate range, facing, crate obstruction, stance, and cooldown on the server. Apply an accepted shove through the existing balance response.
- Use **Space to dodge while upright and to request get-up while fallen**. Make the dodge a short directional step with recovery and no invulnerability. Apply existing injury limits. Route each press to one action from the authoritative stance and verify that repeat, stale, and conflicting inputs cannot bypass the limits.
- Run the focused duel and combat regressions, `python tools/check.py`, and `git diff --check`. Update `HANDOFF.md` with bindings, tuning, and verification. Keep throws as retrievable, non-damaging props. Defer rematches and round flow to Pass 4 Phase 4.

**Founder Studio check — 7 min.** Shove in range, out of range, and across the crate. Dodge upright, then confirm Space still gets a fallen fighter up. Finish with one sword exchange and one charged throw to check that the new actions coexist. **Stop and wait for approval before starting rematches.**
