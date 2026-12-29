--!strict
-- Pass 4: the server's duel. Pure (World, Controller, DuelNet), so the offline specs run the same session the server
-- script wraps in remotes.
--
-- Two fighter slots, assigned by the server in join order; a third player waits for a free slot. Each fighter has its
-- own Controller (movement rules unchanged, the kinematic fall: no client ragdoll feeds the server), so position,
-- velocity, footing, falls and get-ups are decided here.
--
-- Stepping. A client sends one quantized record (DuelNet.Tick) per fixed step, numbered from 1. The server steps a
-- fighter once per record, in order, paced by server time: each fighter banks Simulation.StepRate steps per second
-- (at most Duel.MaxLead seconds' worth), and a step needs a record. When no record has arrived for Duel.StaleTime
-- (the client is unavailable), the server steps neutral records instead (no move, no sprint, no Space, the last aim),
-- at the same pace, and marks the fighter stale: its input is cleared, it does not run on. A record already stepped is
-- a duplicate and ignored; one more than Duel.MaxQueue ahead is dropped. Nothing is stepped before the first packet.
--
-- Reconciling. Each packet carries the client's predicted position and mode after its newest record, and the
-- generation of the last correction the client applied. When the check differs from the server's state after the same
-- record (by more than Duel.CheckTolerance, or in mode), the server sends a correction: its full state after record S
-- (its newest stepped), a new generation G, and how numbering goes on from there:
--   continue  the client has already sent records past S (it is ahead, e.g. a hit only the server saw). Those records
--             are real input: the server keeps them, the client replays them on the corrected state. No pause.
--   rebase    the client is behind S (its records were stepped neutral during a hitch, or it restarted). The client
--             drops its unconfirmed records and numbers on from S + 1. The server holds the fighter at S, stepping
--             nothing, until the first packet of generation G arrives (at most Duel.RecoverTimeout; after that the
--             client counts as unavailable again and neutral steps resume). Packets of an older generation are
--             ignored entirely: their records were numbered before the rebase, and their Space presses never replay.
-- Only packets of the current generation carry checks or end a hold, so input already in flight cannot restart the
-- old numbering or trigger another correction. A packet claiming a generation the server never sent is refused.
-- Corrections are sent at most every Duel.CorrectionInterval; packets of an old generation can ask for a fresh one
-- only after Duel.RecoverTimeout, so a client that never answers is not sent full states over and over.
--
-- Items (Phase 2, DuelItems). The sword and the rock are one server-owned pool; each fighter has its own hand (what it
-- holds, its throw charge). Pickup, power and throw presses are edges inside the same records as movement, so each is
-- decided exactly once, when its record is stepped: a duplicate or already-stepped record is ignored, a record queued
-- before a rebase is cleared, a packet of an old generation after a rebase is ignored entirely, and a continue keeps
-- the queued records (stepped once; the client's replay is only its own prediction). Generations never repeat for a
-- player id across assignments, so packets of a previous occupant of the slot are old-generation packets of the new
-- fighter and are ignored. Two presses for one item in the same server step resolve in stepping order (it alternates
-- between slots every step, so neither slot is always first); the second finds the item taken and is refused.
--
-- Sword (Phase 3). The primary button (left) is an edge pair inside the records too: a press throws when a throw is
-- pending, else starts a sword swing (Swing.begin); a release lets a tap cut quick or a hold cut committed; a cancel edge
-- drops a drawn swing. Each fighter owns a Swing; its aim is the record's, its timing runs once per stepped record.
--
-- Simulation time and contact. Every fighter steps on one shared integer tick timeline (tick * STEP seconds). A fighter's
-- stamp is fixed by its record number: record `seq` is at tick `seq + tickOffset`, whatever batches its records arrive in
-- (a neutral step stamps like a real one). The offset is set once, at the fighter's first step after it joins or is
-- rebased: that update's j-th of n steps lands at (the session's current tick) - (n - j), so fighters that start at
-- different times simply have different offsets. It is never recomputed from later batch sizes. A step is never stamped
-- after the current tick (it stays queued), and stamps are contiguous. The one exception is time the bank clamp throws away
-- (Duel.MaxLead): the offset moves forward by those whole ticks, a declared gap that counts as filed with the fighter's
-- previous snapshot. In each update the planned steps of all fighters are processed in tick order, and for each tick:
--   (a) every fighter due at that tick steps movement, items and swing timing (no sweep);
--   (b) one snapshot of every fighter's six hit regions (FighterBody) is taken, and each fighter due now files its snapshot
--       under this tick (a bounded ring per fighter, cleared on a rebase), advancing its `coveredTick`; then pending sweeps
--       whose targets are covered (or departed) are resolved, never by deadline;
--   (c) each due swing in its active window sweeps its blade from the previous pose to the new one against the arena
--       boxes and the OTHER fighters' boxes as they were at this tick (the latest snapshot at or before it)
--       (Strike.firstContact: the nearest contact in time wins, so an arm in front of the torso or a crate edge
--       intercepts it);
--   (d) every sweep's contact is applied after all sweeps (a swing ends with its first contact), then logged.
-- A sweep at tick t is judged at once only when every opponent is covered at t: its `coveredTick` (the last tick whose pose
-- is final: advanced only by filing the next contiguous tick or by a declared gap, so a later snapshot never covers an
-- undeclared gap) is t or later, or it is holding, not started, or absent. Otherwise the sweep waits in the attacker's pending
-- queue (at most DuelSession.MaxPending; the oldest is forced out on overflow) and the swing keeps advancing provisionally
-- with no cue and no hit counted. Pending sweeps resolve oldest first, each against the arena and the opponents' snapshots
-- for ITS tick, as soon as every opponent is covered at it. Only after every tick of the update has been processed does the
-- bounded fallback run: a sweep older than `contactDeadline` (default StaleTime + 2 steps) is judged against the snapshots as
-- filed. The first sweep with a contact is the swing's one final result: its cue and `hits` event are published
-- (HitEvent.verdict says how it was decided; poseSeq is the opponent record whose snapshot was used), the swing is set as an
-- immediate hit would have left it by now, and the swing's other pending sweeps are dropped. A target that left or was
-- replaced is dropped from the test (a cue never names a newcomer); a target's rebase resolves everything aimed at it before
-- its snapshots are cleared; an attacker that leaves loses its queue; a new swing reaching Active first resolves the old
-- queue. Movement, items and throws never wait on a verdict.
-- Nothing in (c) depends on which fighter was stepped first, so mirroring the inputs across the slots mirrors the
-- outcome. (Only the pickup race of two presses in one step still uses the alternating order of the Phase 2 rule.)
-- Shoves follow the same timeline: a shove record's intent waits (queueShove) until every fighter due at its tick has
-- filed its ShoveSample, and resolves in (b) against the samples of that tick (before the sweeps of (c), whose geometry a
-- shove never changes). A defender whose records are late is waited for at most `contactDeadline`, then judged on its
-- newest sample at or before the tick.
-- A sample is filed before a deferred verdict on the target's own cut can be known, so the recovery bonus is not read from
-- it alone: every contact is kept by the record it was made on (Fighter.cutStops), and a shove counts the target's records
-- since then (recoveringAt), exactly as if the verdict had been immediate. A sweep before the shove's tick is always
-- decided by then (its opponent, the shover, covers that tick; a deadline forces sweeps before later shoves).

local Tuning = require(script.Parent.Tuning)
local World = require(script.Parent.World)
local Controller = require(script.Parent.Controller)
local DuelNet = require(script.Parent.DuelNet)
local DuelItems = require(script.Parent.DuelItems)
local Swing = require(script.Parent.Swing)
local Shove = require(script.Parent.Shove)
local DuelEdges = require(script.Parent.DuelEdges)
local Strike = require(script.Parent.Strike)
local Posture = require(script.Parent.Posture)
local FighterBody = require(script.Parent.FighterBody)
local DuelInjury = require(script.Parent.DuelInjury)

local Duel = Tuning.Duel
local RATE = Tuning.Simulation.StepRate
local STEP = 1 / RATE

local DuelSession = {}
DuelSession.__index = DuelSession

-- Contacts kept per fighter (Fighter.cutStops): more than the cuts that fit in the shove sample ring.
local CUT_STOPS = 8

-- Most unresolved sweeps one attacker may queue; the oldest is forced out past this.
DuelSession.MaxPending = 32

export type Spawn = { position: Vector3, facing: Vector3 }

export type HistoryEntry = { seq: number, position: Vector3, mode: number }

-- One stepped record, planned before it is simulated (see DuelSession.step).
type Planned = { seq: number, stamp: number, tick: DuelNet.Tick, hold: DuelItems.Hold?, throwHold: DuelItems.Hold?, stale: boolean }

export type HitDamage = {
	dealt: number,
	after: number,
	threshold: number,
	broke: boolean,
	down: boolean,
	ignored: string?,
	dropped: string?,
}

-- One sword contact, appended to Session.hits (Phase 3): the HitCue fields plus who and when. `time` is the simulation
-- timestamp of the contact's step, `seq` the attacker's record, `update` the DuelSession.step call.
export type HitEvent = {
	attacker: number,
	seq: number,
	update: number,
	time: number,
	serial: number,
	swing: number,
	target: number,
	region: string?,
	part: string,
	result: string,
	cut: string,
	point: Vector3,
	poseTime: number?, -- the timestamp of the target's box snapshot used (nil: target 0)
	poseSeq: number?, -- the record seq of that snapshot (nil: target 0; diagnostic)
	verdict: string, -- "immediate" | "deferred" | "deadline" | "departed" | "rebase" | "overflow"
	resolved: number, -- session time the verdict was made
	-- Pass 4 Task 1: what the contact did to the target's components (nil for an arena contact, or no damage applied:
	-- the target left or was replaced before the verdict).
	damage: HitDamage?,
}

