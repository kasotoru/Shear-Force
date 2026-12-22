# Shear-Force — Claude handoff

Read this file and the [active milestone prompt](docs/milestones/PASS-01/PROMPT.md) at session start. Inspect the current checkout before editing.

## 1. Repository and workflow

- Origin is `https://github.com/kasotoru/Shear-Force.git`. The original baseline was `main` at `f76df4a` with a title-only README. Pass 1 branch `claude/pass-01-movement` starts from `origin/codex/pass-01-handoff` at `17306be` (bootstrap docs), because the docs had not yet landed on `main`.
- This is a separate Roblox project. Keep its sources and place in the Shear-Force workflow. Nothing here depends on TFM or Chassis Theory; the sibling `Game Dev` checkout was only read for its rokit pins and StyLua style.
- Edit on disk and keep Rojo on **34872**. **Do not use the Roblox Studio GUI, click Play, Run, or Start Server, or run a Studio playtest.** If a Studio-only change is needed, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps. Pass 1 needs none.
- Rojo layout: `src/shared` → `ReplicatedStorage.ShearForce` (tuning and the pure movement simulation), `src/server` → `ServerScriptService.ShearForce` (arena), `src/client` → `StarterPlayer.StarterPlayerScripts.ShearForceClient` (input, camera, robot view, debug). `default.project.json` also sets `Players.CharacterAutoLoads = false` and `StarterPlayer.EnableMouseLockOption = false` so the default character and Shift-lock do not compete with the robot.

## 2. Current task

**Pass 1 is implemented and awaiting Founder verification.** It is a single-player graybox with a controllable robot, momentum-based movement, procedural foot contacts, a low crate, and stumble, fall, and recovery behavior. Hits, injuries, pickups, and throwing belong to later passes. Stop here until the Founder has tested this slice.

### Setup

```powershell
rokit install
python tools/check.py
rojo serve default.project.json --port 34872
```

Then connect the Rojo plugin in the Shear-Force place and play solo.

### Controls

WASD camera-relative movement · mouse aims, the robot always turns to face the aim (idle or moving) and the camera is hooked behind the robot (cursor locked; **M** frees it) · **Left Shift** sprint · **Space** get up when down · **R** reset to spawn · **F3** debug display. Bindings are `Tuning.Bindings`.

### How it works

