--!strict
-- A correction (reliable) and the pose that settles a predicted shove (unreliable) arrive in either order: the owner
-- ends on the server's state both times, and stays there.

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
	return DuelNet.quantize(EAST, false, EAST, 0, false, if seq == 2 then { shove = true } else nil)
end

-- One record the way both sides run it: the recovery in force slows it, the timers step, then a shove may start.
local function stepShove(timers: Shove.Shove, seq: number, accepts: boolean): boolean
	Shove.step(timers, STEP)
	return seq == 2 and accepts and Shove.tryStart(timers, true)
end

type Rig = {
	server: Controller.Controller,
	serverShove: Shove.Shove,
	client: Prediction.Prediction,
	clientShove: Shove.Shove,
	snapshot: { [string]: any }, -- after record 2
	correctionShove: { cooldown: number, recovery: number },
	pose: { [number]: { cooldown: number, recovery: number } },
	accepts: boolean,
}

local function serverStep(rig: Rig, seq: number)
	DuelNet.apply(rig.server, tickAt(seq), STEP, Shove.moveScale(rig.serverShove))
	stepShove(rig.serverShove, seq, rig.accepts)
	rig.pose[seq] = { cooldown = rig.serverShove.cooldown, recovery = rig.serverShove.recovery }
end

local function clientStep(rig: Rig)
	local seq = rig.client.seq + 1
	rig.client:step(tickAt(seq), STEP, Shove.moveScale(rig.clientShove))
	rig.client:noteShove(seq, stepShove(rig.clientShove, seq, true))
end

-- The owner predicts a shove after record 2 and is at record 30; the server took it (`accepts`) or refused it.
local function newRig(accepts: boolean): Rig
	local rig: any = {
		server = Controller.new(world, START, EAST),
		serverShove = Shove.new(),
		client = Prediction.new(Controller.new(world, START, EAST), 0, 0),
		clientShove = Shove.new(),
		pose = {},
		accepts = accepts,
	}
	for seq = 1, 30 do
		serverStep(rig, seq)
		clientStep(rig)
		if seq == 2 then
			rig.snapshot = DuelNet.capture(rig.server:getState())
			rig.correctionShove = rig.pose[2]
		end
	end
	return rig
end

local function correction(rig: Rig, field: boolean?)
	local shove = if field == false then nil else rig.correctionShove
	rig.client:correct(2, rig.snapshot, 1, false, STEP, shove)
end

local function pose(rig: Rig, seq: number)
	rig.client:rescale(seq, rig.pose[seq].cooldown, rig.pose[seq].recovery, STEP)
end

local function off(rig: Rig): number
	local a, b = rig.client.controller:getState(), rig.server:getState()
	return (a.position - b.position).Magnitude + (a.velocity - b.velocity).Magnitude
end

local function converged(rig: Rig, label: string)
	T.check(off(rig) < 1e-6, string.format("%s: after both messages (off %.3e)", label, off(rig)))
	-- The next record, its scale from the timers the client now holds.
	local timers = rig.client.timers
	if timers then
		Shove.restore(rig.clientShove, timers.cooldown, timers.recovery)
	end
	serverStep(rig, 31)
	clientStep(rig)
	T.check(off(rig) < 1e-6, string.format("%s: after the next step (off %.3e)", label, off(rig)))
end

local ORDERS: { { name: string, run: (Rig) -> () } } = {
	{
		name = "correction, pose",
		run = function(rig)
			correction(rig)
			pose(rig, 20)
		end,
	},
	{
		name = "pose, correction",
		run = function(rig)
			pose(rig, 20)
			correction(rig)
		end,
	},
	{
		name = "correction, pose (no shove field)",
		run = function(rig)
			correction(rig, false)
			pose(rig, 20)
		end,
	},
	{
		name = "pose, correction (no shove field)",
		run = function(rig)
			pose(rig, 20)
			correction(rig, false)
		end,
	},
	{ name = "correction, no pose", run = correction },
	{
		name = "correction, stale pose",
		run = function(rig)
			correction(rig)
			pose(rig, 1)
		end,
	},
	{
		name = "correction, pose, duplicate correction, older pose",
		run = function(rig)
			correction(rig)
			pose(rig, 20)
			correction(rig)
			pose(rig, 10)
		end,
	},
}

for _, accepts in { false, true } do
	T.test("correctionorder: " .. (if accepts then "accepted" else "refused") .. " shove, every arrival order", function()
		for _, order in ORDERS do
			local rig = newRig(accepts)
			order.run(rig)
			converged(rig, order.name)
		end
	end)
end

T.test("correctionorder: a rebase takes the server's timers and drops the predicted shove", function()
	local rig = newRig(false)
	rig.client:correct(2, rig.snapshot, 1, true, STEP, rig.correctionShove)
	local timers = assert(rig.client.timers, "timers")
	T.check(timers.cooldown == 0 and timers.recovery == 0 and rig.client.seq == 2, "idle, numbered from 2")
	Shove.restore(rig.clientShove, timers.cooldown, timers.recovery)
	rig.server = Controller.new(world, START, EAST)
	DuelNet.restore(rig.server, rig.snapshot)
	Shove.reset(rig.serverShove)
	for seq = 3, 10 do
		serverStep(rig, seq)
		clientStep(rig)
	end
	T.check(off(rig) < 1e-6, string.format("on the server after the rebase (off %.3e)", off(rig)))
end)

-- The review's repro: walking records from 3 were predicted slowed; the correction arrives before the pose that says no
-- shove happened (0.325 studs off after both, before this fix).
T.test("correctionorder: repro, the correction at 2 then the pose at 20 with no shove", function()
	local server = Controller.new(world, START, EAST)
	local client = Prediction.new(Controller.new(world, START, EAST), 0, 0)
	local tick = DuelNet.quantize(EAST, false, EAST, 0, false, nil)
	local snapshot: { [string]: any } = {}
	for seq = 1, 30 do
		DuelNet.apply(server, tick, STEP)
		client:step(tick, STEP, if seq > 2 then Tuning.Shove.RecoveryMove else 1)
		if seq == 2 then
			snapshot = DuelNet.capture(server:getState())
		end
	end
	client:correct(2, snapshot, 1, false, STEP)
	client:rescale(20, 0)
	local gap = (client.controller:getState().position - server:getState().position).Magnitude
	T.note(string.format("correctionorder repro: %.6f studs off", gap))
	T.check(gap < 1e-6, string.format("on the server after both messages (off %.3f)", gap))
end)
