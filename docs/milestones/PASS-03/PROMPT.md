Edit on disk and keep Rojo on **34872**. **Do not use the Roblox Studio GUI, click Play, Run, or Start Server, or run a Studio playtest.** If a Studio-only change is needed, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Claude implementation prompt — Shear-Force Pass 3 — Sword hits and limb damage

You are Claude Code, the implementation engineer for **Shear-Force**. The Founder owns Studio verification, phase approval, and merge decisions.

## Start here

- Read the current `HANDOFF.md`, `README.md`, and the Pass 2 source. Fetch `origin/claude/pass-02-pickups-throws` and `origin/codex/pass-03-prompt`. Start `claude/pass-03-sword-limb-damage` from the exact Founder-approved Pass 2 commit `6e79338a8624160387f59dd7fbe7ea60ccfd1e96` on `origin/claude/pass-02-pickups-throws`. Verify the starting commit and copy only `docs/milestones/PASS-03/PROMPT.md` from `origin/codex/pass-03-prompt`. Preserve local work by using a separate worktree if needed.
- Work in the existing single-player arena and use the authored sword. Use one stationary, resettable robot practice target. The target needs no AI. Preserve the crate, movement, pickup and throw behavior, and both camera modes.
- Use the existing Rokit pins and Rojo mapping. If serving, use `rojo serve default.project.json --port 34872`. Check the listener first and report if another project owns the port. Leave Studio execution to the Founder.
- This pass covers sword swings and component damage. Defer thrown-item damage, blocking, armor, other weapon families, enemy AI, and multiplayer.

## Phase gates and reporting

**Start with Phase 1 only. Stop after every phase and wait for explicit Founder approval before starting the next.** Fix feedback within the current phase and stop again.

Read the files relevant to the active phase and run focused offline checks. At each stop, report what changed, key files and tuning decisions, exact commands and results, and the timed Founder Studio check below. Use **STATIC** for build, lint, formatting, and types and **SCRIPT-RUNTIME** for offline executed specs. Keep Studio verification pending until the Founder reports it.

## Phase 1 — Sword swings and mouse input

- Tap left mouse with the sword held and no throw pending for a quick cut. Hold and release for a committed cut. Tune the hold threshold, windup, active window, and recovery in source. Capture aim height and direction by the start of the active window so a defender can read the attack. Drive the held sword and wrist from a consistent pose that exposes the blade path.
- Preserve Pass 2's mouse controls. Right mouse starts or sets throw power, and left mouse fires from `Charging` or `Set`. Choose the action at left press. That press can produce one throw or one swing. Its release cannot become a swing if the throw cleared or was canceled. An active swing blocks throwing until recovery. With the rock or an empty hand, idle left mouse has no attack.
- Cancel pending swings on fall, item loss, reset, focus loss, and M freeing the cursor. Keep E pickup, Q camera toggle, and throw preview behavior. Add offline input-state checks for tap, hold, throw priority, and cancellation.

**Founder Studio check — 5 min.** Pick up the sword, tap and hold left mouse, then aim high and low in shoulder and first-person view. Confirm the committed attack is visibly slower. Set throw power and left-click once. The sword should throw exactly once. Retrieve it, cancel a prepared action, and confirm the canceled gesture does nothing.

**Stop and report.**

## Phase 2 — Visible blade path and six hit regions

- Spawn one practice robot with six target regions: head, torso, left and right arm, left and right leg. Map the visible rig parts to those stable IDs. Group each hand with its arm and each foot with its leg. Keep debug markers and target volumes clear of the player's movement collision layout.
- On the fixed simulation step, sweep the blade's active path from its previous pose to its current pose. Use the same ordered attack pose for the visual and hit calculation. Handle wide swings, fast cuts, and the first intersection with arena geometry or the target. A crate or wall hit before the target ends the swing. Within this slice one swing resolves at most one region. An arm in front of the torso takes the contact.
- Distinguish a glancing clip from a clean edge contact using the blade segment and sweep. Keep classification deterministic and show the region and result with a small impact cue and F3 feedback. Test high, low, grazing, obstructed, and repeated-overlap cases offline.

**Founder Studio check — 6 min.** Hit the target high, low, and from both sides in both camera modes. Compare a clean cut with an edge clip. Swing short of the target and with the crate between you. Feedback should name the first region hit, appear once per swing, and stop at the crate.

**Stop and report.**

## Phase 3 — Component damage and break rules

- Give the six regions independent break thresholds. Use these starting values:

  | Component | Damage to break |
  |---|---:|
  | Head | 2 |
  | Torso | 3 |
  | Either arm | 3 |
  | Either leg | 4 |

- A glance deals **1**, a clean quick cut **2**, and a clean committed cut **3**. A clean quick cut can finish an exposed head. A clean committed cut can finish an exposed torso or take an arm. Either leg usually takes two clean hits. Stop damage at the first region, even if it breaks. Apply each break once and remove that region from future hits.
- Show damage with a readable mechanical cue and a visible break. Head or torso loss ends the target's fight. Arm or leg loss leaves the target available for further component checks. R restores target and player state, including all regions and item spawns. Keep the damage rules separate from the rig and use the same rules for the player in Phase 4. Test threshold boundaries, independent left and right damage, first-contact shielding, and reset.

**Founder Studio check — 7 min.** On fresh targets, land one clean quick head cut, one committed torso cut, two clean quick cuts to one arm, and two clean quick cuts to one leg. Confirm the expected break and that the opposite side stays intact. Try a glance before a clean cut and use R between scenarios.

**Stop and report.**

## Phase 4 — Fight through player injuries

- Reuse the damage and break rules for the player. Add a small, source-built debug fixture or F3-only control for applying the same damage to a selected player component. Use it to test injuries without adding an enemy or another player.
- Losing the holding arm drops the item once through the existing Pass 2 drop path and cancels swing or throw state. With one arm, use the surviving hand's grip for pickup, tosses, and quick sword cuts. With neither arm, the robot can still move and aim. Head or torso loss ends the current attempt with a readable reset path.
- Losing a leg changes actual support and movement. A missing leg cannot plant or count as support. Give one-legged movement a controllable hop, reduce top speed and heavy swing drive, and keep aiming, a steady planted stance, quick cuts, and throws available. With both legs gone, allow a slow crawl and light throws when a hand remains. An injury can interrupt a step, but level ground and ordinary steering should remain predictable. Preserve the responsive intact gait.
- Exclude broken parts and their joints from stance and ragdoll calculations as appropriate. Space recovery must respect the remaining support. R restores geometry, health, grips, collision and input state, dummy, and pickups without duplicates. Add focused offline checks for held-item loss, swapped grip, removed support, and reset. Run `python tools/check.py` and update `HANDOFF.md` and controls notes with checks and known limits.

**Founder Studio check — 10 min.** With the sword held and throw power set, remove the holding arm. Verify one drop and a cleared charge, then recover the sword using the other hand. Reset and remove one leg. Hop, plant, make a quick cut, and throw. Check both-leg loss, then R and repeat a Pass 2 pickup and throw plus the intact crate route. Check that the selected limb actually changes the available actions.

**Stop, report, and wait for final Founder approval before starting the duel pass.**