-- One item impact, appended to Session.impacts (Pass 4 Task 2 Phase 4): the DuelItems event plus when. No damage or stagger
-- (Task 3); `thrower` is the slot that released the item.
export type ImpactLogEvent = {
	item: string,
	serial: number,
	target: number,
	region: string?,
	point: Vector3,
	speed: number,
	time: number,
	thrower: number,
}

-- A shove waiting for its verdict: the attacker's side of its tick, and the occupant of each opponent slot then.
export type ShoveIntent = {
	seq: number,
	tick: number,
	t: number,
	position: Vector3,
	aim: Vector3, -- planar
	targets: { { slot: number, fighter: Fighter } },
}

-- What a shove reads of a target, filed after each of its steps.
export type ShoveSample = {
	tick: number,
	position: Vector3,
	velocity: Vector3,
	mode: string,
	stumbleBlend: number,
	seq: number, -- the record it was filed after
	swing: number, -- Swing.swings then
	cutting: boolean, -- that released cut was still under way: Active or its Recovery
	recovering: boolean, -- in its Recovery, as far as was known when filed
	destroyed: boolean,
}

-- A contact that ended a cut: from the record after `seq` it is in Recovery for `steps` - 1 records, whenever the verdict
-- was made. Record numbers, not ticks: the swing advances once per record, and they run on through a rebase.
export type CutStop = { swing: number, seq: number, steps: number }

-- A sweep waiting for its verdict (see the header): the captured sweep, the swing it belongs to, and the occupant of each
-- opponent slot when it was made.
export type Pending = {
	seq: number,
	t: number,
	tick: number, -- the integer simulation tick of t
	request: Swing.Sweep,
	swing: number,
	activeTime: number, -- the swing's Active time at the sweep
	targets: { { slot: number, fighter: Fighter } },
}

export type Fighter = {
	id: number,
	name: string,
	slot: number,
	assignment: number, -- server-issued identity of this slot assignment (session-wide counter); never changes for the same fighter
	controller: Controller.Controller,
	started: boolean, -- a first packet arrived: from then on the fighter is paced by server time
	nextSeq: number, -- the next record to step
	queue: { [number]: DuelNet.Tick },
	samples: { [number]: { hold: DuelItems.Hold, exact: boolean } }, -- hand sample per queued record seq (see takeRecords)
	throwSamples: { [number]: DuelItems.Hold }, -- launch sample per queued throw record seq (packet.throws), written once
	queued: number,
	maxReceived: number, -- highest record seq taken from the current generation (or kept across a continue)
	last: DuelNet.Tick?, -- the last record stepped (a neutral step keeps its aim); before the first step, a neutral record aimed along the spawn's facing
	budget: number, -- steps banked
	lastReal: number, -- session time a real record was last stepped (or the client last resumed)
	tokens: number, -- packets this fighter may still send (Duel.MaxPacketsPerSecond)
	checks: { [number]: DuelNet.Check },
	checkCount: number,
	history: { HistoryEntry? }, -- ring by seq
	generation: number, -- of the last correction or assignment sent (0: the first assignment)
	correctionSeq: number, -- the record seq that correction was taken after
	rebased: boolean, -- the last correction renumbered the client from correctionSeq + 1
	holding: boolean, -- after a rebase: nothing is stepped until the client's first packet of `generation`
	needsCorrection: boolean,
	shove: Shove.Shove, -- Phase 10: this fighter's shove timers (stepped with its records, identical to the owner's prediction)
	shoves: number, -- shove records this fighter made (the pose's counter)
	shoved: number, -- shoves that took effect on it
	shoveResult: number, -- its newest shove: 0 none, 1 hit, 2 blocked, 3 out of range or facing, 4 refused (DuelNet.PoseShove)
	shoveImmuneUntil: number, -- simulation time (tick * STEP) until which another shove on it counts at Tuning.Shove.RepeatScale
	shoveIntents: { ShoveIntent }, -- shoves awaiting a verdict (bounded: the cooldown outlasts the deadline)
	shoveHistory: { ShoveSample }, -- as boxHistory: bounded, cleared on a rebase
	cutStops: { CutStop }, -- its newest cuts' contacts (bounded)
	interruptUntil: number, -- Phase 9: session time before which a rock impact cannot interrupt this fighter's swing again
	lastInterruptKey: string, -- the item impact ("item:serial") that last interrupted it: a repeated delivery does nothing
	lastCorrection: number,
	stale: boolean,
	hand: DuelItems.Hand, -- what the fighter holds and its throw charge (empty at a new assignment)
	swing: Swing.Swing, -- the fighter's sword swing (no scene: the session sweeps it, see DuelSession.step)
	posture: Posture.State, -- head and torso posture from the aim, as the view computes it (shapes the hit boxes)
	lastHit: DuelNet.HitCue?, -- the fighter's newest sword contact
	injury: DuelInjury.DuelInjury, -- component damage and its limits (fresh at a new assignment, kept across a resync)
	throwCap: number, -- the injury's throw cap, passed to DuelItems.stepHand
	destroyedAt: number?, -- session time the fighter was destroyed (head or torso broken); it is restored Duel.DisabledResetTime later
	damagedSerial: number, -- the newest of its own contacts (Swing.Hit.serial, strictly increasing) already applied as damage
	pending: { Pending }, -- sweeps awaiting a verdict, oldest first (bounded by DuelSession.MaxPending)
	plan: { Planned },
	bodyBoxes: { Strike.Box }?, -- cached hit boxes, cleared whenever the fighter steps
	boxHistory: { { time: number, tick: number, seq: number, boxes: { Strike.Box } } }, -- the boxes after each step by simulation timestamp (bounded; cleared on a rebase)
	tickOffset: number?, -- record seq is stamped at tick seq + tickOffset (nil until its first step, and after a rebase)
	lastTick: number?, -- the stamp of its newest planned step
	gap: number, -- ticks declared skipped (bank clamp) since lastTick
	discard: number, -- fraction of a step thrown away by the bank clamp, not yet whole
	coveredTick: number, -- the last tick whose pose is final (filed, or declared skipped)
	hold: DuelItems.Hold?, -- the last valid hand report, in the body frame (cleared when it picks an item up)
	-- Counters for F3 and the specs.
	stepped: number,
	staleSteps: number,
	packets: number,
	oldPackets: number, -- packets of an older generation (in flight across a correction)
	duplicates: number,
	dropped: number,
	limited: number,
	corrections: number,
	resyncs: number,
	holdTime: number, -- seconds spent holding after rebases, in all
	lastError: number, -- studs between the last failed check and the server
}

export type Message = {
	to: number,
	kind: string, -- "assign" | "correction" | "waiting"
	assignment: number?, -- "assign" only: the fighter's assignment identity (PoseFighter.assignment of its snapshots)
	slot: number?,
	seq: number?,
	generation: number?,
	rebase: boolean?,
	spawn: Vector3?,
	facing: Vector3?,
	state: { [string]: any }?,
	shove: { cooldown: number, recovery: number }?, -- seconds left on the fighter's shove timers after record `seq`
}

export type Session = typeof(setmetatable(
	{} :: {
		world: World.World,
		spawns: { Spawn },
		slots: { [number]: Fighter },
		assignments: number, -- last assignment identity issued
		waiting: { { id: number, name: string } },
		outbox: { Message },
		time: number,
		items: DuelItems.Pool,
		arena: { Strike.Box }, -- the arena's boxes (Strike.worldBoxes), built once
		contactDeadline: number, -- seconds after a sweep's time at which an unresolved verdict is forced
		hits: { HitEvent }, -- every sword contact in order (the oldest are dropped past Tuning.Duel.HitLog)
		impacts: { ImpactLogEvent }, -- every item impact on a fighter or (first, hard) the arena (the oldest dropped past Tuning.Duel.ImpactLog)
		itemTime: number, -- fixed steps owed to the items in flight
		stepCount: number,
		timelineBreaks: number, -- re-anchors forced by a non-contiguous stamp (diagnostic; expected 0)
		generationFloor: number, -- the lowest generation the next new fighter starts at (above every earlier one)
	},
	DuelSession
))