- **One movement owner.** `Controller` (shared, pure Luau and Vector3) owns velocity, facing, lean, both feet, and the mode: `Upright`, `Stumble`, `Fallen`, or `GettingUp`. The client steps it through `FixedStep` at 120 Hz whatever the frame rate, then poses the robot and camera.
- **Velocity.** `Locomotion` moves planar velocity toward the camera-relative intent with time-based acceleration (30) and braking (45). Speeding up along the travel direction is free. Turning, braking, and reversing must be held by **grip**, which falls from 60 at rest to 12 at sprint and scales with support (single support 0.8, no reachable support 0.4). Releasing input, or asking for less speed in the same direction, is a controlled stop that never adds lean.
- **Lean.** Demand beyond grip becomes lean in the direction momentum carries the body. Lean also comes from trips, body impacts, and missing support. While upright it decays. A stumble starts at 0.70 lean at walk speed and 0.50 at sprint speed (the threshold blends from walk speed 9 to 15 studs/s; a sprinter slips more easily); at 1.3 the robot falls.
- **Feet.** `Footing` keeps each foot `Planted`, `Stepping`, or `Recovering`. Landings come from the hip projected to landing time plus a lead, and are validated against the `World`: flat ground under the whole foot, step-up of 1.3 or less, step-down of 1.6 or less, and within reach (2.3). The swing arc is planned at lift-off from the ground profile under the path. A foot can only lift `LiftRate × swing time`, so a short sprint swing cannot clear the crate the way a walking swing can. Swinging feet are retargeted toward the moving body each tick, and each tick's swing segment is swept against the arena. A hit on a face below its top edge **catches** the foot. Above 11 studs/s that is a **trip**; below it, a scuff.
- **Stumble.** A stumble is not a timer or a rule about input. Lean is how far the body has tipped past its feet. At the stumble threshold (1.1 walking, 0.7 sprinting, blended between 9 and 11 studs/s) or more the legs must catch it, the torso pitches toward the lean, and the arms flail. A leaning body tips faster the further it leans (1.2/s), like an inverted pendulum. Each catch step (0.18 s) aims at where the fall will have carried the body when the foot lands, `lean × RecoveryReach / fall limit` studs ahead (2.6 studs of reach at the fall limit), and removes the share of the fall it actually covers. A foot that lands short leaves lean behind and the next catch step follows. The stumble ends when lean is under 0.15 and no foot is in the air. The robot falls when the lean outgrows leg reach (the fall limit: 1.7 walking, 1.8 sprinting, blended the same way and latched when the stumble starts, so slowing down mid-stumble does not move it), when no catch foothold exists, when its legs are overworked (below), or, as a backstop only, after 2.5 s. There is no fixed number of catch steps and no condition on input. **Leg strain** stops stumbling going on forever: every unit of lean a catch removes adds one strain, strained legs catch less (down to 60% at the limit), and strain eases off at 0.35/s only while the robot stands upright and steady. At 1.95 strain the next stumble ends in a fall ("legs overworked"). One cut or trip costs about 0.4 to 0.9, so single stumbles and walk-outs are unaffected, but sustained overcommitting falls within a few seconds. Input matters only through physics: asking for more than the grip can hold adds lean, so a careful player who keeps to the direction of travel (or steers with the fall) at a lower speed adds none and **can walk out of a stumble without stopping**. An overcommitting player adds lean faster than the catch steps remove it, and the robot tips over.
- **Fall as a ragdoll.** When the robot falls, `RobotView` turns the presentation parts into a physics ragdoll (`src/client/Ragdoll.luau`): the parts are snapped to the pose the robot was just in (so the fall continues the stumble), joined by constraints, unanchored, and launched with the robot's momentum plus a tipping spin about its feet. The ragdoll collides with the arena (floor, crate, walls), so it can land across the crate. Joints: spine, neck, two shoulders, two elbows (hinges that bend one way), two hips, two knees, two ankles; neighbouring parts do not collide. The Controller hands the knockdown over: `attachRagdoll` stops its kinematic knockdown, and each frame the view feeds `feedRagdoll(pelvis position, fastest part speed)`. The Controller follows the pelvis (camera and stand-up spot) and calls the robot down once the fastest of pelvis, torso, and head stays under 1 stud/s for 0.5 s (6 s backstop). The kinematic knockdown (Tuning.Fall, with the continuous-pose handling) remains as the fallback when `Tuning.Ragdoll.Enabled` is false, building the ragdoll fails, or the offline tests run.
- **Get-up.** Space after 0.8 s searches for a stand spot: flat ground under both feet, the leg volume clear (so never inside the crate), and the body cylinder clear, trying rings at 1, 2, and 3 studs when the spot under the body is blocked. The ragdoll is frozen where it lies and blended to a standing pose over 0.6 s while the body moves to the stand spot, then the controller ends in a fresh stance: velocity, lean, swing targets, and stumble state are cleared.
- **Reset (R).** Rebuilds the state at the spawn pad facing down the lane, clears the fixed-step accumulator, and snaps the camera behind. Counters persist for review.
- **No duplicates.** `Main` binds one render step and tears everything down on `script.Destroying`, for example after a Rojo live sync. Each view module removes leftovers by name on start. Reset reuses the same controller and connections.
- **Aim and camera.** The mouse sets an aim direction. The robot always turns toward it (idle or moving, through the turning spring below), so it can never face away from the camera, and WASD is relative to the aim. The camera sits behind the robot's actual facing while it is Upright or Stumble, and eases to the aim while it is down. `Input.aim` is optional (specs that omit it face their travel direction). Pending Founder verification: camera feel at sprint (the camera lags a fast flick by the robot's turn rate) and walking sideways or backward with a fixed facing.
- **Turning.** Facing is a spring, not a constant rate (`Locomotion.turnSpring`): the turn speed builds up at `FacingTurnAccel` (60 rad/s² walking, 26 sprinting), is capped by the old turn rates, eases out as the angle closes (`FacingTurnStiffness`), never overshoots, and coasts to a stop when input is released (halved while stumbling). The view banks the body into the turn (more at speed), twists the torso toward it and leads with the head. These are visual only and fade out when the robot falls. Velocity itself still ramps linearly; only the facing and the body language changed.
- **Momentum.** The body carries less momentum than before: acceleration 42 and braking 65 (were 30 and 45), grip scaled by 1.4 (and `LeanPerExcess` by 1/1.4, so the balance cost of a turn is unchanged), and `Movement.TurnAuthority` lets the feet redirect the body harder than they can hold it (2.0 times grip walking, 1.0 at full sprint, blended by speed; only the part grip could hold counts as lean). A turn that does not ask for a lower speed brakes along the old direction at only `TurnSpeedKeep` of the usual rate (0.2 walking, 0.3 sprinting). So a walking turn is quick and light, while a sprint turn is heavy again: a 90° sprint turn keeps about 17 studs/s and points within 20° after about 1.2 s (the original was 14 and 1.22 s; the light version was 18 and 0.67 s), and a 135° sprint cut stumbles twice and falls. Walking 90° turns keep about 8 studs/s and take 0.27 s.
- **Smooth stumble.** `stumbleBlend` eases from 0 to 1 over 0.2 s when a stumble starts and back over 0.5 s when it ends. Grip, control, turning rate, the tipping rate, the crouch and the arm flail all follow it, so nothing switches on at the threshold.
- **Legs never stretch.** `RobotView` clamps the ankle to the leg's reach (98% of thigh + shin), dragging a foot that is too far along the floor toward the hip instead of letting the bones stretch or separate. The foot stays attached to the shin. This is a safety net for the moments feet still lag (mid-stumble catches); it is view-only and unverified in Studio.
- **Presentation.** Every limb is an anchored (until a fall turns it into a ragdoll), non-colliding, non-queryable part posed with `BulkMoveTo`, and legs use two-bone IK to the simulated contacts. Collision is the logical body cylinder (radius 1.0, starting 1.2 above the support height), drawn as a translucent red cylinder when debug is on.

