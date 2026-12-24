--!strict
-- Pass 4: the owning client's prediction of its own fighter. Pure, so the offline specs run it against DuelSession.
--
-- The client steps its own Controller with the same quantized record it sends (DuelNet.Tick), so local movement and
-- the camera answer at once. It keeps the last Duel.ReplayTicks records. When the server sends a correction (its full
-- state after record `seq`), the client takes that state and replays its own later records on top, so it lands where
-- the server will be once those records arrive. A correction for a record the client has not reached yet (the server
-- stepped neutral records for it while its input was late) is taken as is, and numbering carries on from there.

local Tuning = require(script.Parent.Tuning)
local Controller = require(script.Parent.Controller)
local DuelNet = require(script.Parent.DuelNet)

local Duel = Tuning.Duel
local STEP = 1 / Tuning.Simulation.StepRate

local Prediction = {}
Prediction.__index = Prediction

export type Prediction = typeof(setmetatable(
	{} :: {
		controller: Controller.Controller,
		seq: number, -- the newest record stepped
		ticks: { [number]: DuelNet.Tick },
		ack: number, -- seq of the last correction applied (0: the assignment)
		serverSeq: number, -- the newest record the server reports it has consumed
		corrections: number,
		lastError: number, -- studs the last correction moved the robot (after replay)
		lastReplay: number, -- records replayed by the last correction
	},
	Prediction
))

function Prediction.new(controller: Controller.Controller, seq: number?): Prediction
	return setmetatable({
		controller = controller,
		seq = seq or 0,
		ticks = {},
		ack = seq or 0,
		serverSeq = seq or 0,
		corrections = 0,
		lastError = 0,
		lastReplay = 0,
	}, Prediction)
end

-- Predict one fixed step with `tick` (the same record the next packet carries). Returns its seq.
function Prediction.step(self: Prediction, tick: DuelNet.Tick, dt: number?): number
	self.seq += 1
	self.ticks[self.seq] = tick
	self.ticks[self.seq - Duel.ReplayTicks] = nil
	DuelNet.apply(self.controller, tick, dt or STEP)
	return self.seq
end

-- The server reports it has consumed records up to `seq` (pose snapshots carry it): no need to send them again.
function Prediction.acknowledge(self: Prediction, seq: number)
	if seq > self.serverSeq then
		self.serverSeq = seq
	end
end

-- The next input packet: every record the server has not consumed (at most Duel.MaxBatch, newest last), the last
-- correction applied, and the predicted position and mode after the newest record. nil before the first step.
function Prediction.packet(self: Prediction): DuelNet.InputPacket?
	if self.seq < 1 then
		return nil
	end
	local first = math.max(self.serverSeq + 1, self.seq - Duel.MaxBatch + 1, self.ack + 1)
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
		ack = self.ack,
		check = { seq = self.seq, position = state.position, mode = DuelNet.modeCode(state.mode) },
	}
end

-- Take the server's state after record `seq` and replay the later records. Older corrections than the last one are
-- ignored. Returns how far the robot moved.
function Prediction.correct(self: Prediction, seq: number, snapshot: { [string]: any }, dt: number?): number
	if seq < self.ack then
		return 0
	end
	local before = self.controller:getState().position
	DuelNet.restore(self.controller, snapshot)
	self.ack = seq
	self.corrections += 1
	local replayed = 0
	if seq >= self.seq then
		table.clear(self.ticks)
		self.seq = seq
	else
		local last = seq
		for at = seq + 1, self.seq do
			local tick = self.ticks[at]
			if tick == nil then
				break
			end
			DuelNet.apply(self.controller, tick, dt or STEP)
			last = at
			replayed += 1
		end
		for at = last + 1, self.seq do
			self.ticks[at] = nil
		end
		self.seq = last
	end
	if seq > self.serverSeq then
		self.serverSeq = seq
	end
	self.lastReplay = replayed
	self.lastError = (self.controller:getState().position - before).Magnitude
	return self.lastError
end

return Prediction
