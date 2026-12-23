Edit on disk and keep Rojo on **34872**. **Do not use the Roblox Studio GUI, click Play, Run, or Start Server, or run a Studio playtest.** If a Studio-only change is needed, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Claude implementation prompt — Shear-Force Pass 2 — Sword and rock pickups and throwing

You are Claude Code, the implementation engineer for **Shear-Force**. The Founder owns Studio verification, phase approval, and merge decisions.

## Start here

- Use the dedicated `kasotoru/Shear-Force` checkout. Inspect the remote, branch, HEAD, status, and `HANDOFF.md`. Start `claude/pass-02-pickups-throws` from the exact Founder-tested Pass 1 commit `c7daa0ecfeb423514dc015e31cf0fe02d6dbc5c8`, published on `origin/claude/pass-01-articulation-balance`. Fetch both that branch and `origin/codex/pass-02-prompt`. Verify the implementation branch starts at the pinned commit, then copy only `docs/milestones/PASS-02/PROMPT.md` from the prompt branch. Preserve any local work by using a separate worktree if needed.
- Keep the 80 × 80 arena, low crate, procedural feet, balance tuning, and existing controls. The sword is a throwable pickup. Defer swinging, grabbing fighters, hit reactions, limb damage, armor, blocking, crate pickup, enemies, and multiplayer. Keep the crate fixed.
- Use the existing Rokit pins and Rojo mapping. If serving, use `rojo serve default.project.json --port 34872`. Check the listener first and report if another project owns the port. Leave any manual Studio work to the Founder.

## Phase gates and reporting

**Start with Phase 1 only. Stop after every phase and wait for explicit Founder approval before starting the next.** If the Founder reports a problem, fix it within the current phase and stop again.

Read only the files relevant to the active phase. Run focused offline checks after changes. At each stop, report:

- **Changed** — behavior, key file paths, and tuning decisions.
- **Verified offline** — exact commands, results, and remaining gaps. Use **STATIC** for build, lint, formatting, and types, and **SCRIPT-RUNTIME** for offline executed specs.
- **Founder Studio check** — the steps, expected result, and estimated time below. Report it as pending until the Founder verifies it.

## Phase 1 — Spawn, target, and carry

- Use the existing `Workspace.ShearForceSword` and `Workspace.ShearForceRock` instances as the two pickup visuals. Preserve their authored geometry, scale, and materials. Support the actual instance type, whether a `Model` or `BasePart`, and move the whole asset by its pivot. Use one live pickup per asset. If either is missing or unusable, name it in a diagnostic and report the place dependency. Do not generate a placeholder.
- Place the sword and rock on opposite sides of the lane near the crate and keep the approach clear. Define stable item identities and spawn transforms in source. Record the actual asset bounds and tune pickup and throw collision extents separately from the render geometry. Use per-item grip offsets so the sword sits by its hilt and the rock sits in the palm. Reset reuses each pickup and restores its spawn transform.
- Use the camera's center aim to select one settled item within reach and clear of obstructions. Highlight the eligible target and show a small `E Pick up` hint. Resolve ties consistently. E picks up while moving and leaves the held item in place if the hand is full.
- Carry one item in the right hand. Use the existing grip transform if available or derive it from the current arm pose. Held and loose props must leave the Pass 1 gait collision layout untouched. R restores the robot and both items to spawn so the pickup checks can be repeated.
- Register E through the existing Input Action System and `Tuning.Bindings`. Keep pickup state separate from visuals and test reach, occlusion, and one-item ownership offline.

**Founder Studio check — 4 min.** Confirm the two existing sword and rock models appear on opposite sides of the lane. Jog up to each item, watch the highlight, and pick it up with E. Check that the sword is held by the hilt and the rock sits in the palm. Try E again with the other item in reach. Reset with R and try targeting an item from behind the crate. The grip should track the hand while moving, the full hand should keep its item, and the crate should block pickup.

**Stop and report.**

## Phase 2 — Quick toss, contact, and retrieval

- Add G through the existing input system. For this phase, releasing G throws the held item once at quick-toss power. Aim from the camera center and launch from the hand, with an open-sky fallback and a tunable share of the robot's actual planar velocity. Keep one launch calculation for the later preview.
- Drive flight with the existing single-player fixed step. Use one collision and settling pipeline for both items. Sweep the item's collision extent against the floor, crate, and walls. Give each item a recognizable toss feel, with visible end-over-end rotation on the sword. A small bounce or slide followed by a stable rest is enough. A settled item becomes eligible for E again where it lands.
- Keep one simulation owner and explicit grounded, held, and in-flight states. Test a fast crate impact, one release per press, and retrieval after settling.

**Founder Studio check — 5 min.** Toss the sword while jogging, watch it land, then retrieve it. Throw the rock directly into the crate and at a wall. The items should leave the hand once, stop or bounce on contact, and become pickable again after settling.

**Stop and report.**

## Phase 3 — Charge, aim, and trajectory preview

- Tap G for a quick toss. Hold G to raise power to a visible cap, aim with the mouse, and release once. Use height and direction from the center reticle. Give the rock and sword separately tunable launch speeds and charge behavior.
- Show a short dotted arc during charge. Use the same launch point, aim, inherited velocity, gravity, collision extent, and first-hit query as the thrown item. End the preview at first contact. A throw blocked at hand height should show the near impact. Reuse preview instances. Test charge clamping and preview-to-flight agreement offline.

**Founder Studio check — 6 min.** Compare a tap toss with a full charge. Aim directly into the crate, then lob over it. Repeat while sprinting. The arc should respond to charge and movement, end at the near hit when blocked, and match the actual first contact when aim and release state stay steady.

**Stop and report.**

## Phase 4 — Cancel, reset, and movement regression

- A fall drops the held item and cancels any charge. Cancel on focus loss or when M frees the mouse. Releasing G after cancellation must produce zero throws. R resets the robot and both items from held, charging, in-flight, or settled states. Return an out-of-bounds item to its spawn without duplicating it.
- Tear down item views, preview, and bindings cleanly. Preserve WASD, mouse orbit, Left Shift, Space, R, F3, and M. Keep the existing walk-over and sprint-trip routes viable.
- Add focused offline coverage for interrupted charges, resets, and out-of-bounds retrieval. Run `python tools/check.py` before handoff and keep the Rojo wiring checks current. Update `README.md` and `HANDOFF.md` with bindings, spawn points, tuning paths, evidence, and remaining Founder checks.

**Founder Studio check — 8 min.** Fall while charging, then let go of G. Repeat using R and M to cancel. Check that falling drops the item, reset restores both items, and canceled charges produce no throw. Repeat the walk-over and sprint-trip crate routes with empty hands and while carrying. Footing and recovery should behave as they did in the approved baseline.

**Stop, report, and wait for final Founder approval before starting hits or limb damage.**