### Test scene

The floor is 80 × 80 with its top at Y = 0, inside 4-stud walls. The spawn pad is at (0, 0, 30), facing −Z down a marked 6-stud lane. The **crate** sits at the origin: 5 wide (X) × 1 tall × 2.5 deep (Z), top at Y = 1.0, near face at Z = +1.25. There is open floor on every side for turns. All of it is `Tuning.Arena.Boxes`; the server builds parts from that table and the client builds its collision `World` from the same table. During play only, the server hides any pre-existing Workspace part that overlaps the arena (such as a template Baseplate or SpawnLocation) and prints which ones. The saved place is not changed.

Rig starting values (`Tuning.Rig`): hip height 3.6, thigh and shin 1.5 each (legs nearly straight standing), stance half-width 0.75, foot 0.98 x 0.45 x 1.5, pelvis 2.1 x 0.75 x 1.35, torso 2.7 x 2.5 x 1.65 (longer than the 1.5x-scaled size would give), head 1.5 x 1.2 x 1.5 (about 7.75 studs tall in total, under the game's 8-stud avatar limit), arms with two joints (shoulder and elbow): upper arm and forearm 1.4 long each, 0.65 thick, with 0.8 joint caps, body collider radius 1.4 and height 7.7. Only the joint balls and the pelvis are 50% transparent; the legs are solid. Gait values in `Tuning.Footing` and the movement speeds were not rescaled with the robot, so stride and step-up feel at this size are pending Founder verification. Feet are drawn through a short low-pass (`FOOT_SMOOTHING`, view only) so swings blend into the body motion; the simulated contacts are unchanged. Sprint facing turns at up to 10 rad/s (was 5), so the camera trails a mouse flick less.

### Changed paths

- `rokit.toml` — pins rojo 7.7.1, StyLua 2.6.0, selene 0.32.0, luau-lsp 1.70.1, and luau 0.748.0, matching `../Game Dev/rokit.toml` (actionlint is left out because there is no CI here).
- `default.project.json`, `.luaurc` (strict), `tests/.luaurc` (nonstrict), `.stylua.toml`, `.styluaignore`, `selene.toml`, `shear.yml`, `.gitignore`.
- `src/shared/` — `Tuning`, `World`, `Locomotion`, `Footing`, `Controller`, `FixedStep`.
- `src/server/Arena.server.luau`.
- `src/client/` — `Main.client`, `Input`, `CameraRig`, `RobotView`, `Ragdoll`, `DebugView`.
- `tests/support/` — `Vector3` shim, `framework`, scenario `drive`. `tests/spec/` — `units.spec`, `scenarios.spec`.
- `tools/` — `check.py`, `run_tests.py`, `update_luau_types.py`, `luau/globalTypes.None.d.luau` (luau-lsp Roblox definitions, downloaded 2026-12-21).
- `README.md`, `HANDOFF.md`.

## 3. Evidence and continuity

Commands were run on Windows from the repo root on 2026-12-21.

- `rokit install`: exit 0. The tools resolve through the rokit shims as Rojo 7.7.1, stylua 2.6.0, selene 0.32.0, and luau-lsp 1.70.1, plus luau 0.748.0 from rokit tool storage. Note that `C:\Users\Lumi\bin\luau.exe` (unpinned) comes before the rokit shim on PATH, so the scripts call `~/.rokit/bin/luau` explicitly.
- `python tools/check.py`: **8 passed, 0 failed.**
  - **STATIC** `rojo build` → `tmp/build/ShearForce.rbxl` (about 40 KB).
  - **STATIC** `rojo sourcemap` wiring. All 13 expected instances have the right classes: 6 shared ModuleScripts, the `Arena` Script, the `Main` LocalScript, and 4 client ModuleScripts.
  - **STATIC** `stylua --check src tests` passes, `selene src tests` reports 0 errors and 0 warnings, and `luau-lsp analyze` (strict, Roblox definitions, 12 files) reports no diagnostics. A negative control with an injected error made that step fail.
  - **STATIC** `git diff --check` plus a scan of new files: no trailing whitespace. Committed files are LF; the CRLF working copies come from `core.autocrlf`.
  - **SCRIPT-RUNTIME (offline Luau CLI, Vector3 shim, analytic box collision): 39/39 specs pass.** The specs cover World queries, acceleration and braking times, the controlled stop, grip at walk versus sprint, facing turn rate, edge and void landing rejection, walk versus sprint swing clearance with the caught sprint foot, and the fixed-step time total. Scenario measurements at 60 fps:
    - Recovery margin (tipping point 1.0 → 1.3, strain limit 1.5 → 1.95; about 30% more room): the shortest reversal hold that falls went from 0.5 s to 0.7 s, the shortest 90° cut hold from 0.95 s to 1.35 s, and sustained sprint circling from first fall at 2.0 s and 3.2 s to 2.3 s and 3.3 s. A 0.3 s reversal tap is unchanged (peak lean 0.84). The ledge fall point is unchanged because `UnsupportedLeanRate` scales with the threshold.
    - Jog with release and direction changes: upright, stops to 0, feet alternate, planted feet slide 0.
    - Straight sprint: reaches 20, lean 0.00.
    - Lean limits: stumble 1.1 / fall 1.7 at walk speed, 0.7 / 1.8 from 11 studs/s up (`StumbleThreshold`, `FallThreshold`, `StumbleThresholdSprint`, `FallThresholdSprint`, `StumbleSprintSpeed`). Sprint turns stumble more easily than walking ones, and sharper turns more than gentle ones. Peak lean at sprint: a 45° cut 0.25, a 90° cut 0.72 (stumbles, just past 0.7), a 135° cut 1.18 (stumbles, caught with two steps), a full reversal 1.05 (stumbles, caught). Repeated reversals every 0.5 s fall ("legs overworked", 6 catches), and a trip followed by cutting away falls too. `UnsupportedLeanRate` is 9 so running off a ledge still falls within leg reach of the edge. Walking turns and walking up to the crate do not stumble.
    - Walking out: after a stumble starts, walking on along the direction of travel, steering into the fall, or walking on after a reversal all end with one stumble, no fall, never slower than 8 studs/s, and still walking at 9.
    - A held sprint reversal falls ("tipped past what the legs can catch"). A caught crate trip recovers whether sprint, walk, or no input is held afterwards.
    - Wide sprint circles (1.5 and 3 rad/s) never get stuck stumbling. At the looser limits the gentler circles no longer stumble at all, so the earlier "circles always fall" claim is dropped. Stumbles spaced 6 s apart across 24 s never fall, and strain returns to under 0.2 while steady.
    - A 0.15 s reversal tap is absorbed; a 0.3 s tap now stumbles and is caught. Repeated 0.5 s reversals fall after 2 stumbles.
    - Walk at the crate plants a foot on the top (Y = 1.00) with no trip.
    - Sprint into the crate: 1 trip ("swing foot caught on Crate edge"), 1 catch covering 97%, recovered while running on at sprint speed. Cutting away mid-trip falls.
    - Near pass at X = 4: no contact and no stumble. A diagonal walk across a crate corner does not fall.
    - Ledge with no floor: no foot is placed over the void, and the fall starts 3.4 studs past the edge (about leg reach).
    - Fall beside the crate, then Space: stands clear of the crate with a fresh stance and walks at 9. Four resets from mid-run states each return a clean spawn state. Space pressed too early is ignored.
    - The same script at 30, 60, and 144 fps gives identical event sequences and identical final positions.
  - Rojo serve smoke test: port 34872 was free. `rojo serve default.project.json --port 34872` answered `/api/rojo` as project `ShearForce`, server 7.7.1. I stopped it afterwards and the port was released.
- **Evidence gaps.** The offline runs exercise the shared simulation only. Client and server scripts (`Input`, `CameraRig`, `RobotView`, `Ragdoll`, `DebugView`, `Main`, `Arena`) are type-checked and lint-clean but have **not executed anywhere**; there is no offline Roblox engine. Input Action System behaviour, camera feel, pose correctness (IK knee direction, arm swing and elbow bend), the ragdoll itself (how it tumbles and lands, joint limits, whether the elbow hinge bends the right way, how long it takes to lie still, any jitter), the ragdoll-to-standing blend, BulkMoveTo, and template-part hiding all need a Studio run.
- **FOUNDER VERIFICATION (pending).** Live movement feel, foot contact appearance, crate collisions, camera behaviour, and fall and recovery timing.

### Founder acceptance checklist (solo play, debug on with F3 when useful)

1. **Jog the lane:** walk from the spawn pad, release, turn left and right at walk. It should settle, feet should alternate and hold still while planted, and there should be no stumble.
2. **Sprint and cut:** sprint (Shift) down open floor, then press S+A or S+D (a 135° cut) or reverse with S. Expect a visible stumble with catch steps; a plain A or D 90° cut should now also stumble briefly (a small, easily caught one). Repeat reversals every half second and expect a fall. Do the same at walk speed: no stumble. Check that turns now ease in and out, with the body leaning into them.
3. **Walk out of it:** repeat the cut, and as soon as the stumble starts let go of Shift and keep walking in the direction you are travelling (or lean the way the torso tips). You should stay upright and never have to stop. Sprint at the crate, trip, then keep cutting instead and it should tip over.
4. **Crate:** walk into the crate. A foot should step onto its top. Sprint straight into it: trip, then catch steps (keep running to recover; cut away to fall). Sprint past its end at X ≈ 4: no contact.
5. **Fall as a ragdoll:** trip over the crate and then cut away at sprint. The robot should go limp from the pose it was in, keep its momentum, and flop onto the floor (or across the crate) with its joints bending and the arms folding at the elbows; it should not pass through the floor or crate. When it stops moving, press Space after about 1 s: it blends to standing beside the crate, never inside it, with responsive controls. Press R several times, including mid-tumble: clean stance at the spawn pad each time.

### Assumptions and limitations

- The robot is client-local and single-player. The server builds the arena only and does not see the robot. Multiplayer and Server Authority need rework in a later pass.
- Collision queries use axis-aligned boxes from `Tuning.Arena.Boxes`, not engine raycasts. Rotated or non-box geometry needs an engine-backed `World` adapter with the same interface (`groundAt`, `sweep`, `pushOut`, `isClear`).
- The ragdoll is client-local like the rest of the prototype. Its joint limits and part masses are first guesses (`Tuning.Ragdoll`). The get-up blends part positions linearly from the lying pose, so limbs can pass through each other for a moment. Elbow limits assume the hinge turns about the attachment X axis in the same direction as the posed elbow; if the forearm folds backwards, swap the signs of `ElbowMin` and `ElbowMax`.
- Keyboard and mouse only; no gamepad or touch bindings.
- The hide-overlapping-parts step only looks at direct children of Workspace.

Stop at Pass 1. Later passes can feed hit impulses (as lean) and limb availability (as reach, grip, and catch steps) into the same `Controller`.
