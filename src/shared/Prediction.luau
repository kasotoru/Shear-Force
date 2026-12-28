--!strict
-- Pass 4: the owning client's prediction of its own fighter. Pure, so the offline specs run it against DuelSession.
--
-- The client steps its own Controller with the same quantized record it sends (DuelNet.Tick), so local movement and
-- the camera answer at once. It keeps the last Duel.ReplayTicks records. A server correction (DuelSession) carries
-- the server's full state after record S, a generation and how numbering goes on:
--   continue  the client takes the state and replays its own records after S on top, landing where the server will
--             be once those records arrive (the server keeps them);
--   rebase    the client takes the state as is, drops its unconfirmed records and numbers on from S + 1 (the server
--             holds the fighter at S until the first packet of the new generation).
-- Packets carry the generation applied, so the server tells input built on the corrected state from input in flight.
-- A correction of a generation already applied (a duplicate or late one) is ignored.

local Tuning = require(script.Parent.Tuning)
local Controller = require(script.Parent.Controller)
local DuelNet = require(script.Parent.DuelNet)
local Shove = require(script.Parent.Shove)

local Duel = Tuning.Duel
local STEP = 1 / Tuning.Simulation.StepRate

local Prediction = {}
Prediction.__index = Prediction

export type Prediction = typeof(setmetatable(
	{} :: {
		controller: Controller.Controller,
		seq: number, -- the newest record stepped
		ticks: { [number]: DuelNet.Tick },
		scales: { [number]: number }, -- movement scale a record was stepped with (shove recovery); absent = 1
		generation: number, -- of the last correction or assignment applied
		correctionSeq: number, -- the record seq that correction was taken after
		serverSeq: number, -- the newest record the server reports it has consumed
		corrections: number,
		rebases: number,
		ignored: number, -- corrections of a generation already applied
		lastError: number, -- studs the last correction moved the robot (after replay)
		lastReplay: number, -- records replayed by the last correction
	},
	Prediction
))

function Prediction.new(controller: Controller.Controller, seq: number?, generation: number?): Prediction
	return setmetatable({
		controller = controller,
		seq = seq or 0,
		ticks = {},
		scales = {},
		generation = generation or 0,
		correctionSeq = seq or 0,
		serverSeq = seq or 0,
		corrections = 0,
		rebases = 0,
		ignored = 0,
		lastError = 0,
		lastReplay = 0,
	}, Prediction)
end

-- Predict one fixed step with `tick` (the same record the next packet carries). Returns its seq.
-- `moveScale` (default 1) scales walking for this record, as in a shove recovery; it is kept per seq so a replay agrees.
function Prediction.step(self: Prediction, tick: DuelNet.Tick, dt: number?, moveScale: number?): number
	self.seq += 1
	self.ticks[self.seq] = tick
	self.ticks[self.seq - Duel.ReplayTicks] = nil
	if moveScale ~= nil and moveScale ~= 1 then
		self.scales[self.seq] = moveScale
	end
	self.scales[self.seq - Duel.ReplayTicks] = nil
	DuelNet.apply(self.controller, tick, dt or STEP, moveScale)
	return self.seq
end

-- Correct the movement scale kept for record `seq` (the owner's replay of its Shove timers from the server's state), so a
-- later replay does not slow records for a shove the server refused (or miss one it started).
function Prediction.setScale(self: Prediction, seq: number, moveScale: number)
	self.scales[seq] = nil
	if moveScale ~= 1 then
		self.scales[seq] = moveScale
	end
end

-- The server's shove cooldown after record `seq`: the scales of the records up to it follow from it.
function Prediction.rescale(self: Prediction, seq: number, cooldown: number)
	for at = math.max(1, self.seq - Duel.ReplayTicks + 1), math.min(seq, self.seq) do
		self:setScale(at, Shove.scaleBefore(cooldown, seq - at))
	end
end

-- The server reports it has consumed records up to `seq` (pose snapshots carry it): no need to send them again.
function Prediction.acknowledge(self: Prediction, seq: number)
	if seq > self.serverSeq then
		self.serverSeq = seq
	end
end

-- The next input packet: every record after the correction the server has not consumed (at most Duel.MaxBatch,
-- newest last), the generation applied, and the predicted position and mode after the newest record. nil when there
-- is no record after the last correction yet.
function Prediction.packet(self: Prediction): DuelNet.InputPacket?
	if self.seq <= self.correctionSeq then
		return nil
	end
	local first = math.max(self.serverSeq + 1, self.seq - Duel.MaxBatch + 1, self.correctionSeq + 1)
	first = math.min(first, self.seq)
	local ticks = {}
	for seq = first, self.seq do
		local tick = self.ticks[seq]
		if tick == nil then
			-- Outside the kept records (only after a long stall): start the batch after the gap.
			table.clear(ticks)
			first = seq + 1
		else
			table.insert(ticks, tick)
		end
	end
	if #ticks == 0 then
		return nil
	end
	local state = self.controller:getState()
	return {
		first = first,
		ticks = ticks,
		ack = self.generation,
		check = { seq = self.seq, position = state.position, mode = DuelNet.modeCode(state.mode) },
	}
end

-- Take the server's state after record `seq` (generation `generation`). With `rebase`, or when the client has not
-- reached `seq`, number on from there; otherwise replay the later records. Returns how far the robot moved.
function Prediction.correct(
	self: Prediction,
	seq: number,
	snapshot: { [string]: any },
	generation: number,
	rebase: boolean?,
	dt: number?
): number
	if generation <= self.generation then
		self.ignored += 1
		return 0
	end
	local before = self.controller:getState().position
	DuelNet.restore(self.controller, snapshot)
	self.generation = generation
	self.correctionSeq = seq
	self.corrections += 1
	local replayed = 0
	if rebase or seq >= self.seq then
		self.rebases += 1
		table.clear(self.ticks)
		table.clear(self.scales)
		self.seq = seq
		self.serverSeq = seq
	else
		local last = seq
		for at = seq + 1, self.seq do
			local tick = self.ticks[at]
			if tick == nil then
				break
			end
			DuelNet.apply(self.controller, tick, dt or STEP, self.scales[at])
			last = at
			replayed += 1
		end
		for at = last + 1, self.seq do
			self.ticks[at] = nil
			self.scales[at] = nil
		end
		self.seq = last
		if seq > self.serverSeq then
			self.serverSeq = seq
		end
	end
	self.lastReplay = replayed
	self.lastError = (self.controller:getState().position - before).Magnitude
	return self.lastError
end

-- Pass 4 Task 1: mirror the server's injuries for this fighter (PoseFighter.legMissing / destroyed) into the predicted
-- controller: legs through setLegs (both ways), destruction through destroy (a restore comes as a rebase snapshot, which
-- DuelNet.restore already carries, so a destroyed controller is never cleared here). Returns whether anything changed.
function Prediction.mirrorInjury(self: Prediction, legMissing: { boolean }, destroyed: boolean, reason: string?): boolean
	local controller = self.controller
	local state = controller:getState()
	local changed = false
	local left, right = legMissing[1] == true, legMissing[2] == true
	if state.legMissing[1] ~= left or state.legMissing[2] ~= right then
		controller:setLegs(not left, not right)
		changed = true
	end
	if destroyed and not state.destroyed then
		controller:destroy(reason or "destroyed")
		changed = true
	end
	return changed
end

return Prediction
