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
-- (at most Duel.MaxLead seconds' worth), and a step needs a record. When no record has arrived for Duel.StaleTime,
-- the server steps neutral records instead (no move, no sprint, the last aim), at the same pace, and marks the
-- fighter stale: its input is cleared, it does not run on. A record already stepped is a duplicate and ignored; one
-- more than Duel.MaxQueue ahead is dropped. Nothing is stepped before the fighter's first packet.
--
-- Reconciling. Each packet carries the client's predicted position and mode after its newest record. When that differs
-- from the server's after the same record (by more than Duel.CheckTolerance, or in mode), the server queues a
-- correction: its full state after its newest stepped record (DuelNet.capture), at most every Duel.CorrectionInterval.
-- Checks from packets sent before the client applied the latest correction (`ack`) are ignored. After a correction
-- the server steps no neutral record for Duel.StaleTime (unless the client's records resume first), so a client that
-- fell behind (a long hitch) is not left behind again by neutral steps taken while the correction travels.

local Tuning = require(script.Parent.Tuning)
local World = require(script.Parent.World)
local Controller = require(script.Parent.Controller)
local DuelNet = require(script.Parent.DuelNet)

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
	controller: Controller.Controller,
	started: boolean, -- a first packet arrived: from then on the fighter is paced by server time
	nextSeq: number, -- the next record to step
	queue: { [number]: DuelNet.Tick },
	last: DuelNet.Tick?, -- the last record stepped (a neutral step keeps its aim)
	budget: number, -- steps banked
	lastReal: number, -- session time a real record was last stepped (or the first packet arrived)
	holdUntil: number, -- no neutral steps before this session time (set by a correction)
	tokens: number, -- packets this fighter may still send (Duel.MaxPacketsPerSecond)
	checks: { [number]: DuelNet.Check },
	checkCount: number,
	history: { HistoryEntry? }, -- ring by seq
	correctionSeq: number, -- seq of the last correction (or the assignment, 0)
	needsCorrection: boolean,
	lastCorrection: number,
	stale: boolean,
	-- Counters for F3 and the specs.
	stepped: number,
	staleSteps: number,
	packets: number,
	duplicates: number,
	dropped: number,
	limited: number,
	corrections: number,
	lastError: number, -- studs between the last failed check and the server
}

export type Message = {
	to: number,
	kind: string, -- "assign" | "correction" | "waiting"
	slot: number?,
	seq: number?,
	spawn: Vector3?,
	facing: Vector3?,
	state: { [string]: any }?,
}

export type Session = typeof(setmetatable(
	{} :: {
		world: World.World,
		spawns: { Spawn },
		slots: { [number]: Fighter },
		waiting: { { id: number, name: string } },
		outbox: { Message },
		time: number,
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

function DuelSession.new(world: World.World, spawns: { Spawn }): Session
	return setmetatable({
		world = world,
		spawns = spawns,
		slots = {},
		waiting = {},
		outbox = {},
		time = 0,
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

local function assignMessage(fighter: Fighter, spawn: Spawn): Message
	return {
		to = fighter.id,
		kind = "assign",
		slot = fighter.slot,
		seq = 0,
		spawn = spawn.position,
		facing = spawn.facing,
		state = DuelNet.capture(fighter.controller:getState()),
	}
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
	local fighter: Fighter = {
		id = id,
		name = name or tostring(id),
		slot = slot,
		controller = Controller.new(self.world, spawn.position, spawn.facing),
		started = false,
		nextSeq = 1,
		queue = {},
		last = nil,
		budget = 0,
		lastReal = 0,
		holdUntil = -math.huge,
		tokens = Duel.MaxPacketsPerSecond,
		checks = {},
		checkCount = 0,
		history = table.create(Duel.History),
		correctionSeq = 0,
		needsCorrection = false,
		lastCorrection = -math.huge,
		stale = false,
		stepped = 0,
		staleSteps = 0,
		packets = 0,
		duplicates = 0,
		dropped = 0,
		limited = 0,
		corrections = 0,
		lastError = 0,
	}
	self.slots[slot] = fighter
	table.insert(self.outbox, assignMessage(fighter, spawn))
	return slot
end

-- A (re)started client asks where it stands: its fighter's current state, as an assignment at the newest record
-- stepped. Its later checks count from there. Returns false when the player has no slot (it is told it waits).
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
	local message = assignMessage(fighter, self.spawns[fighter.slot])
	message.seq = fighter.nextSeq - 1
	fighter.correctionSeq = fighter.nextSeq - 1
	fighter.needsCorrection = false
	fighter.holdUntil = self.time + Duel.StaleTime
	table.clear(fighter.checks)
	fighter.checkCount = 0
	-- Records the old client sent after this point are not this client's: forget them.
	table.clear(fighter.queue)
	table.insert(self.outbox, message)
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
	table.clear(fighter.queue)
	table.clear(fighter.checks)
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
	fighter.tokens -= 1
	fighter.packets += 1
	if not fighter.started then
		fighter.started = true
		fighter.lastReal = self.time
	end
	for index, tick in packet.ticks do
		local seq = packet.first + index - 1
		if seq < fighter.nextSeq or fighter.queue[seq] ~= nil then
			fighter.duplicates += 1
		elseif seq >= fighter.nextSeq + Duel.MaxQueue then
			fighter.dropped += 1
		else
			fighter.queue[seq] = tick
		end
	end
	local check = packet.check
	if check and packet.ack == fighter.correctionSeq and check.seq > fighter.correctionSeq then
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
	fighter.budget = math.min(fighter.budget + dt * RATE, Duel.MaxLead * RATE)
	while fighter.budget >= 1 - 1e-9 do
		local seq = fighter.nextSeq
		local tick = fighter.queue[seq]
		if tick then
			fighter.queue[seq] = nil
			fighter.stale = false
			fighter.lastReal = self.time
			fighter.holdUntil = -math.huge
		elseif self.time - fighter.lastReal > Duel.StaleTime and self.time >= fighter.holdUntil then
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
		fighter.needsCorrection = false
		fighter.lastCorrection = self.time
		fighter.holdUntil = self.time + Duel.StaleTime
		fighter.correctionSeq = fighter.nextSeq - 1
		fighter.corrections += 1
		table.clear(fighter.checks)
		fighter.checkCount = 0
		table.insert(self.outbox, {
			to = fighter.id,
			kind = "correction",
			seq = fighter.correctionSeq,
			state = DuelNet.capture(fighter.controller:getState()),
		})
	end
end

-- Advance server time by dt (any length: each fighter steps in fixed steps as its records allow).
function DuelSession.step(self: Session, dt: number)
	self.time += dt
	for slot = 1, #self.spawns do
		local fighter = self.slots[slot]
		if fighter then
			stepFighter(self, fighter, dt)
		end
	end
end

-- Messages queued since the last call (assignments, corrections, waiting notices), oldest first.
function DuelSession.drain(self: Session): { Message }
	local out = self.outbox
	self.outbox = {}
	return out
end

-- Every fighter's pose, for DuelNet.encodePose.
function DuelSession.poseSources(self: Session): { DuelNet.PoseSource }
	local out = {}
	for slot = 1, #self.spawns do
		local fighter = self.slots[slot]
		if fighter then
			table.insert(out, {
				slot = slot,
				userId = fighter.id,
				lastSeq = fighter.nextSeq - 1,
				stale = fighter.stale,
				state = fighter.controller:getState(),
			})
		end
	end
	return out
end

function DuelSession.count(self: Session): number
	local n = 0
	for _ in self.slots do
		n += 1
	end
	return n
end

return DuelSession