local function planar(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

-- Slot 1 at `spawn` facing `facing`; slot 2 mirrored through `center` (the crate), facing the other way.
function DuelSession.spawnsFor(spawn: Vector3, facing: Vector3, center: Vector3): { Spawn }
	local flat = planar(facing).Unit
	local mirrored = Vector3.new(2 * center.X - spawn.X, spawn.Y, 2 * center.Z - spawn.Z)
	return { { position = spawn, facing = flat }, { position = mirrored, facing = -flat } }
end

-- `available` lists the item ids whose assets exist in the place (all items when omitted).
function DuelSession.new(world: World.World, spawns: { Spawn }, available: { string }?): Session
	return setmetatable({
		world = world,
		spawns = spawns,
		slots = {},
		assignments = 0,
		waiting = {},
		outbox = {},
		time = 0,
		items = DuelItems.new(world, available),
		arena = Strike.worldBoxes(world),
		contactDeadline = Duel.StaleTime + 2 * STEP,
		hits = {},
		impacts = {},
		itemTime = 0,
		stepCount = 0,
		timelineBreaks = 0, -- steps that broke the contiguous stamp rule and were re-anchored (diagnostic; expected 0)
		generationFloor = 0,
	}, DuelSession)
end

function DuelSession.fighterOf(self: Session, id: number): Fighter?
	for _, fighter in self.slots do
		if fighter.id == id then
			return fighter
		end
	end
	return nil
end

local function clearQueue(fighter: Fighter)
	table.clear(fighter.queue)
	table.clear(fighter.samples)
	table.clear(fighter.throwSamples)
	fighter.queued = 0
	table.clear(fighter.checks)
	fighter.checkCount = 0
end

-- The boxes of `slot`'s fighter as they were at time t: its latest snapshot at or before t, else its oldest, else
-- `fallback` (or its boxes now). Also returns the snapshot's timestamp.
local function boxesAt(self: Session, slot: number, t: number, fallback: { Strike.Box }?): ({ Strike.Box }, number, number?)
	local history = self.slots[slot].boxHistory
	local best: { Strike.Box }? = nil
	local bestTime = -math.huge
	local bestSeq: number? = nil
	for _, entry in history do
		if entry.time <= t + 1e-9 and entry.time >= bestTime then
			best, bestTime, bestSeq = entry.boxes, entry.time, entry.seq
		end
	end
	if best == nil and #history > 0 then
		local oldest = history[1]
		for _, entry in history do
			if entry.time < oldest.time then
				oldest = entry
			end
		end
		best, bestTime, bestSeq = oldest.boxes, oldest.time, oldest.seq
	end
	if best ~= nil then
		return best, bestTime, bestSeq
	end
	return fallback or self:bodyBoxes(slot), t, nil
end

-- Whether every recorded opponent is covered at tick t: it is holding or not started (it files nothing), or its coveredTick
-- has reached t. A newer snapshot alone never covers t: the ticks between may still be coming.
local function covered(targets: { { slot: number, fighter: Fighter } }, t: number): boolean
	for _, target in targets do
		local fighter = target.fighter
		if fighter.started and not fighter.holding and fighter.coveredTick < t then
			return false
		end
	end
	return true
end

-- Sync the fighter's swing and throw to its injuries (arm, leg and destroyed limits).
-- Phase 9: a rock (or any item) that strikes a fighter breaks a sword preparation still Held. Server-only: a crate or wall
-- impact has target 0 (the flight stops there), a flight strikes a fighter once, and the key makes a repeated delivery
-- of the same impact a no-op. The swing's own phase decides the rest (Idle, a cut after its release and a grip or injury
-- cancel are all untouched). The owner learns it through the pose's Swing state (interrupts, interrupted), which its
-- client restores before replaying its later records; no correction is needed, the position does not change.
local function applyInterrupt(self: Session, event: DuelItems.ImpactEvent)
	local rule = Tuning.Interrupt
	local victim = if event.target ~= 0 then self.slots[event.target] else nil
	if victim == nil or event.item ~= rule.Item or event.region == nil or event.speed < rule.MinSpeed then
		return false
	end
	if not table.find(rule.Regions, event.region) then
		return false
	end
	local key = event.item .. ":" .. event.serial
	if key == victim.lastInterruptKey or self.time < victim.interruptUntil then
		return false
	end
	if not victim.swing:interrupt() then
		return false
	end
	victim.lastInterruptKey = key
	victim.interruptUntil = self.time + rule.Immunity
	victim.bodyBoxes = nil
	return true
end

-- Phase 10-11: the shove. The attacker's own rules are applied in its record (queueShove: Shove.tryStart through
-- DuelEdges.startsShove: upright, no cut or pending throw, off cooldown; the same call the owner's prediction makes), so its
-- timers never wait on anything. Who it reaches is the server's alone and is judged against ONE snapshot: every fighter's
-- ShoveSample for the shove's tick, filed after all fighters due at that tick stepped, so the stepping order cannot matter
-- (see the header). The nearest opponent within Reach (planar) and MaxDy, inside the facing cone of the record's aim, with
-- nothing in the arena on a low ray between them (the crate), standing (Upright or Stumble, not destroyed; Fallen and
-- GettingUp are immune so dropped gear stays contestable). The kick goes through Controller.shove: a stable target steps; a
-- sideways, stumbling or committed-recovery one is easier to unbalance; a repeat within Immunity counts at RepeatScale;
-- falls come from the balance physics, never from here. The target's swing and items are untouched (no disarm) and it
-- gets a correction so its prediction adopts the push. Each record is stepped once, so a resent bit cannot shove twice.
local function queueShove(self: Session, attacker: Fighter, state: Controller.State, record: DuelNet.Tick, seq: number, tick: number)
	local upright = state.mode == "Upright"
	if not DuelEdges.startsShove(attacker.shove, record, upright, attacker.swing:busy(), attacker.hand.mode) then
		attacker.shoveResult = 4 -- refused: no timers start and the counter does not move (a mashed bit cannot spam the cue)
		return
	end
	local targets: { { slot: number, fighter: Fighter } } = {}
	for slot = 1, #self.spawns do
		local other = self.slots[slot]
		if other and other ~= attacker then
			table.insert(targets, { slot = slot, fighter = other })
		end
	end
	table.insert(attacker.shoveIntents, {
		seq = seq,
		tick = tick,
		t = tick * STEP,
		position = state.position,
		aim = planar(DuelNet.aimOf(record)),
		targets = targets,
	})
end

local function sampleOf(fighter: Fighter, tick: number, seq: number): ShoveSample
	local state = fighter.controller:getState()
	local swing = fighter.swing
	-- A released cut (quick or committed). A feint's and a rock interrupt's recovery are not locked.
	local cutting = swing.locked and (swing.phase == "Active" or swing.phase == "Recovery")
	return {
		tick = tick,
		position = state.position,
		velocity = state.velocity,
		mode = state.mode,
		stumbleBlend = state.stumbleBlend,
		seq = seq,
		swing = swing.swings,
		cutting = cutting,
		recovering = cutting and swing.phase == "Recovery",
		destroyed = fighter.destroyedAt ~= nil,
	}
end

-- The fighter's sample at `tick`: its latest at or before it, else its oldest, else its state now (as boxesAt does).
local function sampleAt(fighter: Fighter, tick: number): ShoveSample
	local best: ShoveSample? = nil
	local oldest: ShoveSample? = nil
	for _, sample in fighter.shoveHistory do
		if sample.tick <= tick and (best == nil or sample.tick >= (best :: ShoveSample).tick) then
			best = sample
		end
		if oldest == nil or sample.tick < (oldest :: ShoveSample).tick then
			oldest = sample
		end
	end
	return best or oldest or sampleOf(fighter, tick, fighter.nextSeq - 1)
end

-- Whether the sampled fighter was in a released cut's recovery, by its cut's verdict: where a contact ended that swing
-- before the sample, the records since the contact decide (the swing may not have heard of it when the sample was filed,
-- and would then still be Active, or in a recovery that ends later). Otherwise the swing ran its own course.
local function recoveringAt(fighter: Fighter, sample: ShoveSample): boolean
	for _, stop in fighter.cutStops do
		local since = sample.seq - stop.seq
		if stop.swing == sample.swing and since > 0 then
			return sample.cutting and since < stop.steps
		end
	end
	return sample.recovering
end

type ShoveVerdict = {
	attacker: Fighter,
	intent: ShoveIntent,
	result: number,
	target: Fighter?,
	push: Vector3,
	kick: number,
	speed: number,
}

