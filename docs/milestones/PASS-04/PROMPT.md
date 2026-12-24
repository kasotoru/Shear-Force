Edit on disk and keep Rojo on **34872**. **Do not use the Roblox Studio GUI, click Play, Run, or Start Server, or run a Studio playtest.** If a Studio-only change is needed, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Claude implementation prompt — Shear-Force Pass 4 — Two-player duel

You are Claude Code, the implementation engineer for **Shear-Force**. The Founder owns Studio verification, phase approval, and merge decisions.

## Start here

- Use the dedicated `kasotoru/Shear-Force` checkout. Fetch `origin/claude/pass-03-sword-limb-damage` and `origin/codex/pass-04-prompt`. Start `claude/pass-04-two-player-duel` from the exact Founder-approved Pass 3 commit `68dbcba0deb393ffe8544c3733b89c51235cc3d2` on `origin/claude/pass-03-sword-limb-damage`. Verify the starting commit and copy only `docs/milestones/PASS-04/PROMPT.md` from `origin/codex/pass-04-prompt`. Read `HANDOFF.md`, `README.md`, and the Pass 3 source. Preserve local work by using a separate worktree if needed.
- Build one repeatable two-player duel in the existing arena. Use the existing robot, low crate, authored sword and rock, six-region damage rules, and shoulder and first-person cameras. Retain the solo practice path and keep its debug damage and reset controls scoped to practice.
- Reuse the pinned Rokit tools and current Rojo mapping. If serving, use `rojo serve default.project.json --port 34872`. Check the listener and report if another project owns the port. Leave the two-client Studio test to the Founder.
- Sword swings deal component damage. Throws remain retrievable physics props in this pass. Defer thrown-item damage, armor, blocking, AI, matchmaking, and progression.

## Phase gates and reporting

**Start with Phase 1 only. Stop after every phase and wait for explicit Founder approval before starting the next.** Fix feedback within the current phase and stop again.

At each stop, report what changed, key files and tuning decisions, offline commands and results, and the timed Founder Studio check. Label build and source checks **STATIC** and executed offline specs **SCRIPT-RUNTIME**. Report both-client Studio behavior as pending until the Founder verifies it.

## Phase 1 — Two fighters and responsive replicated movement

- Add a source-configured duel mode with two server-assigned fighter slots and opposing spawns. Keep the two-player arena separate from solo practice. Give each fighter its own controller, footing, fall, and camera state. Keep local input and camera responsive and render the opponent from replicated state.
- Reuse the existing movement rules on the server. Clients send bounded movement and aim intent. The server owns accepted position, velocity, footing, and recovery. Use the same movement logic for any local prediction, reconcile to server state, and smooth the opponent. Keep replication bounded and clear input when it goes stale or the player disconnects.
- Keep ordinary movement and crate interaction familiar. For this prototype, use no passive fighter-to-fighter blocking. Set up repeatable server-side checks for two independent fighters and cleanup.

**Founder Studio check — 6 min.** Start a local server with two clients in duel mode. Move and sprint on each, circle the crate, then clip it and recover with Space. Toggle Q. Both windows should show distinct fighters. Each camera should follow only its own robot, and a fall or recovery should be visible from both clients.

**Stop and report.**

## Phase 2 — Contest the sword and rock

- Run one server-owned pool for `Workspace.ShearForceSword` and `Workspace.ShearForceRock`. Split the current single-player held item, grip, and throw-charge state into per-fighter state. Server-side pickup checks must use the current item state, reach, and obstruction. Resolve two E presses for the same item to one holder.
- Preserve E pickup, right mouse charge and set, and left mouse throw with power pending. The server accepts one throw, runs `ItemFlight`, and replicates ownership, flight, impacts, and settling. Keep the preview responsive on the client using the same launch and flight math. A fall or disconnect drops an item once, and the other fighter can pick it up after it settles.
- Test simultaneous pickup, independent charge, duplicate or stale actions, drop on fall, and retrieval. Keep the crate approach clear and give both spawns comparable access to the contested items.

**Founder Studio check — 7 min.** Rush the same sword on both clients and press E. Verify there is one holder and one sword. Throw it while the other client watches, then retrieve it with that client. Repeat with the rock. Confirm both views agree on which item is held, where it lands, and when it is pickable.

**Stop and report.**

## Phase 3 — Sword hits, shoves, and dodges

- Reuse `Swing`, `Strike`, `Damage`, and `PlayerInjury`. Resolve sword windup, active contact, and damage on the server. Build the opponent's six live hit regions from the authoritative fighter pose using the same rig geometry as the view. Preserve first contact with a limb or arena geometry, one result per swing, and clean versus glance. A client reports input and aim, while the server determines contacts, breaks, drops, and eliminations.
- Keep left mouse tap and hold for sword cuts when no throw is pending. Preserve throw priority. Replicate the swing and impact cues so both fighters see the same result. Reuse Pass 3 thresholds and the surviving-hand, hop, and crawl rules. F3 may inspect state in the duel. Practice-only damage keys cannot change duel state.
- Prototype **F to shove** and **Space to dodge while upright or get up while down**. Use short cooldowns and server-checked range and facing for shove. Feed an accepted shove into the existing physical balance response. A dodge is a short directional step with recovery, with no invulnerability for this slice. Keep Space get-up and the existing injury limits.
- Add offline cases for a moving opponent, the crate intercepting a cut, an arm shielding the torso, an item dropping from a broken grip, and repeated or conflicting inputs.

**Founder Studio check — 9 min.** Use both clients. Land a clean cut and a glance, break the holding arm, and recover the dropped weapon with the other fighter. Check a leg hit and a cut blocked by the crate. Shove once in range and once out of range. Dodge upright, then verify Space still gets a fallen fighter up.

**Stop and report.**

## Phase 4 — Round lifecycle and rematch

- Give the server one round lifecycle: waiting for two fighters, a short visible countdown, active duel, and result. Gate combat during waiting, countdown, and results. Head or torso destruction awards the round to the remaining fighter. A regular fall, arm loss, or leg loss keeps the round going. Resolve simultaneous terminal hits in the same simulation step as a draw and broadcast one result.
- Add a short result display and a ready-for-rematch action for both players. Use R for ready during the result phase. Active-round R cannot reset injuries or items. Reset both fighters, health, poses, timers, charge, swings, and the shared sword and rock once per round. Reject stale actions from the previous round.
- On disconnect, end the active round and return to waiting. Clear the old fighter slot and ownership before admitting the next opponent. Verify several consecutive rounds. Run `python tools/check.py` and update `HANDOFF.md` and `README.md` with duel mode setup, bindings, results, and the Founder checklist.

**Founder Studio check — 10 min.** Play at least three rounds across both clients. Check the countdown, a normal fall that keeps the round alive, a head or torso finish, and a clean rematch with exactly one sword and one rock. Press R during active play to confirm it cannot reset the match. Disconnect one client, reconnect, and confirm the next round starts with clean state.

**Stop, report, and wait for final Founder approval.**
