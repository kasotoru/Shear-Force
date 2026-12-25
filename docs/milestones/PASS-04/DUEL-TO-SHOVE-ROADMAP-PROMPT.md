Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force — From reliable duel contact to shove and balance

You are the **Opus 5.5 orchestrator**. Delegate implementation, tests, and handoff updates to **Sonnet 5.5 agents at medium effort**, with **at most five active at once**. Use only the agents the current phase needs. Assign one owner per file, agree on shared interfaces before editing, and sequence dependent work. You own scope, integration review, the decision to playtest, and the Founder report.

Use these ownership areas across the run:

1. Server contact, damage, and item authority.
2. Movement, injury, and balance.
3. Client feedback, camera, and presentation.
4. Mouse and touch input.
5. Offline regressions and handoff documentation.

Work in `kasotoru/Shear-Force`. Fetch `origin/claude/pass-04-two-player-duel` and `origin/codex/pass-04-duel-to-shove-roadmap-prompt`. The exact starting commit is **`5ebe96a9f52438f094e3e7a30a74e9cc5657a513`** on the duel branch. It contains the split catch-up implementation and its regressions. Verify the commit, read `HANDOFF.md` and the Pass 4 Phase A and B requirements, and preserve local work and assets. Use a separate worktree at the pinned commit for a clean start or comparison. The development order here supersedes the earlier shove-and-dodge sequence.

**Start with Phase 1 only. After each phase, stop all delegated work and wait for explicit Founder approval.** Report what changed, test commands and results, any scoped Studio observations, and the timed Founder check. Keep handoff notes short and current so the next phase can resume from them. If any one pass is on track to exceed **20% of the current prompt’s available usage**, stop at the nearest safe checkpoint. Report what drove the usage, what is complete, what remains, and where to resume. Use the actual meter when available and label any estimate.

## Task 1 — Close sword contact and multiplayer limb damage

### Phase 1 — Verify the contact timeline

Run the duel combat, movement, pickup, and throw specs, then `python tools/check.py` and `git diff --check`. Confirm that smooth delivery, single-batch delay, both split cases, and overlapping resends agree. Check the stale deadline and assignment cleanup paths. Address any contact regression within this phase. Record the verified baseline, timing rules, and fallback in `HANDOFF.md`.

**Founder Studio check — 5 min.** In a two-client duel, land high and low cuts on a moving fighter, strike the crate, and left-click with throw power set. Confirm both views agree and the charged click throws exactly once. **Stop and wait.**

### Phase 2 — Apply authoritative limb damage

Feed each final sword contact into the existing Pass 3 `Damage` and `PlayerInjury` rules once. Reuse the six-region thresholds and clean versus glance outcomes. Arena contacts produce feedback without fighter damage. Broken regions stop intercepting cuts.

Losing the gripping arm interrupts the pending action and drops the item once. Preserve surviving-arm use, one-leg hopping, and two-leg crawling. Head or torso destruction disables the fighter. Ordinary falls remain recoverable. Add offline cases for deferred or duplicate contacts, grip loss mid-charge, retrieval, leg loss, and terminal damage. Keep thrown rocks as physical props at this gate.

**Founder Studio check — 6 min.** Break a grip during a charge and retrieve the weapon with the other client. Check leg loss, ordinary fall recovery, and a terminal hit. **Stop and wait.**

### Phase 3 — Verify replicated injury and equipment state

Confirm that both clients show the same impact, broken region, held item, and movement consequence. A reconnecting client should receive the current injuries and item ownership. Keep practice-only damage controls scoped to solo practice. Run the relevant specs and full offline check again, then record the verified state in `HANDOFF.md`.

**Founder Studio check — 8 min.** Play brief exchanges from both clients. Check that each player can explain what hit them, why the weapon dropped, and how the injury changed their options. Reconnect one client mid-duel and check its view of both fighters and the shared items. **Stop and wait.**

## Task 2 — Make the dependable duel readable on mouse and touch

### Phase 4 — Distinguish cuts and rock impacts

Make windup, active contact, and recovery distinguishable at normal play speed. Use the existing authoritative contact and item state for feedback. Give rock impacts a clear cue and verify that each physical impact produces one authoritative outcome rather than duplicate reactions on the two clients. Rock interruption tuning belongs to Task 3.

**Founder Studio check — 6 min.** Watch a quick cut, a committed cut, a crate-stopped cut, and a rock impact from each client. Identify when the attacker is committed and when they can act again. **Stop and wait.**

### Phase 5 — Establish the third-person combat camera