-- Judge one shove against the snapshot of its tick. Changes nothing.
local function judgeShove(self: Session, attacker: Fighter, intent: ShoveIntent): ShoveVerdict
	local rule = Tuning.Shove
	local from = intent.position
	local verdict: ShoveVerdict =
		{ attacker = attacker, intent = intent, result = 3, target = nil, push = Vector3.new(0, 0, 0), kick = 0, speed = 0 }
	local bestDistance = math.huge
	local bestSample: ShoveSample? = nil
	local recovering = false
	for _, entry in intent.targets do
		if self.slots[entry.slot] ~= entry.fighter then
			continue -- left, or the slot has a new occupant
		end
		local theirs = sampleAt(entry.fighter, intent.tick)
		local offset = planar(theirs.position - from)
		local distance = offset.Magnitude
		if distance > rule.Reach or math.abs(theirs.position.Y - from.Y) > rule.MaxDy then
			continue
		end
		if distance > 1e-6 and offset.Unit:Dot(intent.aim.Unit) < rule.ConeCos then
			continue
		end
		-- In reach and facing: cover next, then stance.
		local floor = self.world:groundAt(from.X, from.Z, from.Y + 0.5) or 0
		local low = Vector3.new(0, floor + rule.CoverHeight, 0)
		local blocked =
			self.world:sweep(Vector3.new(from.X, 0, from.Z) + low, Vector3.new(theirs.position.X, 0, theirs.position.Z) + low, 0)
		if blocked ~= nil then
			verdict.result = 2
			continue
		end
		if (theirs.mode ~= "Upright" and theirs.mode ~= "Stumble") or theirs.destroyed then
			if verdict.result ~= 2 then
				verdict.result = 4
			end
			continue
		end
		if distance < bestDistance then
			verdict.target, bestSample, bestDistance = entry.fighter, theirs, distance
			recovering = recoveringAt(entry.fighter, theirs)
		end
	end
	-- 3 (nobody in reach and facing) is the default; cover and stance outrank it only when something was there.
	local target = verdict.target
	if target == nil then
		return verdict
	end
	local theirs = bestSample :: ShoveSample
	local push = planar(theirs.position - from)
	push = if push.Magnitude > 1e-6 then push.Unit else intent.aim.Unit
	local across = (theirs.velocity - push * theirs.velocity:Dot(push)).Magnitude
	local repeated = intent.t < target.shoveImmuneUntil
	verdict.push = push
	verdict.kick, verdict.speed = Shove.kick(across, theirs.stumbleBlend, repeated, recovering)
	return verdict
end

-- Publish one judged shove. The counter and the result move together: a client reads the result when the counter rises.
-- The kick lands on the target's body as it is now, which may refuse it (down since the shove's tick).
local function applyShove(verdict: ShoveVerdict)
	local attacker, target = verdict.attacker, verdict.target
	local result = verdict.result
	if target ~= nil then
		if target.controller:shove(verdict.push, verdict.kick, verdict.speed) then
			result = 1
			target.shoved = (target.shoved + 1) % 256
			target.shoveImmuneUntil = verdict.intent.t + Tuning.Shove.Immunity
			target.needsCorrection = true
			target.bodyBoxes = nil
		else
			result = 4
		end
	end
	attacker.shoves = (attacker.shoves + 1) % 256 -- a shove that started: the counter clients cue on
	attacker.shoveResult = result
end

-- Resolve every ready shove, oldest tick first; all shoves of one tick are judged before any is applied, so a mutual shove
-- lands both ways. Ready: every recorded opponent is covered at the tick (or departed), or, with `deadlines`, the shove is
-- contactDeadline old, or `force` aims at it.
local function resolveShoves(self: Session, deadlines: boolean, force: Fighter?)
	while true do
		local tick = math.huge
		local ready: { { attacker: Fighter, intent: ShoveIntent } } = {}
		for slot = 1, #self.spawns do
			local attacker = self.slots[slot]
			if attacker == nil then
				continue
			end
			for _, intent in attacker.shoveIntents do
				local present = {}
				local aimed = false
				for _, entry in intent.targets do
					if self.slots[entry.slot] == entry.fighter then
						table.insert(present, entry)
						aimed = aimed or entry.fighter == force
					end
				end
				local due = aimed or covered(present, intent.tick) or (deadlines and self.time >= intent.t + self.contactDeadline - 1e-9)
				if due and intent.tick <= tick then
					if intent.tick < tick then
						tick = intent.tick
						table.clear(ready)
					end
					table.insert(ready, { attacker = attacker, intent = intent })
				end
			end
		end
		if #ready == 0 then
			return
		end
		local verdicts = {}
		for _, entry in ready do
			table.remove(entry.attacker.shoveIntents, table.find(entry.attacker.shoveIntents, entry.intent) :: number)
			table.insert(verdicts, judgeShove(self, entry.attacker, entry.intent))
		end
		for _, verdict in verdicts do
			applyShove(verdict)
		end
	end
end

local function syncLimits(fighter: Fighter)
	local injury = fighter.injury
	fighter.swing:setLimits(injury:gripSide() or 1, injury:canCommit(), injury:canSwing())
	fighter.throwCap = injury:throwCap()
end

-- A fighter's swing ends at simulation time `time` (its holding arm broke, or a head or torso break disabled it): cancel the
-- swing and drop the queued sweeps after `time`, which never publish a cue or damage. Sweeps at or before `time` (an
-- earlier or simultaneous trade) still resolve normally. Safe from inside any drain: drain, resolveAimedAt and enqueue
-- each take an entry off a queue before resolving it and re-read #queue afterwards, and an attacker never hits itself.
local function stopAfter(victim: Fighter, time: number, reason: string)
	victim.swing:cancel(reason)
	-- Samples it filed after `time` while the verdict was still unknown: that swing was already over.
	for _, sample in victim.shoveHistory do
		if sample.tick * STEP > time + 1e-9 then
			sample.cutting, sample.recovering = false, false
		end
	end
	for index = #victim.pending, 1, -1 do
		if victim.pending[index].t > time + 1e-9 then
			table.remove(victim.pending, index)
		end
	end
	for index = #victim.shoveIntents, 1, -1 do
		if victim.shoveIntents[index].t > time + 1e-9 then
			table.remove(victim.shoveIntents, index)
			victim.shoveResult = 4 -- refused, as an on-time verdict would have refused the record
		end
	end
end

