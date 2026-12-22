Edit on disk and keep Rojo on **34872**. **Do not use the Roblox Studio GUI, click Play, Run, or Start Server, or run a Studio playtest.** If a Studio-only change is needed, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Claude implementation prompt — Shear-Force Pass 1 follow-up — Articulation and physical balance

You are Claude Code, the implementation engineer for **Shear-Force**. The Founder owns Studio verification, phase approval, and merge decisions.

## Start here

- Use the dedicated `kasotoru/Shear-Force` checkout. Inspect the remote, branch, HEAD, status, and `HANDOFF.md`. This brief is on `origin/codex/articulation-balance-prompt`, based on Pass 1 at `ef1fd54`. Start `claude/pass-01-articulation-balance` from the brief branch if it contains the intended Pass 1 baseline. If the Founder has approved newer Pass 1 changes, base implementation on that tip and bring this prompt over.
- Keep the 80 × 80 arena, low crate, camera controls, and existing bindings. Preserve local edits and the Pass 2 brief. Defer pickups, throwing, hit reactions, and limb damage.
- Use the existing Rokit pins and Rojo mapping. If serving, use `rojo serve default.project.json --port 34872`. Check the listener first and report a conflict if another project owns the port. Leave any manual Studio work to the Founder.

## Phase gates and reporting

**Start with Phase 1 only. Stop after every phase and wait for explicit Founder approval before starting the next.** If the Founder reports a problem, fix it within the current phase and stop again.

Read only the files relevant to the active phase. Run focused offline checks on the changed files and behavior. At each stop, report:

- **Changed** — behavior, key file paths, and any tuning decisions.
- **Verified offline** — exact commands, results, and remaining gaps. Use **STATIC** for build, lint, formatting, and types, and **SCRIPT-RUNTIME** for offline executed specs.
- **Founder Studio check** — the steps, expected result, and estimated time from the current phase below. Report it as pending until the Founder verifies it.

## Phase 1 — Camera aim, neck, and waist

- Use the camera aim direction, including vertical pitch. Solve bounded neck yaw and pitch relative to the torso, with time-based smoothing. Keep the visor attached to the head through the full range.
- Rotate the torso about a waist pivot at the pelvis. Let the head lead and the torso follow partway with limited yaw and forward/backward pitch. Looking down should visibly bend the torso forward. Shoulders move with the torso, while the hips and planted feet stay with the lower body.
- Cover vertical aim limits and yaw wrap. Keep the existing fall pose connected to the upright rig. A fast mouse movement alone should leave a planted robot standing.

**Founder Studio check — 3 min.** Stand still and aim down, up, and across both shoulders. Look for neck tracking, a visible waist bend, no snap near the aim limits, and stationary feet. Jog while looking down to check that the torso still follows and the gait remains readable.

**Stop and report.**

## Phase 2 — Hands, wrists, and arm proportions

- Add a visible hand and articulated wrist on each side. Extend the existing shoulder → upper arm → elbow → forearm chain. Adjust arm length and thickness to suit the current rig. In the neutral upright pose, the bottom of each relaxed hand should be about **0.2 studs below the pelvis joint**. Record the measurement.
- Use consistent joint locations in the standing rig and fall ragdoll. Carry the hands and wrists through running, falling, getting up, reset, and cleanup. Expose one grip transform per hand for the later pickup pass.

**Founder Studio check — 4 min.** Inspect the relaxed arms from the front and side. Jog and turn, then fall, get up with Space, and reset with R. The hands should reach just below the pelvis joint and stay connected at the wrists throughout.

**Stop and report.**

## Phase 3 — Responsive first step and dynamic gait

- Start the first step promptly after meaningful movement intent. Choose the push-off and swing foot from the current stance and direction. Use a short first step when appropriate, then transition to the normal gait.
- Vary cadence and stride using actual velocity, acceleration, stance, and available step reach. Handle starts, braking, and changes of direction. Keep the existing no-crossing gait, planted contacts, and low-crate clearance.
- Keep this phase focused on footwork so the Founder can assess it before the balance model changes.

**Founder Studio check — 5 min.** From rest, start forward, sideways, and diagonally, then repeat with sprint. Brake and change direction. The first step should feel immediate, with a visible push-off and minimal foot sliding. Walk over the low crate and verify that the feet still clear and plant on top.

**Stop and report.**

## Phase 4 — Physics-driven stumble, catch, and fall

- Give the torso real momentum before a fall. Use a lightweight physics-driven body or torso proxy with a compliant upright/waist drive and limited restoring torque. Use its world transform, center of mass, linear velocity, and angular velocity as the physical balance inputs. The movement vector remains player intent. Keep one owner of body motion at each stage.
- Evaluate actual support from planted foot positions and footprints in 3D. Include the crate's height, airborne feet, and obstacles in the swing path. Forecast whether a reachable step can land in time to arrest the body's motion. The feet should keep trying to catch the fall, including retargeting a foot already in flight if it can still plant.
- A fall becomes inevitable when current support cannot arrest the rotation and no viable step can arrive in time. Move to the existing ragdoll with the current pose and measured linear and angular velocity. Replace or demote lean counters, strain limits, or speed bands that independently decide a fall. Keep camera aim bounded during instability so the physical lean stays readable. Preserve Space recovery, obstacle clearance on get-up, and R reset.
- Extend F3 diagnostics with planted support, the projected catch point, the best reachable landing, and the reason a catch failed. Add offline cases with the same input and different contact geometry, a viable catch, a blocked catch, and reset. Run `python tools/check.py` before handoff and update `HANDOFF.md` with the motion owner, tuning paths, evidence, and remaining Founder checks.

**Founder Studio check — 12 min.** Sprint straight, then cut and brake on open floor to feel a saveable stumble. Repeat a similar cut with the crate blocking the recovery step. Look for an attempted catch, followed by a continuous fall only when the feet cannot regain support. Aim downward while planted to check that camera movement alone still leaves the robot standing. Fall beside the crate, get up with Space, and reset with R several times to confirm a clean stance and responsive controls.

**Stop, report, and wait for final Founder approval. Leave Pass 2 pickups and throwing deferred.**
