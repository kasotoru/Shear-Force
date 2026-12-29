--!strict
-- A pose from before a rebase, at the same record as the rebase, never brings the old shove timers back. The owner's
-- `reconcile` below is the shove half of Duel.luau's reconcileHand (the client wiring cannot run offline).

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

type Pose = { lastSeq: number, cooldown: number, recovery: number }

type Rig = {
	server: Controller.Controller,
	serverShove: Shove.Shove,
	client: Prediction.Prediction,
	shove: Shove.Shove, -- the owner's
	presses: { [number]: boolean },
	starts: { [number]: boolean }, -- records the client sent with the shove edge
}

local function tickOf(shoving: boolean?): DuelNet.Tick
	return DuelNet.quantize(EAST, false, EAST, 0, false, if shoving then { shove = true } else nil)
end

local function serverStep(rig: Rig, seq: number, shoving: boolean?): Pose
	DuelNet.apply(rig.server, tickOf(shoving), STEP, Shove.moveScale(rig.serverShove))
	Shove.step(rig.serverShove, STEP)
	if shoving then
		Shove.tryStart(rig.serverShove, true)
	end
	return { lastSeq = seq, cooldown = rig.serverShove.cooldown, recovery = rig.serverShove.recovery }
end

local function clientStep(rig: Rig, shoving: boolean?)
	local seq = rig.client.seq + 1
	rig.presses[seq] = shoving == true
	rig.client:step(tickOf(shoving), STEP, Shove.moveScale(rig.shove))
	Shove.step(rig.shove, STEP)
	local started = shoving == true and Shove.tryStart(rig.shove, true)
	rig.client:noteShove(seq, started)
end

local function reconcile(rig: Rig, pose: Pose?)
	if pose == nil then
		return
	end
	local own, shove = rig.client, rig.shove
	local fresh = own:acceptsPose(pose.lastSeq)
	if fresh or own.authority ~= nil then
		Shove.restore(shove, pose.cooldown, pose.recovery)
	end
	for seq = pose.lastSeq + 1, own.seq do
		local authority = own.authority
		if authority ~= nil and seq == authority.seq + 1 then
			Shove.restore(shove, authority.cooldown, authority.recovery)
		end
		local before = shove.cooldown
		Shove.step(shove, STEP)
		if rig.presses[seq] then
			Shove.tryStart(shove, true)
		end
		own:noteShove(seq, shove.cooldown > before + 1e-6)
	end
	if fresh then
		own:rescale(pose.lastSeq, pose.cooldown, pose.recovery, STEP)
	end
	local timers, authority = own.timers, own.authority
	if timers ~= nil and (fresh or (authority ~= nil and own.seq <= authority.seq)) then
		Shove.restore(shove, timers.cooldown, timers.recovery)
	end
end

-- The owner shoves on record 2 (the server takes it unless `refused`) and both reach record 30.
local function newRig(refused: boolean?): (Rig, Pose)
	local rig: Rig = {
		server = Controller.new(world, START, EAST),
		serverShove = Shove.new(),
		client = Prediction.new(Controller.new(world, START, EAST), 0, 0),
		shove = Shove.new(),
		presses = {},
		starts = {},
	}
	local pose: Pose = { lastSeq = 0, cooldown = 0, recovery = 0 }
	for seq = 1, 30 do
		pose = serverStep(rig, seq, seq == 2 and not refused)
		clientStep(rig, seq == 2)
	end
	return rig, pose
end

-- The server rebases at 30 with idle timers; the owner applies it as Duel.luau does.
local function rebase(rig: Rig, generation: number?)
	Shove.reset(rig.serverShove)
	local applied = rig.client.corrections
	rig.client:correct(30, DuelNet.capture(rig.server:getState()), generation or 1, true, STEP, { cooldown = 0, recovery = 0 })
	local timers = rig.client.timers
	if rig.client.corrections > applied and timers then
		Shove.restore(rig.shove, timers.cooldown, timers.recovery)
		table.clear(rig.presses)
	end