-- Feed one final contact to the Pass 3 Damage rules, once, and apply what the break does to the target fighter
-- (PlayerInjury.apply's consequences). `victim` is the fighter that owned the hit box AND still holds its slot with the
-- same assignment (nil: it left or was replaced: no damage). Arena contacts (target 0) deal none. Every verdict (immediate,
-- deferred, deadline, departed, rebase, overflow) ends in publishHit, which calls this exactly once per contact; the
-- attacker's Swing.Hit.serial only ever rises, so `damagedSerial` also refuses a repeated contact.
local function applyDamage(self: Session, attacker: Fighter, hit: Swing.Hit, target: number, victim: Fighter?, time: number): HitDamage?
	if target == 0 or victim == nil or hit.region == nil or self.slots[target] ~= victim then
		return nil
	end
	if hit.serial <= attacker.damagedSerial then
		return nil
	end
	attacker.damagedSerial = hit.serial
	local injury = victim.injury
	local gripBefore = injury:gripSide()
	local event = injury.damage:apply(hit.region, hit.result, hit.cut)
	local dropped: string? = nil
	if event.broke then
		local region = hit.region
		if region == "LeftArm" or region == "RightArm" then
			local lostSide = if region == "RightArm" then 1 else -1
			if lostSide == gripBefore then
				-- The holding arm: the swing and any throw end, and the held item falls once, as a disconnect drops it.
				stopAfter(victim, time, "arm lost")
				local item = self.items:drop(victim.hand, victim.controller:getState() :: any, victim.hold, victim.slot)
				if item ~= nil then
					dropped = item.id
				end
			end
		elseif region == "LeftLeg" or region == "RightLeg" then
			victim.controller:setLegs(not injury:isBroken("LeftLeg"), not injury:isBroken("RightLeg"))
		end
		if event.down then
			-- Disabled at `time`: its queued sweeps after it never publish. The body goes down, so its later records cannot
			-- swing or throw either (DuelItems.applyRecord drops the item and ends the hand off its feet).
			stopAfter(victim, time, "disabled")
			victim.controller:destroy(region .. " destroyed")
			if victim.destroyedAt == nil then
				victim.destroyedAt = self.time
			end
		end
	end
	syncLimits(victim)
	victim.bodyBoxes = nil
	return {
		dealt = event.dealt,
		after = event.after,
		threshold = event.threshold,
		broke = event.broke,
		down = event.down,
		ignored = event.ignored,
		dropped = dropped,
	}
end

-- Publish one final sword contact: the attacker's newest cue and the session's hit log (and its damage).
local function publishHit(
	self: Session,
	attacker: Fighter,
	seq: number,
	time: number,
	hit: Swing.Hit,
	target: number,
	poseTime: number?,
	verdict: string,
	poseSeq: number?,
	victim: Fighter?
)
	-- Every contact ends its cut here, whatever the verdict's delay: the shove reads it (recoveringAt).
	local steps = math.ceil(Swing.recoveryLength(hit.cut :: Swing.Kind, true) * RATE - 1e-6)
	table.insert(attacker.cutStops, { swing = hit.swing, seq = seq, steps = steps })
	if #attacker.cutStops > CUT_STOPS then
		table.remove(attacker.cutStops, 1)
	end
	local damage = applyDamage(self, attacker, hit, target, victim, time)
	local cue: DuelNet.HitCue = {
		serial = hit.serial,
		swing = hit.swing,
		target = target,
		region = hit.region,
		part = hit.part,
		result = hit.result,
		cut = hit.cut,
		point = hit.point,
	}
	attacker.lastHit = cue
	table.insert(self.hits, {
		attacker = attacker.slot,
		seq = seq,
		update = self.stepCount,
		time = time,
		serial = cue.serial,
		swing = cue.swing,
		target = cue.target,
		region = cue.region,
		part = cue.part,
		result = cue.result,
		cut = cue.cut,
		point = cue.point,
		poseTime = if target ~= 0 then poseTime else nil,
		poseSeq = if target ~= 0 then poseSeq else nil,
		verdict = verdict,
		resolved = self.time,
		damage = damage,
	})
	if #self.hits > Duel.HitLog then
		table.remove(self.hits, 1)
	end
end

-- Judge one queued sweep (already removed from the queue) against the arena and the snapshots of the opponents it
-- recorded, for ITS time. A contact is the swing's final result: published, the swing settled, the rest of the queue
-- dropped. Returns whether it decided the swing.
local function resolveEntry(self: Session, attacker: Fighter, entry: Pending, verdict: string): boolean
	local boxes: { Strike.Box } = table.clone(self.arena)
	local owner: { [Strike.Box]: number } = {}
	local poses: { [number]: number } = {}
	local poseSeqs: { [number]: number? } = {}
	local departed = false
	for _, target in entry.targets do
		if self.slots[target.slot] ~= target.fighter then
			departed = true -- left, or the slot has a new occupant: never test against (or name) a newcomer
		else
			local list, poseTime, poseSeq = boxesAt(self, target.slot, entry.t, nil)
			poses[target.slot] = poseTime
			poseSeqs[target.slot] = poseSeq
			for _, box in list do
				table.insert(boxes, box)
				owner[box] = target.slot
			end
		end
	end
	if departed and verdict == "deferred" then
		verdict = "departed"
	end
	local scene: Strike.Scene = { boxes = boxes, target = nil, removed = {} }
	local hit = Swing.contact(entry.request, scene)
	if hit == nil then
		return false
	end
	Swing.settle(attacker.swing, hit, entry.swing, entry.activeTime)
	attacker.bodyBoxes = nil
	local target = if hit.region ~= nil then (owner[hit.box] or 0) else 0
	local victim: Fighter? = nil
	for _, t in entry.targets do
		if t.slot == target and self.slots[t.slot] == t.fighter then
			victim = t.fighter
		end
	end
	publishHit(self, attacker, entry.seq, entry.t, hit, target, poses[target], verdict, poseSeqs[target], victim)
	table.clear(attacker.pending)
	return true
end

-- Resolve the attacker's queue oldest first until it is empty, `stop` says to wait, or a contact decides the swing.
-- `forceVerdict` resolves everything regardless ("departed" still wins when a target left).
local function drain(self: Session, attacker: Fighter, forceVerdict: string?, deadlines: boolean)
	local queue = attacker.pending
	while #queue > 0 do
		local entry = queue[1]
		local verdict: string? = nil
		local departed = false
		for _, target in entry.targets do
			if self.slots[target.slot] ~= target.fighter then
				departed = true
			end
		end
		if departed then
			verdict = "departed"
		elseif forceVerdict ~= nil then
			verdict = forceVerdict
		elseif covered(entry.targets, entry.tick) then
			verdict = "deferred"
		elseif deadlines and self.time >= entry.t + self.contactDeadline - 1e-9 then
			verdict = "deadline"
		else
			return
		end
		table.remove(queue, 1)
		if resolveEntry(self, attacker, entry, verdict :: string) then
			return
		end
	end
end

-- Resolve every attacker's ready queue (covered, aimed at a departed target, and with `deadlines` also past its deadline).
local function resolvePending(self: Session, deadlines: boolean)
	for slot = 1, #self.spawns do
		local attacker = self.slots[slot]
		if attacker and #attacker.pending > 0 then
			drain(self, attacker, nil, deadlines)
		end
	end
end

-- A target's snapshots are about to go (rebase): decide every sweep aimed at it first, from all attackers.
local function resolveAimedAt(self: Session, target: Fighter)
	for slot = 1, #self.spawns do
		local attacker = self.slots[slot]
		if attacker and attacker ~= target and #attacker.pending > 0 then
			-- Entries ahead of an aimed one stay ordered: force the oldest-first prefix up to the last aimed entry.
			local last = 0
			for index, entry in attacker.pending do
				for _, t in entry.targets do
					if t.fighter == target then
						last = index
					end
				end
			end
			for _ = 1, last do
				local queue = attacker.pending
				if #queue == 0 then
					break
				end
				local entry = table.remove(queue, 1) :: Pending
				local departed = false
				for _, t in entry.targets do
					if self.slots[t.slot] ~= t.fighter then
						departed = true
					end
				end
				if resolveEntry(self, attacker, entry, if departed then "departed" else "rebase") then
					break
				end
			end
		end
	end
end

-- Queue a sweep; past the cap the oldest is forced out first. When that decides the swing, the new sweep belongs to a
-- swing already over and is dropped.
local function enqueue(self: Session, attacker: Fighter, entry: Pending)
	local queue = attacker.pending
	if #queue >= DuelSession.MaxPending then
		local oldest = table.remove(queue, 1) :: Pending
		if resolveEntry(self, attacker, oldest, "overflow") then
			return
		end
	end
	table.insert(queue, entry)
end

-- A new generation starting after the newest stepped record. `rebase` renumbers the client from there (and holds the
-- fighter until it answers); otherwise the client keeps its numbering and replays its later records.
local function newGeneration(self: Session, fighter: Fighter, rebase: boolean)
	if rebase then
		resolveShoves(self, false, fighter) -- shoves aimed at it are decided on the samples it had, before they are cleared
	end
	fighter.generation += 1
	fighter.correctionSeq = fighter.nextSeq - 1
	fighter.rebased = rebase
	fighter.holding = rebase and fighter.started
	fighter.needsCorrection = false
	fighter.lastCorrection = self.time
	table.clear(fighter.checks)
	fighter.checkCount = 0
	if rebase then
		-- Anything queued was numbered before the rebase (a release among it never comes): a swing still being drawn is lost.
		if fighter.swing.phase == "Held" then
			fighter.swing:cancel("rebase")
		end
		clearQueue(fighter)
		resolveAimedAt(self, fighter) -- sweeps aimed at it are decided on the boxes it had, before they are cleared
		table.clear(fighter.boxHistory) -- boxes from before the correction are never used after it
		table.clear(fighter.shoveHistory)
		fighter.tickOffset = nil -- its next step anchors a new timeline
		fighter.lastTick = nil
		fighter.gap = 0
		fighter.discard = 0
		fighter.coveredTick = -math.huge
		fighter.maxReceived = fighter.correctionSeq
	end
end

local function stateMessage(fighter: Fighter, kind: string): Message
	return {
		to = fighter.id,
		kind = kind,
		slot = fighter.slot,
		seq = fighter.correctionSeq,
		generation = fighter.generation,
		rebase = fighter.rebased,
		shove = { cooldown = fighter.shove.cooldown, recovery = fighter.shove.recovery },
		state = DuelNet.capture(fighter.controller:getState()),
	}
end

local function assignMessage(self: Session, fighter: Fighter): Message
	local message = stateMessage(fighter, "assign")
	message.assignment = fighter.assignment
	local spawn = self.spawns[fighter.slot]
	message.spawn = spawn.position
	message.facing = spawn.facing
	return message
end

-- A player arrives: the lowest free slot, or the waiting list. Returns the slot, or nil while waiting.
function DuelSession.join(self: Session, id: number, name: string?): number?
	local existing = self:fighterOf(id)
	if existing then
		return existing.slot
	end
	local slot: number? = nil
	for index = 1, #self.spawns do
		if self.slots[index] == nil then
			slot = index
			break
		end
	end
	if slot == nil then
		for _, entry in self.waiting do
			if entry.id == id then
				return nil
			end
		end
		table.insert(self.waiting, { id = id, name = name or tostring(id) })
		table.insert(self.outbox, { to = id, kind = "waiting" })
		return nil
	end
	local spawn = self.spawns[slot]
	self.assignments += 1
	local fighter: Fighter = {
		id = id,
		name = name or tostring(id),
		slot = slot,
		assignment = self.assignments,
		controller = Controller.new(self.world, spawn.position, spawn.facing),
		started = false,
		nextSeq = 1,
		queue = {},
		samples = {},
		throwSamples = {},
		queued = 0,
		maxReceived = 0,
		last = DuelNet.aimed(spawn.facing),
		budget = 0,
		lastReal = 0,
		tokens = Duel.MaxPacketsPerSecond,
		checks = {},
		checkCount = 0,
		history = table.create(Duel.History),
		generation = self.generationFloor, -- never equal to a generation an earlier occupant's packets carry
		correctionSeq = 0,
		rebased = true,
		holding = false,
		needsCorrection = false,
		shove = Shove.new(),
		shoves = 0,
		shoved = 0,
		shoveResult = 0,
		shoveImmuneUntil = -math.huge,
		shoveIntents = {},
		shoveHistory = {},
		cutStops = {},
		interruptUntil = -math.huge,
		lastInterruptKey = "",
		lastCorrection = -math.huge,
		stale = false,
		hand = DuelItems.newHand(),
		swing = Swing.new(nil),
		posture = Posture.new(),
		lastHit = nil,
		injury = DuelInjury.new(),
		throwCap = 1,
		destroyedAt = nil,
		damagedSerial = 0,
		pending = {},
		plan = {},
		bodyBoxes = nil,
		boxHistory = {},
		tickOffset = nil,
		lastTick = nil,
		gap = 0,
		discard = 0,
		coveredTick = -math.huge,
		hold = nil,
		stepped = 0,
		staleSteps = 0,
		packets = 0,
		oldPackets = 0,
		duplicates = 0,
		dropped = 0,
		limited = 0,
		corrections = 0,
		resyncs = 0,
		holdTime = 0,
		lastError = 0,
	}
	self.slots[slot] = fighter
	table.insert(self.outbox, assignMessage(self, fighter))
	return slot
end

-- A (re)started client asks where it stands: its fighter's current state as a new generation, renumbered from the
-- newest stepped record. Returns false when the player has no slot (it is told it waits).
function DuelSession.resync(self: Session, id: number): boolean
	local fighter = self:fighterOf(id)
	if fighter == nil then
		for _, entry in self.waiting do
			if entry.id == id then
				table.insert(self.outbox, { to = id, kind = "waiting" })
			end
		end
		return false
	end
	newGeneration(self, fighter, true)
	fighter.resyncs += 1
	table.insert(self.outbox, assignMessage(self, fighter))
	return true
end

-- A player leaves (or disconnects): its slot, queued input, checks and controller go with it, and the first waiting
-- player takes the slot. Returns the slot freed, or nil.
function DuelSession.leave(self: Session, id: number): number?
	for index = #self.waiting, 1, -1 do
		if self.waiting[index].id == id then
			table.remove(self.waiting, index)
		end
	end
	for index = #self.outbox, 1, -1 do
		if self.outbox[index].to == id then
			table.remove(self.outbox, index)
		end
	end
	local fighter = self:fighterOf(id)
	if fighter == nil then
		return nil
	end
	local slot = fighter.slot
	self.slots[slot] = nil
	clearQueue(fighter)
	table.clear(fighter.pending) -- its unresolved sweeps go with it
	resolvePending(self, true) -- sweeps aimed at it end now, on the arena only, before a newcomer takes the slot
	resolveShoves(self, false) -- and shoves aimed only at it
	-- A held item leaves the hand once, from the last valid hold pose, with the fighter's last velocity.
	self.items:drop(fighter.hand, fighter.controller:getState(), fighter.hold, fighter.slot)
	self.generationFloor = math.max(self.generationFloor, fighter.generation + 1)
	local nextUp = table.remove(self.waiting, 1)
	if nextUp then
		self:join(nextUp.id, nextUp.name)
	end
	return slot
end

local function historyAt(fighter: Fighter, seq: number): HistoryEntry?
	local entry = fighter.history[seq % Duel.History + 1]
	if entry and entry.seq == seq then
		return entry
	end
	return nil
end

local function judge(fighter: Fighter, check: DuelNet.Check, position: Vector3, mode: number)
	local error = (check.position - position).Magnitude
	if error > Duel.CheckTolerance or check.mode ~= mode then
		fighter.needsCorrection = true
		fighter.lastError = error
	end
end

-- A packet's hand report (already decoded; kept only within bounds) is the client's sample at the packet's newest
-- record, seq L. The sample belongs to that record, not to the arrival: an exact sample (L == seq) is written once and
-- never replaced; a record first queued from a packet whose L is later holds that report provisionally, until an exact
-- one arrives; duplicates and out-of-order packets never overwrite. The stepper applies the sample of the record it steps
-- to fighter.hold (used for drops); a throw does not use it. A throw record launches from its own captured sample,
-- packet.throws[seq] (validated, written once per seq, only for a queued record that has THROW_BIT), else from the
-- default hold. It never reads a movement report, so the launch does not depend on arrival order.
local function takeRecords(fighter: Fighter, packet: DuelNet.InputPacket)
	local hold = DuelItems.acceptHold(packet.hand)
	local newest = packet.first + #packet.ticks - 1
	for index, tick in packet.ticks do
		local seq = packet.first + index - 1
		if seq < fighter.nextSeq then
			fighter.duplicates += 1
		elseif fighter.queue[seq] ~= nil then
			fighter.duplicates += 1
			local sample = fighter.samples[seq]
			if hold ~= nil and seq == newest and (sample == nil or not sample.exact) then
				fighter.samples[seq] = { hold = hold, exact = true }
			end
		elseif seq >= fighter.nextSeq + Duel.MaxQueue then
			fighter.dropped += 1
		else
			fighter.queue[seq] = tick
			fighter.queued += 1
			if seq > fighter.maxReceived then
				fighter.maxReceived = seq
			end
			if hold ~= nil then
				fighter.samples[seq] = { hold = hold, exact = seq == newest }
			end
		end
	end
	local requested: { DuelNet.ThrowSample } = packet.throws or {}
	for _, entry in requested do
		local seq = entry.seq
		local index = seq - packet.first + 1
		local own = packet.ticks[index]
		local queued = fighter.queue[seq]
		if own ~= nil and DuelNet.throws(own) and queued ~= nil and DuelNet.throws(queued) and fighter.throwSamples[seq] == nil then
			local accepted = DuelItems.acceptHold(entry.hand)
			if accepted ~= nil then
				fighter.throwSamples[seq] = accepted
			end
		end
	end
end

-- One input packet from player `id` (already decoded and bounded by DuelNet.decodeInput). Returns whether it was
-- taken, and why not.
function DuelSession.receive(self: Session, id: number, packet: DuelNet.InputPacket): (boolean, string)
	local fighter = self:fighterOf(id)
	if fighter == nil then
		return false, "no slot"
	end
	if fighter.tokens < 1 then
		fighter.limited += 1
		return false, "rate"
	end
	if packet.ack > fighter.generation then
		return false, "unknown generation"
	end
	fighter.tokens -= 1
	fighter.packets += 1
	if not fighter.started then
		fighter.started = true
		fighter.lastReal = self.time
	end
	if packet.ack < fighter.generation then
		-- In flight across a correction. After a rebase its records belong to the old numbering: ignore all of it.
		-- After a continue its records are real input the client replays too: keep them. Never a check.
		fighter.oldPackets += 1
		if fighter.rebased then
			if not fighter.holding and self.time - fighter.lastCorrection >= Duel.RecoverTimeout then
				-- Still the old generation long after: the client did not get the correction. Send a fresh one.
				fighter.needsCorrection = true
			end
			return false, "old generation"
		end
		takeRecords(fighter, packet)
		return true, "old generation"
	end
	if fighter.holding then
		-- The first packet built on the rebased state: step its records from correctionSeq + 1.
		fighter.holding = false
		fighter.lastReal = self.time
	end
	takeRecords(fighter, packet)
	local check = packet.check
	if check and check.seq > fighter.correctionSeq then
		if check.seq < fighter.nextSeq then
			-- Already stepped (the record came late, or was stepped neutral): judge it against the history.
			local entry = historyAt(fighter, check.seq)
			if entry then
				judge(fighter, check, entry.position, entry.mode)
			else
				fighter.needsCorrection = true -- too old to judge: send the current state
			end
		elseif check.seq < fighter.nextSeq + Duel.MaxQueue and fighter.checks[check.seq] == nil then
			fighter.checks[check.seq] = check
			fighter.checkCount += 1
		end
	end
	return true, ""
end

-- Plan the fighter's steps for this update: which records it steps, in order (it banks Simulation.StepRate steps per
-- second and a step needs a record, or a neutral one once the client is stale). Nothing is simulated yet.
local function plan(self: Session, fighter: Fighter, dt: number, now: number)
	table.clear(fighter.plan)
	fighter.tokens = math.min(Duel.MaxPacketsPerSecond, fighter.tokens + dt * Duel.MaxPacketsPerSecond)
	if not fighter.started then
		return
	end
	if fighter.holding then
		if self.time - fighter.lastCorrection < Duel.RecoverTimeout then
			-- Waiting for the client to answer the rebase: the fighter stands where the correction left it.
			fighter.holdTime += dt
			fighter.budget = 0
			return
		end
		fighter.holding = false -- no answer: the client is unavailable again, neutral steps resume
	end
	local banked = fighter.budget + dt * RATE
	fighter.budget = math.min(banked, Duel.MaxLead * RATE)
	if fighter.tickOffset ~= nil and banked > fighter.budget then
		-- Time the clamp throws away is a declared gap: whole ticks move the offset on and count as filed.
		fighter.discard += banked - fighter.budget
		local whole = math.floor(fighter.discard + 1e-9)
		if whole > 0 then
			fighter.discard -= whole
			fighter.tickOffset += whole
			fighter.gap += whole
			fighter.coveredTick = math.min(fighter.coveredTick + whole, now)
		end
	end
	while fighter.budget >= 1 - 1e-9 do
		local seq = fighter.nextSeq
		if fighter.tickOffset ~= nil and seq + fighter.tickOffset > now then
			break -- never stamped in the future: stays queued
		end
		local tick = fighter.queue[seq]
		local sampleHold: DuelItems.Hold? = nil
		local throwHold: DuelItems.Hold? = nil
		local neutral = false
		if tick then
			fighter.queue[seq] = nil
			fighter.queued -= 1
			-- The record's own hand sample becomes the hold from this step on (until the next record with a sample).
			local sample = fighter.samples[seq]
			if sample then
				fighter.samples[seq] = nil
				sampleHold = sample.hold
			end
			-- A throw record launches only from its own captured sample (packet.throws); missing or invalid: the default
			-- hold. Never a movement report, so the launch cannot depend on which packet arrived first.
			throwHold = fighter.throwSamples[seq]
			fighter.throwSamples[seq] = nil
			fighter.stale = false
			fighter.lastReal = self.time
		elseif self.time - fighter.lastReal > Duel.StaleTime then
			tick = DuelNet.neutral(fighter.last)
			neutral = true
			fighter.stale = true
			fighter.staleSteps += 1
		else
			break
		end
		fighter.last = tick :: DuelNet.Tick
		table.insert(
			fighter.plan,
			{ seq = seq, stamp = 0, tick = tick :: DuelNet.Tick, hold = sampleHold, throwHold = throwHold, stale = neutral }
		)
		fighter.nextSeq = seq + 1
		fighter.budget -= 1
	end
	local steps = #fighter.plan
	if steps > 0 then
		-- The anchor (first step, or first after a rebase): this update's j-th of n steps lands at now - (n - j).
		-- Fixed until a rebase.
		local offset: number = fighter.tickOffset or (now - (steps - 1) - fighter.plan[1].seq)
		fighter.tickOffset = offset
		for _, entry in fighter.plan do
			entry.stamp = entry.seq + offset
		end
		local last = fighter.lastTick
		if last ~= nil and fighter.plan[1].stamp ~= last + 1 + fighter.gap then
			-- Never expected. Recover instead of failing the whole session's step: re-anchor onto the contiguous tick
			-- (never earlier than the last filed one) and count it so a spec can assert it stays 0.
			local expected = last + 1 + fighter.gap
			offset = expected - fighter.plan[1].seq
			fighter.tickOffset = offset
			for _, entry in fighter.plan do
				entry.stamp = entry.seq + offset
			end
			self.timelineBreaks += 1
		end
		fighter.lastTick = fighter.plan[steps].stamp
		fighter.gap = 0
	end
