Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force — Make RobotAnims editable in Eclipse Animator

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort**. Agent A owns rig inspection and the repair. Agent B independently checks the hierarchy, joint pivots, and Founder test instructions. Agree on the rig's actual structure before editing. Opus integrates the result.

Work in `kasotoru/Shear-Force` from **`8e63b0f52b30e5f5ef2526dc9fabc89ee473a125`**. The target is the existing **`Workspace.RobotAnims`** model and its Humanoid in the Founder's Studio place. Keep its appearance, scale, placement, and rest pose. Scope changes to that authoring rig. The Founder wants to create the animations in Eclipse.

Run all three phases in order and continue automatically when their checks pass. Ask for Founder approval once at the end. At **20% of the current prompt's available usage**, report what drove usage, completed and remaining work, and where to resume. Label estimates if no meter is available. Continue while the scope is clear and a safe handoff fits.

## Phase 1 — Inspect the actual rig

- Check whether `RobotAnims` is managed on disk or exists only in Studio. Inspect the model, its Humanoid and root part, the moving body parts, and the existing joints, attachments, and welds. Determine which joints Eclipse should expose. Preserve the rig type and body-part names if they already fit the model. For a custom hierarchy, use its actual parts and report any names or pivots you cannot identify reliably.
- Identify the specific reason the model is missing from Eclipse or why its limbs cannot be posed. If the live model cannot be inspected directly, make the final Edit-mode snippet validate and print the model structure before it makes changes. Stop safely on an ambiguous or missing required part.

## Phase 2 — Repair the animation joints in place

- For a part-based rig, ensure the Humanoid has an Animator and a single rooted Motor6D hierarchy covering the torso, head, arms, and legs, including existing elbow, wrist, knee, and ankle segments. Reuse valid joints and existing joint attachments where possible. Give each moving part one parent joint. Keep decorative pieces attached to the appropriate limb, and remove or replace only the links that conflict with articulation.
- Set each joint's local offsets from its intended pivot in the existing rest pose, so the limbs stay in place when the joints are connected. Keep the rig stable for Edit-mode posing, with moving limbs free to articulate. Preserve imported geometry, colors, and materials. Check that rerunning any snippet leaves one Animator and one joint per moving part.
- Make disk-managed changes on disk. For a Studio-only rig repair that requires Founder action, return the single Edit-mode snippet and exactly three brief steps. Keep this check in Edit mode.

## Phase 3 — Verify in Eclipse and stop

- Verify the Motor6D hierarchy, rest pose, and anchored state. Report which bones or joints the Founder should see in Eclipse. If Eclipse requires manual interaction, include it in the final three steps when a snippet is needed.
- **Founder Studio check (3–5 minutes).** Select `Workspace.RobotAnims` in Eclipse Animator. In a disposable animation, key the rest pose at frame 0, rotate one arm and one leg on a later frame, and scrub between them. Confirm the joints show up, the parts rotate at their intended pivots, the rest pose is intact, and the visible decoration follows the limb. Leave publishing the animation to the Founder.
- Stop for Founder approval and report what changed, what was verified, and any plugin behavior still awaiting the manual check.
