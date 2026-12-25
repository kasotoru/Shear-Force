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

local Tuning = require(script.Parent.Tuning)
local World = require(script.Parent.World)
local Controller = require(script.Parent.Controller)
local DuelNet = require(script.Parent.DuelNet)
local DuelItems = require(script.Parent.DuelItems)

local Duel = Tuning.Duel
local RATE = Tuning.Simulation.StepRate
local STEP = 1 / RATE

local DuelSession = {}
DuelSession.__index = DuelSession

export type Spawn = { position: Vector3, facing: Vector3 }

export type HistoryEntry = { seq: number, position: Vector3, mode: number }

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
	lastCorrection: number,
	stale: boolean,
	hand: DuelItems.Hand, -- what the fighter holds and its throw charge (empty at a new assignment)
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
		itemTime: number, -- fixed steps owed to the items in flight
		stepCount: number,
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
		itemTime = 0,
		stepCount = 0,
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

-- A new generation starting after the newest stepped record. `rebase` renumbers the client from there (and holds the
-- fighter until it answers); otherwise the client keeps its numbering and replays its later records.
local function newGeneration(self: Session, fighter: Fighter, rebase: boolean)
	fighter.generation += 1
	fighter.correctionSeq = fighter.nextSeq - 1
	fighter.rebased = rebase
	fighter.holding = rebase and fighter.started
	fighter.needsCorrection = false
	fighter.lastCorrection = self.time
	table.clear(fighter.checks)
	fighter.checkCount = 0
	if rebase then
		-- Anything queued was numbered before the rebase.
		clearQueue(fighter)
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
		lastCorrection = -math.huge,
		stale = false,
		hand = DuelItems.newHand(),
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
	-- A held item leaves the hand once, from the last valid hold pose, with the fighter's last velocity.
	self.items:drop(fighter.hand, fighter.controller:getState(), fighter.hold)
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

local function stepFighter(self: Session, fighter: Fighter, dt: number)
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
	fighter.budget = math.min(fighter.budget + dt * RATE, Duel.MaxLead * RATE)
	while fighter.budget >= 1 - 1e-9 do
		local seq = fighter.nextSeq
		local tick = fighter.queue[seq]
		local throwHold: DuelItems.Hold? = nil
		if tick then
			fighter.queue[seq] = nil
			fighter.queued -= 1
			-- The record's own hand sample becomes the hold from this step on (until the next record with a sample).
			local sample = fighter.samples[seq]
			if sample then
				fighter.samples[seq] = nil
				fighter.hold = sample.hold
			end
			-- A throw record launches only from its own captured sample (packet.throws); missing or invalid: the default
			-- hold. Never a movement report, so the launch cannot depend on which packet arrived first.
			throwHold = fighter.throwSamples[seq]
			fighter.throwSamples[seq] = nil
			fighter.stale = false
			fighter.lastReal = self.time
		elseif self.time - fighter.lastReal > Duel.StaleTime then
			tick = DuelNet.neutral(fighter.last)
			fighter.stale = true
			fighter.staleSteps += 1
		else
			break
		end
		local record = tick :: DuelNet.Tick
		DuelNet.apply(fighter.controller, record, STEP)
		fighter.last = record
		fighter.stepped += 1
		local state = fighter.controller:getState()
		-- Items: decided once, here, from the record (a fall drops the held item, a press picks up or throws).
		if self.items:applyRecord(fighter.slot, fighter.hand, record, state, fighter.hold, STEP, throwHold) == "picked" then
			fighter.hold = nil
		end
		local mode = DuelNet.modeCode(state.mode)
		fighter.history[seq % Duel.History + 1] = { seq = seq, position = state.position, mode = mode }
		local check = fighter.checks[seq]
		if check then
			fighter.checks[seq] = nil
			fighter.checkCount -= 1
			judge(fighter, check, state.position, mode)
		end
		fighter.nextSeq = seq + 1
		fighter.budget -= 1
	end
	if fighter.needsCorrection and self.time - fighter.lastCorrection >= Duel.CorrectionInterval - 1e-9 then
		-- Continue when the client has sent records past the newest stepped one (it is ahead); otherwise rebase.
		newGeneration(self, fighter, fighter.maxReceived < fighter.nextSeq - 1)
		fighter.corrections += 1
		table.insert(self.outbox, stateMessage(fighter, "correction"))
	end
end

-- Advance server time by dt (any length: each fighter steps in fixed steps as its records allow).
function DuelSession.step(self: Session, dt: number)
	self.time += dt
	self.stepCount += 1
	local count = #self.spawns
	for offset = 0, count - 1 do
		local fighter = self.slots[(offset + self.stepCount) % count + 1]
		if fighter then
			stepFighter(self, fighter, dt)
		end
	end
	-- Items in flight move after the fighters, in fixed steps.
	self.itemTime += dt
	while self.itemTime >= STEP - 1e-9 do
		self.items:step(STEP)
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
			})
		end
	end
	return out
end

-- Every item as the pose snapshot carries it, for DuelNet.encodePose.
function DuelSession.poseItems(self: Session): { DuelNet.PoseItem }
	return self.items:poseItems()
end

function DuelSession.count(self: Session): number
	local n = 0
	for _ in self.slots do
		n += 1
	end
	return n
end

return DuelSession