end

-- The fighter's hit boxes now (cached until it steps).
function DuelSession.bodyBoxes(self: Session, slot: number): { Strike.Box }
	local fighter = self.slots[slot]
	if fighter == nil then
		return {}
	end
	local cached = fighter.bodyBoxes
	if cached then
		return cached
	end
	local state = fighter.controller:getState()
	local swing = fighter.swing
	local pose = if swing.phase == "Idle"
		then nil
		else swing:pose(
			Swing.waist(state.position, state.crouch, state.stumbleBlend),
			FighterBody.combatShoulder(state, swing.aim, swing.side)
		)
	local boxes = FighterBody.boxes(state, { posture = fighter.posture, swing = pose, broken = fighter.injury:broken() })
	fighter.bodyBoxes = boxes
	return boxes
end

type Due = {
	fighter: Fighter,
	entry: Planned,
	angle: number?,
	waist: Vector3,
	shoulder: Vector3?, -- when sweeping: the holding arm's combat shoulder after this step (FighterBody.combatShoulder)
	hit: Swing.Hit?,
	owner: { [Strike.Box]: number }?,
	poses: { [number]: number }?, -- snapshot time used per opponent slot
	poseSeqs: { [number]: number? }?, -- record seq of that snapshot (diagnostic)
	deferred: boolean, -- the sweep went to the pending queue
}

