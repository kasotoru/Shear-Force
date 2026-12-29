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
--
-- Shove recovery slows records, so their movement scales come from the newest authoritative shove timers (a correction's
-- or a pose's, whichever is after the later record; either may arrive first). When those change the scale of a record
-- already replayed on a correction, the records are replayed from that correction again. Timers only describe the
-- records near the shove they count: once a cooldown expires, the older scales are kept as confirmed before.

local Tuning = require(script.Parent.Tuning)
local Controller = require(script.Parent.Controller)
local DuelNet = require(script.Parent.DuelNet)
local Shove = require(script.Parent.Shove)

export type ShoveTimers = { cooldown: number, recovery: number }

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
		starts: { [number]: boolean }, -- records after which a shove was predicted to start (noteShove)
		authority: { seq: number, cooldown: number, recovery: number }?, -- the server's shove timers after `seq`
		timers: ShoveTimers?, -- the shove timers after the newest record, as `authority` and `starts` give them
		base: { [string]: any }?, -- the last correction's state (after record correctionSeq)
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
		starts = {},
		authority = nil :: { seq: number, cooldown: number, recovery: number }?,
		timers = nil :: ShoveTimers?,
		base = nil :: { [string]: any }?,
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
	self.starts[self.seq - Duel.ReplayTicks] = nil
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

-- Whether record `seq` was predicted to start a shove (DuelEdges.stepFighter spent the timers on it).
function Prediction.noteShove(self: Prediction, seq: number, started: boolean)
	if started then
		self.starts[seq] = true
	else
		self.starts[seq] = nil
	end
end

local function setAuthority(self: Prediction, seq: number, cooldown: number, recovery: number?)
	local current = self.authority
	if current ~= nil and seq < current.seq then
		return -- older than what is known
	end
	local left = recovery
	if left == nil then
		local since = Shove.toTicks(Tuning.Shove.Cooldown) - Shove.toTicks(cooldown)
		left = if cooldown <= 1e-9 then 0 else Shove.fromTicks(math.max(0, Shove.toTicks(Tuning.Shove.Recovery) - since))
	end
	self.authority = { seq = seq, cooldown = cooldown, recovery = left :: number }
end

-- The oldest record whose scale timers reading `cooldown` after record `seq` determine. No shove started later than the
-- one they count (or, at zero, within the last cooldown), and the one before it started a whole cooldown earlier, so its
-- recovery had ended before this record. Older records may have been slowed by a shove the timers no longer show.
local function describedFrom(seq: number, cooldown: number): number
	local whole = Shove.toTicks(Tuning.Shove.Cooldown)
	local since = if cooldown <= 1e-9 then 0 else whole - Shove.toTicks(cooldown)
	return seq - since - (whole - Shove.toTicks(Tuning.Shove.Recovery) - 1)
end

-- Recompute the kept records' scales from `authority`: up to its record from the timers there (as far back as they
-- describe), later ones by stepping them with the predicted shoves. Returns whether a record after correctionSeq (one that can be replayed) changed.
local function retime(self: Prediction): boolean
	local authority = self.authority
	if authority == nil then
		return false
	end
	local changed = false
	local function set(at: number, scale: number)
		if at > self.correctionSeq and (self.scales[at] or 1) ~= scale then
			changed = true
		end
		self:setScale(at, scale)
	end
	local oldest = math.max(1, self.seq - Duel.ReplayTicks + 1)
	local from = math.max(oldest, describedFrom(authority.seq, authority.cooldown))
	for at = from, math.min(authority.seq, self.seq) do
		set(at, Shove.scaleBefore(authority.cooldown, authority.seq - at))
	end
	local timers = { cooldown = authority.cooldown, recovery = authority.recovery }
	for at = authority.seq + 1, self.seq do
		if at >= oldest then
			set(at, Shove.moveScale(timers))
		end
		Shove.step(timers, STEP)
		if self.starts[at] then
			Shove.tryStart(timers, true)
		end
	end
	self.timers = timers
	return changed
end

-- Step the records after `from` on the controller. Records after a gap are dropped. Returns how many were replayed.
local function replay(self: Prediction, from: number, dt: number?): number
	local last = from
	for at = from + 1, self.seq do
		local tick = self.ticks[at]
		if tick == nil then
			break
		end
		DuelNet.apply(self.controller, tick, dt or STEP, self.scales[at])
		last = at
	end
	for at = last + 1, self.seq do
		self.ticks[at] = nil
		self.scales[at] = nil
		self.starts[at] = nil
	end
	self.seq = last
	return last - from
end

-- Whether a pose taken after record `poseSeq` can be newer than what is held: not at or before the record of the latest
-- correction applied (that correction's state is at least as new; after a rebase such a pose is of the old numbering).
-- True before any correction.
function Prediction.acceptsPose(self: Prediction, poseSeq: number): boolean
	return self.base == nil or poseSeq > self.correctionSeq
end

-- The server's shove timers after record `seq` (a pose snapshot's; ignored unless acceptsPose). The scales follow, and when a record already
-- replayed on the last correction changes, the controller is replayed from that correction again.
function Prediction.rescale(self: Prediction, seq: number, cooldown: number, recovery: number?, dt: number?)
	if not self:acceptsPose(seq) then
		return
	end
	setAuthority(self, seq, cooldown, recovery)
	if not retime(self) then
		return
	end
	local base = self.base
	if base == nil or self.seq <= self.correctionSeq or self.ticks[self.correctionSeq + 1] == nil then
		return -- nothing to replay from: the server's next correction settles the position
	end
	-- Injuries mirrored since the correction stay.
	local state = self.controller:getState()
	local legs = { state.legMissing[1], state.legMissing[2] }
	local destroyed = state.destroyed
	DuelNet.restore(self.controller, base)
	self:mirrorInjury(legs, destroyed ~= nil, destroyed)
	replay(self, self.correctionSeq, dt)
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
-- reached `seq`, number on from there; otherwise replay the later records. `shove` is the server's shove timers after
-- `seq` (nil: the scales stand as they are until a pose). Returns how far the robot moved.
function Prediction.correct(
	self: Prediction,
	seq: number,
	snapshot: { [string]: any },
	generation: number,
	rebase: boolean?,
	dt: number?,
	shove: ShoveTimers?
): number
	if generation <= self.generation then
		self.ignored += 1
		return 0
	end
	local before = self.controller:getState().position
	DuelNet.restore(self.controller, snapshot)
	self.generation = generation
	self.correctionSeq = seq
	self.base = snapshot
	self.corrections += 1
	local replayed = 0
	if rebase or seq >= self.seq then
		self.rebases += 1
		table.clear(self.ticks)
		table.clear(self.scales)
		table.clear(self.starts)
		self.authority, self.timers = nil, nil -- the old numbering's
		self.seq = seq
		self.serverSeq = seq
	else
		if seq > self.serverSeq then
			self.serverSeq = seq
		end
	end
	if shove ~= nil then
		setAuthority(self, seq, shove.cooldown, shove.recovery)
	end
	retime(self) -- before the replay, so it runs on the authoritative scales
	replayed = replay(self, seq, dt)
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