end

local function off(rig: Rig): number
	local a, b = rig.client.controller:getState(), rig.server:getState()
	return (a.position - b.position).Magnitude + (a.velocity - b.velocity).Magnitude
end

local function timersMatch(rig: Rig, label: string)
	T.check(
		math.abs(rig.shove.cooldown - rig.serverShove.cooldown) < 1e-6 and math.abs(rig.shove.recovery - rig.serverShove.recovery) < 1e-6,
		string.format(
			"%s: timers cd %.3f rec %.3f, server %.3f %.3f",
			label,
			rig.shove.cooldown,
			rig.shove.recovery,
			rig.serverShove.cooldown,
			rig.serverShove.recovery
		)
	)
end

local function converged(rig: Rig, label: string, upTo: number?)
	timersMatch(rig, label)
	for seq = rig.client.seq + 1, upTo or 31 do
		serverStep(rig, seq)
		clientStep(rig)
		T.check(off(rig) < 1e-6, string.format("%s: record %d (off %.3e)", label, seq, off(rig)))
		timersMatch(rig, label)
	end
end

T.test("rebasefresh: repro, the rebase at 30 then the old pose at 30", function()
	local rig, old = newRig()
	T.near(old.recovery, 14 * STEP, 1e-9, "the old pose has 0.117 s of recovery")
	rebase(rig)
	reconcile(rig, old)
	T.note(string.format("rebasefresh repro: recovery %.3f s after the old pose", rig.shove.recovery))
	converged(rig, "rebase, old pose", 50)
end)

T.test("rebasefresh: the old pose buffered before the rebase, and duplicates", function()
	local rig, old = newRig()
	reconcile(rig, old)
	rebase(rig)
	reconcile(rig, old) -- handDirty: the same buffered snapshot again
	converged(rig, "old pose, rebase, old pose")

	rig, old = newRig()
	rebase(rig)
	reconcile(rig, old)
	rebase(rig) -- a duplicate correction is ignored
	reconcile(rig, old)
	converged(rig, "duplicate correction")
end)

T.test("rebasefresh: stale and missing poses, and a refused shove", function()
	for _, refused in { false, true } do
		for _, seq in { 1, 2, 10, 29 } do
			local rig = newRig(refused)
			local stale = { lastSeq = seq, cooldown = 116 * STEP, recovery = 14 * STEP }
			rebase(rig)
			reconcile(rig, stale)
			converged(rig, "stale pose " .. seq)
		end
		local rig = newRig(refused)
		rebase(rig)
		reconcile(rig, nil)
		converged(rig, "no pose")
	end
end)

T.test("rebasefresh: an old pose after records past the rebase leaves their timers", function()
	local rig, old = newRig()
	rebase(rig)
	for seq = 31, 34 do
		serverStep(rig, seq, seq == 32)
		clientStep(rig, seq == 32)
	end
	reconcile(rig, old)
	T.check(off(rig) < 1e-6, string.format("off %.3e", off(rig)))
	converged(rig, "post-rebase shove, then the old pose", 45)
end)

T.test("rebasefresh: a fresh post-rebase pose is applied, accepted and refused", function()
	for _, accepted in { false, true } do
		local rig, old = newRig()
		rebase(rig)
		local fresh: Pose = old
		for seq = 31, 40 do
			local pose = serverStep(rig, seq, accepted and seq == 32)
			if seq == 35 then
				fresh = pose
			end
			clientStep(rig, seq == 32)
		end
		T.check(rig.client:acceptsPose(fresh.lastSeq), "a pose past the rebase is accepted")
		reconcile(rig, fresh)
		reconcile(rig, old) -- and the old one after it changes nothing
		T.check(off(rig) < 1e-6, string.format("accepted %s: off %.3e", tostring(accepted), off(rig)))
		converged(rig, "fresh pose, accepted " .. tostring(accepted), 50)
	end
end)