-- (a) One fighter's step at one timestamp: movement, items and swing timing. No sweep.
local function advance(self: Session, fighter: Fighter, entry: Planned): Due
	local record = entry.tick
	local seq = entry.seq
	if entry.hold then
		fighter.hold = entry.hold
	end
	-- The shove's recovery slows this step's movement (the timers as the last step left them), then the timers advance:
	-- the owner's prediction applies its record the same way and DuelEdges.stepFighter steps its Shove.
	DuelNet.apply(fighter.controller, record, STEP, Shove.moveScale(fighter.shove))
	Shove.step(fighter.shove, STEP)
	fighter.stepped += 1
	fighter.bodyBoxes = nil
	local state = fighter.controller:getState()
	local hand = fighter.hand
	local swing = fighter.swing
	local pendingBefore = hand.mode ~= "Idle"
	-- Items: decided once, here, from the record (a fall drops the held item, a press picks up or throws). A swing under
	-- way refuses a power press.
	local event = self.items:applyRecord(
		fighter.slot,
		hand,
		record,
		state,
		fighter.hold,
		STEP,
		entry.throwHold,
		swing:busy() or Shove.busy(fighter.shove),
		fighter.throwCap,
		fighter.injury:canPickUp()
	)
	if event == "picked" then
		fighter.hold = nil
	end
	local onFeet = DuelItems.onFeet(state.mode)
	-- The sword: the record's aim, then its edges, then the swing's own time (a fall or a lost item cancels it).
	local item = if hand.held ~= 0 then self.items:itemAt(hand.held) else nil
	local heldId: string? = if item ~= nil and item.status == "Held" then item.id else nil
	swing:setAim(DuelNet.aimOf(record), DuelNet.pitchOf(record))
	-- A pending throw has priority over a cut: the left press starts a swing only with no throw pending before or after
	-- this record's power edges, and none thrown by it.
	if
		DuelNet.primaryDown(record)
		and onFeet
		and not pendingBefore
		and hand.mode == "Idle"
		and event ~= "thrown"
		and not Shove.busy(fighter.shove)
	then
		swing:begin(item)
	end
	if DuelNet.primaryUp(record) then
		swing:release()
	end
	if DuelNet.swingCancel(record) then
		-- Phase 7: only a preparation still Held can be called off (a feint); after the release the cut is committed and
		-- a late or crafted bit does nothing. The order is begin, release, then this: a release and a cancel in one record
		-- let the cut go.
		if swing.phase == "Held" then
			swing:feint()
		end
	elseif entry.stale and swing.phase == "Held" then
		swing:cancel("input lost") -- the release may never come: a neutral step stands in for a missing record
	end
	if DuelNet.shoves(record) then
		queueShove(self, fighter, state, record, seq, entry.stamp)
	end
	local angle = Swing.advance(swing, STEP, heldId, onFeet)
	if swing.phase == "Active" and #fighter.pending > 0 and fighter.pending[1].swing ~= swing.swings then
		drain(self, fighter, "deadline", true) -- a new swing starts: the old one's verdicts come first
	end
	-- The posture follows the aim while on its feet and resets when the body is getting up (frozen while fallen).
	if onFeet then
		local aim = DuelNet.aimOf(record)
		local aimYaw = math.atan2(-aim.X, -aim.Z)
		local facingYaw = math.atan2(-state.facing.X, -state.facing.Z)
		Posture.step(fighter.posture, aimYaw - facingYaw, DuelNet.pitchOf(record), state.stumbleBlend, STEP)
	elseif state.mode == "GettingUp" then
		Posture.reset(fighter.posture)
	end
	local mode = DuelNet.modeCode(state.mode)
	fighter.history[seq % Duel.History + 1] = { seq = seq, position = state.position, mode = mode }
	local check = fighter.checks[seq]
	if check then
		fighter.checks[seq] = nil
		fighter.checkCount -= 1
		judge(fighter, check, state.position, mode)
	end
	return {
		fighter = fighter,
		entry = entry,
		angle = angle,
		waist = Swing.waist(state.position, state.crouch, state.stumbleBlend),
		shoulder = if angle ~= nil then FighterBody.combatShoulder(state, swing.aim, swing.side) else nil,
		hit = nil,
		owner = nil,
		poses = nil,
		poseSeqs = nil,
		deferred = false,
	}
end