Tune a moderately pulled-back third-person view so the player can see their stance, injuries, held item, nearby opponent, and swing clearance. Have the fighter face the aiming direction during combat. Keep the crosshair useful for intent while the hand, blade, and nearby geometry govern physical reach. Make cover interception readable at close range. Keep first person experimental.

**Founder Studio check — 7 min.** Circle the crate, aim high and low, fight at close range, and throw past cover. Check that the camera shows what blocked the action and gives enough space to read the opponent. **Stop and wait.**

### Phase 6 — Prototype the two-thumb layout

Map move and aim, tap/hold Attack, throw preparation, Interact, and contextual Recover to touch. Reserve one action for the later shove. Keep the same gameplay intent across mouse and touch. Test aiming while holding Attack and charging, setting power, adjusting aim, then releasing a throw. If sprint needs a touch affordance, prototype a stick threshold or toggle. Keep dedicated dodge, block, parry, catch, and attack-direction buttons deferred.

**Founder Studio and phone check — 10–15 min.** Run a short two-client duel with movement, cuts, throws, gear loss, and a reconnect. On a real phone if available, test both hold-to-aim and set-power throwing. Record any gesture conflict and whether players can explain what hit them. Mark real-device testing pending if hardware is unavailable. **Stop and wait.**

## Task 3 — Make commitment and spacing matter

### Phase 7 — Tune quick cuts, committed cuts, and cancellation

Give quick cuts short commitment and modest disruption. Give committed cuts greater consequence and a readable recovery opening. Establish a clear point before which a player can cancel preparation using the existing controls. Preserve throw priority and the Phase A timing guarantees.

**Founder Studio check — 7 min.** Compare repeated quick cuts with a committed cut. Try cancelling on both sides of the commitment point, then bait a miss and counter during recovery. **Stop and wait.**

### Phase 8 — Tune reach, hilt contact, and cover

Reduce the effectiveness of contact close to the hilt. Keep contact volumes broad enough to read from the combat camera. Let scenery stop a swing and produce recognizable recovery feedback. Preserve first contact and one outcome per cut.

**Founder Studio check — 8 min.** Compare close pressure with sword reach in open space, then repeat around the crate. Check that players can tell when they crowded the swing or struck cover. **Stop and wait.**

### Phase 9 — Give the rock a situational interruption

Tune rock throws to interrupt exposed preparation in a readable window. Define which states can be interrupted and keep a committed attack from becoming trivially suppressible. Verify on the server that one rock impact can produce at most one interruption for the same contact. Keep pickup, throw preparation, and retrieval useful throughout the exchange.

**Founder Studio check — 10 min.** Play rock versus sword approaches, close sword pressure, and fights around the crate. Test repeated quick cuts and repeated rock throws. Approve when neither pattern dominates and both players can recognize a counterattack opportunity. **Stop and wait.**

## Task 4 — Add shove and situational balance

### Phase 10 — Add one server-validated shove

Add a short-range shove with one dedicated action on mouse and touch. Use **F** on keyboard and the reserved touch action. Validate range, facing, cover, stance, cooldown, and duplicate input on the server. An empty-handed player should be able to shove. Start with modest displacement against a stable opponent and leave automatic disarming deferred. Keep Space for get-up.

**Founder Studio check — 7 min.** Try an empty-handed shove in range, out of range, and across the crate. Repeat near a dropped item and check that either fighter can contest the pickup afterward. **Stop and wait.**

### Phase 11 — Tune balance and recovery under pressure

Feed shove into the existing balance response. Give sideways contact against a moving fighter and a shove during committed recovery stronger effects than a shove against a stable fighter. Read imbalance through posture and movement. Limit repeated stagger so fighters can recover and make another decision. Test repeat pressure offline and in the two-client duel.

**Founder Studio check — 10 min.** Compare stable, moving, and recovering targets. Try repeated shoves near pickups and cover. Check that shove creates an opening and that a prepared opponent can answer it. **Stop and wait.**

### Phase 12 — Prove the sword–rock–shove matchup

Run the full offline checks and close the handoff. Test whether sword, rock, movement, cover, and shove support baiting, rushdown, harassment, scavenging, and counterattacks. Compare mouse and touch where available. Record which tactics worked, which dominated, and which outcomes players could explain.

If the matchup clears the Founder gate, the next roadmap slice is **directional held-sword interception against incoming rocks**. Active-swing deflection follows once interception is readable and useful. Additional weapons, dedicated dodge, and broader destruction stay deferred.

**Founder Studio check — 12–15 min.** Alternate sword, rock, and empty-handed openings. Play around open space, the crate, and dropped gear. Watch whether fighters adapt and can recover after a mistake. **Stop and wait for approval before starting interception.**
