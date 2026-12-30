Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Shear-Force — Mirror TestBot's left arm onto its right side

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort**. Agent A owns inspection and the arm repair. Agent B independently checks symmetry, right-side naming, and joint connections. Work in `kasotoru/Shear-Force` from **`8e63b0f52b30e5f5ef2526dc9fabc89ee473a125`**. The target is **`Workspace.TestBot`**.

Run all three phases automatically and ask for Founder approval at the end. At the **20% usage checkpoint**, report progress, what drove usage, and what remains. Continue while the scope is clear and a safe handoff fits. Validate this authoring change in Edit mode.

## Phase 1 — Inspect the actual arm

- Determine whether TestBot is managed on disk or exists only in Studio. Inspect its Humanoid, torso frame, complete left-arm assembly, and any existing right arm. Map parts, attachments, decorations, and animatable joints by their actual roles and names. The left arm is the source of truth.
- Identify exactly what will be replaced on the right. Check for connections outside that arm and stop before editing if the mapping is ambiguous. If live inspection requires Founder action, have the final snippet perform these checks before making changes.

## Phase 2 — Copy and mirror the arm

- Clone the complete left arm to the right of TestBot's torso. Mirror its rest pose and joint pivots across the torso's local left–right plane, including when TestBot is rotated in Workspace. Keep the matching proportions, colors, materials, and limb decorations. If an asymmetric mesh needs a mirrored asset to match, report which piece needs it.
- Rename the copied left-side instances to matching right-side names, including **`RightShoulder`** and **`RightLowerShoulder`** wherever their left-side counterparts exist, plus corresponding elbow, wrist, hand, and attachment names. Use TestBot's naming scheme and preserve each instance's role. Reconnect the right arm's joint hierarchy to the torso and copied parts so Eclipse can pose the right arm independently. Check motor and weld references and remove only conflicting links in the replaced right arm.
- Preserve the original left arm and the rest of the rig. If a right arm is replaced, keep a reversible copy outside the active rig. Make the repair safe to rerun without creating duplicate arms, joints, or backups. Apply disk-managed changes on disk. For a Studio-only repair, return the self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

## Phase 3 — Verify and stop

- Check that both arms match in the front view, the copied pivots line up, and every copied joint or weld points to the right-side copy or its intended torso connection.
- **Founder Studio check (3 minutes).** In Eclipse Animator, select TestBot and pose the right shoulder and one lower joint in a disposable animation. Confirm the right arm moves independently, its decorations follow, and both arms return to a matching rest pose.
- Stop for Founder approval and report what changed and what was verified.