-- (b) to (d) for the fighters due at one timestamp.
local function contacts(self: Session, due: { Due }, tick: number)
	local time = tick * STEP
	local snapshot: { [number]: { Strike.Box } } = {}
	for slot = 1, #self.spawns do
		if self.slots[slot] then
			snapshot[slot] = self:bodyBoxes(slot)
		end
	end
	-- Every fighter due now records the boxes it has after this step; a sweep reads each other fighter's boxes as they
	-- were at the sweep's timestamp (its latest snapshot at or before it, else its oldest, else its newest boxes).
	local keep = math.ceil(Duel.MaxLead * RATE) * 2 + 4
	for _, entry in due do
		local history = entry.fighter.boxHistory
		table.insert(history, { time = time, tick = tick, seq = entry.entry.seq, boxes = snapshot[entry.fighter.slot] })
		entry.fighter.coveredTick = tick
		if #history > keep then
			table.remove(history, 1)
		end
		local samples = entry.fighter.shoveHistory
		table.insert(samples, sampleOf(entry.fighter, tick, entry.entry.seq))
		if #samples > keep then
			table.remove(samples, 1)
		end
	end
	resolvePending(self, false) -- covered or departed only: a deadline waits until every tick of the update is processed
	resolveShoves(self, false) -- after the sword verdicts above: an attacker they disabled loses its later shoves
	-- A swing settled by a verdict resolved just above (a pending sweep with a contact) is already in Recovery: this step's
	-- sweep lies after its contact, so it is not made.
	for _, entry in due do
		if entry.angle ~= nil and entry.fighter.swing.phase ~= "Active" then
			entry.angle = nil
		end
	end
	for _, entry in due do
		local angle = entry.angle
		if angle ~= nil then
			local fighter = entry.fighter
			local targets: { { slot: number, fighter: Fighter } } = {}
			for slot = 1, #self.spawns do
				if slot ~= fighter.slot and snapshot[slot] ~= nil then
					table.insert(targets, { slot = slot, fighter = self.slots[slot] })
				end
			end
			if #fighter.pending == 0 and covered(targets, tick) then
				-- Every opponent has filed this timestamp (or cannot): judge now, from each opponent's snapshot at it.
				local boxes: { Strike.Box } = table.clone(self.arena)
				local owner: { [Strike.Box]: number } = {}
				local poses: { [number]: number } = {}
				local poseSeqs: { [number]: number? } = {}
				for _, target in targets do
					local list, poseTime, poseSeq = boxesAt(self, target.slot, time, snapshot[target.slot])
					poses[target.slot] = poseTime
					poseSeqs[target.slot] = poseSeq
					for _, box in list do
						table.insert(boxes, box)
						owner[box] = target.slot
					end
				end
				local scene: Strike.Scene = { boxes = boxes, target = nil, removed = {} }
				entry.owner = owner
				entry.poses = poses
				entry.poseSeqs = poseSeqs
				entry.hit = Swing.sweep(fighter.swing, scene, angle, entry.waist, entry.shoulder)
			else
				-- An opponent's pose for this timestamp is not filed yet (or an earlier sweep waits): wait, in order.
				local swing = fighter.swing
				local request = Swing.defer(swing, angle, entry.waist, entry.shoulder)
				entry.deferred = true
				enqueue(self, fighter, {
					seq = entry.entry.seq,
					t = time,
					tick = tick,
					request = request,
					swing = request.swing,
					activeTime = swing.time,
					targets = targets,
				})
			end
		end
	end
	for _, entry in due do
		local angle = entry.angle
		if angle ~= nil then
			local fighter = entry.fighter
			local hit = entry.hit
			Swing.resolve(fighter.swing, angle, hit, true)
			fighter.bodyBoxes = nil
			if hit ~= nil then
				local target = if hit.region ~= nil and entry.owner ~= nil then (entry.owner[hit.box] or 0) else 0
				local poses = entry.poses
				local poseSeqs = entry.poseSeqs
				publishHit(
					self,
					fighter,
					entry.entry.seq,
					time,
					hit,
					target,
					if poses then poses[target] else nil,
					"immediate",
					if poseSeqs then poseSeqs[target] else nil,
					if target ~= 0 then self.slots[target] else nil
				)
			end
		end
	end
end

-- A correction, when one is due and rate-allowed, after the fighter's steps.
local function correct(self: Session, fighter: Fighter)
	if fighter.needsCorrection and self.time - fighter.lastCorrection >= Duel.CorrectionInterval - 1e-9 then
		-- Continue when the client has sent records past the newest stepped one (it is ahead); otherwise rebase.
		newGeneration(self, fighter, fighter.maxReceived < fighter.nextSeq - 1)
		fighter.corrections += 1
		table.insert(self.outbox, stateMessage(fighter, "correction"))
	end
end

-- A destroyed fighter stays disabled for Duel.DisabledResetTime, then the server restores it fully: a new DuelInjury, both
-- legs, a controller reset at its slot spawn, no item, no swing or throw. The client learns of it through a rebase
-- (new generation + a full state message), the same path every resync takes.
local function restoreIfDue(self: Session, fighter: Fighter)
	local at = fighter.destroyedAt
	if at == nil or self.time - at < Duel.DisabledResetTime - 1e-9 then
		return
	end
	self.items:drop(fighter.hand, fighter.controller:getState() :: any, fighter.hold, fighter.slot)
	fighter.hold = nil
	fighter.controller:reset()
	fighter.controller:setLegs(true, true)
	fighter.injury = DuelInjury.new()
	fighter.destroyedAt = nil
	fighter.swing:cancel("restored")
	Shove.reset(fighter.shove)
	table.clear(fighter.shoveIntents)
	syncLimits(fighter)
	Posture.reset(fighter.posture)
	fighter.bodyBoxes = nil
	newGeneration(self, fighter, true)
	fighter.corrections += 1
	table.insert(self.outbox, stateMessage(fighter, "correction"))
end

-- Advance server time by dt (any length: each fighter steps in fixed steps as its records allow). See the header for the
-- order: every step gets a timestamp, and steps at one timestamp resolve contact together.
function DuelSession.step(self: Session, dt: number)
	self.time += dt
	self.stepCount += 1
	local count = #self.spawns
	local now = math.floor(self.time * RATE + 1e-6) -- the current simulation tick
	-- Rotation order: only the pickup race of two presses in one step depends on it.
	local order: { Fighter } = {}
	for offset = 0, count - 1 do
		local fighter = self.slots[(offset + self.stepCount) % count + 1]
		if fighter then
			table.insert(order, fighter)
			plan(self, fighter, dt, now)
		end
	end
	local first, last = math.huge, -math.huge
	for _, fighter in order do
		local steps = #fighter.plan
		if steps > 0 then
			first = math.min(first, fighter.plan[1].stamp)
			last = math.max(last, fighter.plan[steps].stamp)
		end
	end
	for tick = first, last do
		local due: { Due } = {}
		for _, fighter in order do
			local entry = fighter.plan[1] and fighter.plan[tick - fighter.plan[1].stamp + 1]
			if entry ~= nil then
				table.insert(due, advance(self, fighter, entry))
			end
		end
		if #due > 0 then
			contacts(self, due, tick)
		end
	end
	resolvePending(self, true) -- the bounded fallback, after every eligible catch-up step
	resolveShoves(self, true)
	for _, fighter in order do
		table.clear(fighter.plan)
		correct(self, fighter)
		restoreIfDue(self, fighter)
	end
	-- Items in flight move after the fighters, in fixed steps.
	self.itemTime += dt
	while self.itemTime >= STEP - 1e-9 do
		local slots: { number } = {}
		for slot in self.slots do
			table.insert(slots, slot)
		end
		table.sort(slots)
		for _, event in
			self.items:step(
				STEP,
				function(slot: number)
					return self:bodyBoxes(slot)
				end,
				slots,
				function(slot: number)
					local fighter = self.slots[slot]
					return if fighter then fighter.assignment else 0
				end
			)
		do
			applyInterrupt(self, event)
			table.insert(self.impacts, {
				item = event.item,
				serial = event.serial,
				target = event.target,
				region = event.region,
				point = event.point,
				speed = event.speed,
				time = self.time,
				thrower = event.thrower,
			})
			if #self.impacts > Duel.ImpactLog then
				table.remove(self.impacts, 1)
			end
		end
		self.itemTime -= STEP
	end
end

-- Messages queued since the last call (assignments, corrections, waiting notices), oldest first.
function DuelSession.drain(self: Session): { Message }
	local out = self.outbox
	self.outbox = {}
	return out
end

-- Every fighter's pose (with its last accepted aim), for DuelNet.encodePose.
function DuelSession.poseSources(self: Session): { DuelNet.PoseSource }
	local out = {}
	for slot = 1, #self.spawns do
		local fighter = self.slots[slot]
		if fighter then
			-- The last accepted aim: only a stepped record (real, or neutral holding the aim) changes it.
			local aim = fighter.last or DuelNet.aimed(self.spawns[slot].facing)
			table.insert(out, {
				slot = slot,
				assignment = fighter.assignment,
				userId = fighter.id,
				lastSeq = fighter.nextSeq - 1,
				stale = fighter.stale,
				yaw = aim.yaw,
				pitch = aim.pitch,
				state = fighter.controller:getState(),
				hand = DuelItems.copyHand(fighter.hand),
				swing = fighter.swing:capture(),
				shove = {
					shoves = fighter.shoves,
					shoved = fighter.shoved,
					result = fighter.shoveResult,
					cooldown = fighter.shove.cooldown,
					recovery = fighter.shove.recovery,
				},
				lastHit = fighter.lastHit,
				damage = fighter.injury:values(),
			})
		end
	end
	return out
end

-- Every item as the pose snapshot carries it, for DuelNet.encodePose.
function DuelSession.poseItems(self: Session): { DuelNet.PoseItem }
	return self.items:poseItems()
end

-- Sweeps the slot's attacker has waiting for a verdict.
function DuelSession.pendingCount(self: Session, slot: number): number
	local fighter = self.slots[slot]
	return if fighter then #fighter.pending else 0
end

function DuelSession.count(self: Session): number
	local n = 0
	for _ in self.slots do
		n += 1
	end
	return n
end

return DuelSession
