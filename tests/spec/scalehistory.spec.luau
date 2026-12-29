--!strict
-- The owner keeps the movement scales the server confirmed for records it can still replay, after newer shove timers
-- (a cooldown that expired, or a later shove's) no longer describe them; and takes no pose at or before a correction.

local Tuning = require(Shared.Tuning)
local Controller = require(Shared.Controller)
local DuelNet = require(Shared.DuelNet)
local Prediction = require(Shared.Prediction)
local Shove = require(Shared.Shove)
local World = require(Shared.World)

local STEP = 1 / Tuning.Simulation.StepRate
local EAST = Vector3.new(1, 0, 0)
local START = Vector3.new(-20, 0, -20)
local world = World.fromLayout(Tuning.Arena.Boxes)

local function tickAt(seq: number): DuelNet.Tick
	-- Back and forth, so the walk stays in open ground.
	local way = if (seq // 60) % 2 == 0 then EAST else -EAST
	return DuelNet.quantize(way, false, EAST, 0, false, if seq == 2 or seq == 146 then { shove = true } else nil)
end

-- One record as both sides run it: the recovery in force slows it, the timers step, then a shove may start.
local function stepShove(timers: Shove.Shove, seq: number): boolean
	Shove.step(timers, STEP)
	return (seq == 2 or seq == 146) and Shove.tryStart(timers, true)
end

local function newRig()
	local server = Controller.new(world, START, EAST)
	local serverShove, clientShove = Shove.new(), Shove.new()
	local client = Prediction.new(Controller.new(world, START, EAST), 0, 0)
	local rig = { server = server, client = client, pose = {} :: { [number]: Prediction.ShoveTimers } }
	local served = 0
	function rig.advance(upTo: number)
		while client.seq < upTo do
			local seq = client.seq + 1
			client:step(tickAt(seq), STEP, Shove.moveScale(clientShove))
			client:noteShove(seq, stepShove(clientShove, seq))
			if seq > served then
				served = seq
				DuelNet.apply(server, tickAt(seq), STEP, Shove.moveScale(serverShove))
				stepShove(serverShove, seq)
				rig.pose[seq] = { cooldown = serverShove.cooldown, recovery = serverShove.recovery }
			end
		end
	end
	function rig.check(label: string)
		local a, b = client.controller:getState(), server:getState()
		local position, velocity = (a.position - b.position).Magnitude, (a.velocity - b.velocity).Magnitude
		T.check(position < 1e-6 and velocity < 1e-6, string.format("%s: off %.3f, velocity %.3f", label, position, velocity))
	end
	function rig.poseAt(seq: number)
		client:rescale(seq, rig.pose[seq].cooldown, rig.pose[seq].recovery, STEP)
	end
	return rig
end

-- The owner at 35, corrected there while the recovery still slows it.
local function corrected()
	local rig = newRig()
	rig.advance(35)
	rig.client:correct(35, DuelNet.capture(rig.server:getState()), 1, false, STEP, rig.pose[35])
	return rig
end

T.test("scalehistory: repro, the expired cooldown at 146 keeps record 36 slowed", function()
	local rig = corrected()
	rig.advance(145)
	rig.poseAt(145)
	rig.check("pose 145")
	rig.advance(146)
	rig.poseAt(146)
	local a, b = rig.client.controller:getState(), rig.server:getState()
	T.note(string.format("scalehistory repro: %.6f studs off", (a.position - b.position).Magnitude))
	rig.check("pose 146")
	rig.advance(147)
	rig.check("the next record")
end)

T.test("scalehistory: a later shove's timers keep the earlier recovery's scales", function()
	local rig = corrected()
	rig.advance(150) -- the second shove starts after 146; records 36..44 are still kept
	assert(rig.pose[150].cooldown > 1, "set-up: the second shove is accepted")
	rig.poseAt(150)
	rig.check("pose 150")
	rig.advance(151)
	rig.check("the next record")
end)

T.test("scalehistory: a cooldown that expired unseen keeps the confirmed scales", function()
	local rig = corrected()
	rig.advance(150)
	rig.poseAt(150)
	rig.check("only the second shove's pose")
end)

T.test("scalehistory: no pose at or before a correction is accepted; a rebase drops the pose's timers", function()
	local rig = newRig()
	T.check(rig.client:acceptsPose(0), "any pose before a correction")
	rig.advance(30)
	rig.client:rescale(30, 0.9, 0.117, STEP) -- an old pose, buffered before the rebase
	rig.client:correct(30, DuelNet.capture(rig.server:getState()), 1, true, STEP, { cooldown = 0, recovery = 0 })
	local function idle(label: string)
		local timers = assert(rig.client.timers, "timers")
		T.check(timers.cooldown == 0 and timers.recovery == 0, label)
	end
	idle("after the rebase")
	T.check(not rig.client:acceptsPose(29) and not rig.client:acceptsPose(30), "at or before the rebase")
	T.check(rig.client:acceptsPose(31), "after it")
	rig.client:rescale(30, 0.9, 0.117, STEP) -- the old pose again
	idle("after the old pose")
end)
