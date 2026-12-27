Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force — Finish the sword, rock, and shove duel

You are the **Opus 5.5 orchestrator**. Use **three Sonnet 5.5 agents at medium effort**. Assign one agent the swing pose, HUD, and touch controls, one the authoritative throw, contact, and shove rules, and one offline tests and handoff. Agree on shared interfaces and one owner per file before parallel edits. Integrate and review each step before starting work that depends on it.

Repository: `kasotoru/Shear-Force`. **Start from `e6907aa3c9904adf70afb274b60d3b6731b6fff7`**, the reviewed Phase 8 implementation on this prompt branch. Verify the SHA and read `HANDOFF.md`. Base the gameplay work on that commit and preserve the Founder's local edits and assets.

Run Steps 1–5 in order without waiting for approval between steps. There is one Founder and Codex review at the end. If a pass is on track to exceed **20% of the current prompt's available usage**, stop at the nearest safe checkpoint. Report what drove the usage, what is complete, what remains, and where to resume. Use the actual meter when available and label any estimate.

## Step 1 — Close Phase 8 and tune throws

- Start by checking the Phase 8 regression suite. During review, an earlier committed torso smoke test hit the hilt zone where it expected a clean hit for 3 damage, and a terminal head-break scenario missed after backing off. Verify the pinned fixtures actually exercise blade reach and terminal recovery. If a failure remains, fix its cause and keep separate crowding coverage. Preserve crate interception and immediate/deferred agreement. The pinned snapshot passes 446 runtime assertions. Close the strict Luau error in the Phase 8 opponent HUD branch of `src/client/Duel.luau` and the three unused helpers in `tests/spec/reach.spec.luau`. The HUD change can remove the unreachable text path. Rerun the affected specs and static checks. Use LF checkout settings for StyLua.
- At the same reachable target and stance, increasing throw power must increase launch speed, reduce flight time, and flatten the arc. Compare arc height above the release-to-target line. Low power should still fall short predictably when the target is out of reach.
- At matched charge fractions and aim, the rock should travel faster on a flatter arc than the sword. It should also reach full charge sooner. Tune per-item data so a future hammer can charge more slowly and throw on a more pronounced arc. This build uses the existing sword and rock.
- Keep the preview and authoritative release on one trajectory model. Preserve the final aim sample, deterministic release ordering, cancellation, and scenery collision. Verify speed, flight time, arc height, and charge duration across representative low, mid, and full-power throws, plus preview/release agreement on mouse and touch.

## Step 2 — Fix the sword swing and clear the HUD

- Make quick and committed cuts sweep more horizontally. Keep aimed high and low cuts distinct, with readable windup, contact, and recovery. Let the elbow approach full extension through the active cut and bend naturally in windup and recovery.
- Resolve the shoulder, elbow, wrist, hand, and sword grip as one reachable chain for both arms. Check the existing path that solves for a reachable wrist but draws the forearm to the original target. Keep the hand clear of the forearm through the whole swing and honor injury-driven grip changes.
- Make the rendered cut and authoritative sweep agree on reach and timing. Recheck that crowded hilt contact deals zero damage and consumes the cut, and that crate cover intercepts a cut before it reaches the fighter behind it. Cover quick and committed cuts, both hands, and delayed contact.
- Remove routine swing text from the gameplay screen, including cut, committed, recovering, ready, hilt, and blocked callouts. Route any needed diagnostics to debug output. Keep the reticle, throw charge, pickup prompts, and visual impact feedback.

## Step 3 — Phase 9, add situational rock interruption

- Give a qualifying rock impact one server-authoritative interruption of exposed sword preparation. Define the interruptible window, strength threshold, and recovery behavior. A committed swing should be able to follow through under ordinary rock pressure.
- Check cover, delayed and duplicate impact delivery, injury and grip changes, and repeated rock throws. Preserve physical throw and pickup behavior. Show the interruption through pose and impact cues.

## Step 4 — Phases 10–11, add shove and balance response

- Add one short-range shove on **F** and the reserved touch action. Allow it empty-handed. Validate range, facing, cover, stance, cooldown, and duplicate requests on the server. Keep Space for get-up.
- Use the existing balance system. Give stable targets modest displacement and make sideways-moving or recovering targets easier to unbalance. Show the effect through posture and movement. Limit repeat stagger so players can recover and contest dropped gear. Keep automatic disarm and dedicated dodge outside this slice.
- Check both clients, repeated requests, blocked and out-of-range attempts, contested pickups, and touch layout on narrow screens.

## Step 5 — Phase 12, verify and freeze the review build

- Verify the sword, rock, and empty-handed matchup. Exercise feint and release order, hilt range, crate cover, limb damage and drops, throwing, interruption, shove recovery, and reconnect or rematch behavior where supported. Look for ways to bait, rush, harass, scavenge, and counter, and document any dominant loop.
- Run the focused specs, `python tools/check.py`, and `git diff --check`. Update `HANDOFF.md` with the changes, tuning values, check results, scoped Studio observations if any, and open issues. Commit a review candidate and report its full SHA and how the Founder and Codex can access it.
- **Founder Studio check (18 minutes).** Use two clients on the exact candidate. Spend 5 minutes comparing light and charged rock and sword throws at the same targets, including the preview and cover. Spend 5 minutes checking quick and committed sweeps, wrist and elbow alignment, close hilt contact, crate blocks, and HUD readability. Spend 6 minutes alternating sword, rock, and empty-handed approaches. Test interruption, stable and off-balance shoves, pickups, and repeat pressure. Use the last 2 minutes to spot-check touch layout and reconnect or rematch if available. Record device coverage and any failed scenarios.
- **Codex offline review.** Hand over the same candidate SHA, baseline, test results, and remaining issues for an independent review of throw and swing consistency, server authority, replication, and regressions. **Stop here. Wait for Founder sign-off and Codex's review before starting held-sword interception or active deflection.**
