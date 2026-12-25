Edit on disk and keep Rojo on **34872**. The Opus orchestrator may run a scoped Roblox Studio playtest only when it judges the expected validation benefit moderate to high, even if it costs more tokens. Delegate all other work as described below. If a Studio-only change needs manual Founder action, provide one self-contained Edit-mode Command Bar snippet and exactly three brief manual steps.

# Claude implementation prompt — Shear-Force Pass 4, Phase 2 follow-up — Preserve the launch sample across input batches

You are the **Opus 5.5 orchestrator**. Use **two Sonnet 5.5 agents at medium effort**. Delegate implementation and offline checks, agree on the wire contract before editing, and review the integrated output.

## 1. Baseline and reproduction

- Work in `kasotoru/Shear-Force`. Fetch `origin/claude/pass-04-two-player-duel` and `origin/codex/pass-04-phase-02-batched-throw-prompt`. Start from the exact reviewed commit `283d499cd42109002619e0f9ecbbfb1eed406deb` (`283d499`). Verify the starting commit and copy only `docs/milestones/PASS-04/PHASE-02-BATCHED-THROW-FIX-PROMPT.md` from the prompt branch. Use a separate worktree if needed to preserve local work. Read `HANDOFF.md`.
- Fix the remaining batched-throw case. Preserve the existing cancellation fix, single-item ownership, independent charges, retrieval, drop on fall or disconnect, movement recovery, and solo practice. Duel hits, shoves, dodges, and rematches remain deferred.
- Reproduce the issue through the real input codec. Put the same throw before the last record in each of two overlapping batches. Give the batches different valid hand samples for their newest records. Deliver the batches in both orders. The reviewed build throws once per run but changes the launch origin by **1.801 studs** and velocity by **2.819 studs/s**. The existing ordering test puts the sample on the throw record itself, so it misses this path.
- If this pass is on track to exceed **20% of the current prompt's available usage**, stop at the nearest safe checkpoint. Briefly report what drove the usage, what is complete, what remains, and where to resume. Use the actual usage meter if available and label any estimate.

## 2. Delegate client capture and server association

**Sonnet agent 1 — Client capture and resend**

- Own `Duel.luau` and any necessary changes to `Prediction.luau`. Capture one launch sample when the throw record is created. Every batch that resends that throw must carry the same sample, even after the player moves or turns the camera.
- Use the existing hand pose and aim math so the captured release stays consistent with the preview. Keep retained samples bounded and discard them with their records on a rebase, rejoin, or reset. Preserve M and focus-loss cancellation.

**Sonnet agent 2 — Wire format, server association, and offline specs**

- Own `DuelNet.luau`, `DuelSession.luau`, and the duel item specs. Agree with agent 1 on how each sample identifies its throw record. Validate the association and sample before using it. A later movement report must never supply an earlier throw's launch pose.
- Resolve a throw once from its own valid sample. Define a consistent server fallback for a missing or invalid sample that does not depend on later hand reports. Preserve queue and packet bounds and measure the largest input packet.
- Add a regression for the throw appearing before the last record in the batch. Cover reordered overlaps, loss of the first batch with a later resend, duplicates, and a rebase or rejoin. For the same action and captured sample, require one throw and identical origin, velocity, and charge. Verify the existing exact-sample and cancellation cases still pass.

## 3. Integrate and stop

Run the focused duel, duel item, edge, throw, charge, and interruption specs. Include the hitch and reconnect regressions. Run `python tools/check.py` and `git diff --check`. Update `HANDOFF.md` with the before-and-after measurements, maximum packet size, commands and results, and remaining Studio verification. Record the observed results if you run a scoped playtest.

**Founder Studio check — 8 min.** In a two-client duel, race for the sword and confirm it has one holder. Let the other fighter take the rock. Set different throw powers, then jog and turn while throwing. Compare the preview, visible release, and first impact from both clients. Charge again and free the cursor or switch focus before throwing. The item should stay held and the next charge should start at zero. Finish by checking that a fall or disconnect drops the held item once and the other fighter can retrieve it. Use the offline regressions to verify packet reordering and loss.

**Stop and report. Wait for explicit Founder approval before starting duel hits, shoves, or dodges.**
