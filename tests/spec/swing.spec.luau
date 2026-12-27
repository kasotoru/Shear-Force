--!strict
-- Pass 3 Phase 1: sword swings from left mouse. Tap versus hold, throw priority on the press, swings blocking the
-- throw, cancellation (fall, item loss, reset, focus, cursor), the locked aim, and the attack pose (arm reach and a
-- continuous blade path).

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local Pickups = require(Shared.Pickups)
local ItemFlight = require(Shared.ItemFlight)
local Swing = require(Shared.Swing)

local world = World.fromLayout(Tuning.Arena.Boxes)
local Settings = Tuning.Swing
local Rig = Tuning.Rig
local DT = 1 / 120
local RIGHT, UPV = Vector3.new(1, 0, 0), Vector3.new(0, 1, 0)
local NORTH = Vector3.new(0, 0, -1)
local WAIST = Swing.waist(Vector3.new(0, 0, 20), 0, 0)

local function holding(id: string?): (Pickups.Pickups, Swing.Swing)
	local pickups = Pickups.new(world)
	if id then
		assert(pickups:pickUp(id))
	end
	return pickups, Swing.new()
end

local function launcher(pickups: Pickups.Pickups): (Pickups.Item, number) -> ItemFlight.Launch
	local from = Vector3.new(0, 3, 20)
	return function(item, charge)
		return pickups:tossLaunch(item, from, RIGHT, UPV, { origin = from - NORTH * 6, direction = NORTH }, Vector3.zero, charge)
	end
end

local function ticks(seconds: number): number
	return math.floor(seconds / DT + 0.5)
end

-- Step both for `seconds`, recording each phase change with its time.
local function run(pickups: Pickups.Pickups, swing: Swing.Swing, seconds: number, log: { { phase: string, t: number } }?, t0: number?)
	local t = t0 or 0
	for _ = 1, ticks(seconds) do
		local before = swing.phase
		pickups:step(DT)
		swing:step(DT, pickups, true)
		t += DT
		if log and swing.phase ~= before then
			table.insert(log, { phase = swing.phase, t = t })
		end
	end
	return t
end

local function timeOf(log: { { phase: string, t: number } }, phase: string): number
	for _, entry in log do
		if entry.phase == phase then
			return entry.t
		end
	end
	return -1
end

-- Press, hold for `holdTime`, release, then run to Idle; returns the log and the release time.
local function gesture(holdTime: number): ({ { phase: string, t: number } }, Swing.Swing, number)
	local pickups, swing = holding("Sword")
	local action = swing:press(pickups, true, launcher(pickups))
	T.check(action == "swing", "press with the sword held starts a swing, got " .. action)
	local log = { { phase = "Held", t = 0 } }
	local t = run(pickups, swing, holdTime, log)
	swing:release()
	if swing.phase ~= "Held" then
		table.insert(log, { phase = swing.phase, t = t })
	end
	if swing.phase == "Active" then
		table.insert(log, { phase = "Active", t = t })
	end
	run(pickups, swing, 2.0, log, t)
	return log, swing, t
end

T.test("swing: a tap is the quick cut with the tuned windup, active window and recovery", function()
	local log, swing, released = gesture(0.06)
	local active, recovery, idle = timeOf(log, "Active"), timeOf(log, "Recovery"), timeOf(log, "Idle")
	local q = Settings.Quick
	T.check(swing.quick == 1 and swing.committed == 0, "one quick cut")
	T.near(active - released, q.Windup, DT * 1.5, "quick windup after the release")
	T.near(recovery - active, q.Active, DT * 1.5, "quick active window")
	T.near(idle - recovery, q.Recovery, DT * 1.5, "quick recovery")
	T.note(
		string.format(
			"quick tap: press->active %.3fs, active %.3fs, recovery %.3fs, press->idle %.3fs",
			active,
			recovery - active,
			idle - recovery,
			idle
		)
	)
end)

T.test("swing: holding past the threshold is the committed cut, visibly slower in every phase", function()
	local log, swing, released = gesture(0.3)
	local active, recovery, idle = timeOf(log, "Active"), timeOf(log, "Recovery"), timeOf(log, "Idle")
	local c, q = Settings.Committed, Settings.Quick
	T.check(swing.committed == 1 and swing.quick == 0, "one committed cut")
	T.near(active, c.Windup, DT * 1.5, "released mid-draw: the draw completes first, active at the full windup from the press")
	T.check(released < active, "release before the draw completed")
	T.near(recovery - active, c.Active, DT * 1.5, "committed active window")
	T.near(idle - recovery, c.Recovery, DT * 1.5, "committed recovery")
	T.check(
		c.Windup > q.Windup + Settings.HoldThreshold and c.Active > q.Active and c.Recovery > q.Recovery,
		"slower windup, cut and recovery"
	)
	T.check(c.WindupAngle - c.EndAngle > q.WindupAngle - q.EndAngle, "a wider arc")
	T.note(
		string.format(
			"committed (released at 0.30s): active at %.3fs, active %.3fs, recovery %.3fs, idle at %.3fs",
			active,
			recovery - active,
			idle - recovery,
			idle
		)
	)
end)

T.test("swing: the threshold boundary and a long hold at full draw", function()
	local logShort, short = gesture(Settings.HoldThreshold - 2 * DT)
	T.check(short.quick == 1, "released just before the threshold: quick")
	local _, long, releasedLong = gesture(1.5)
	T.check(long.committed == 1, "held 1.5 s: committed")
	-- Held past the full draw, the cut goes on the release tick.
	local pickups, swing = holding("Sword")
	swing:press(pickups, true, launcher(pickups))
	run(pickups, swing, 1.0)
	T.check(swing.phase == "Held" and swing.kind == "Committed", "still held at full draw")
	local angle = swing:angleAndWeight()
	T.near(angle, Settings.Committed.WindupAngle, 1e-6, "holds at the full draw angle")
	T.check(swing:release() == "Committed" and swing.phase == "Active", "the release starts the cut at once")
	T.check(#logShort > 0 and releasedLong > 1, "logs")
end)

T.test("swing: a pending throw has priority on the press, throws once, and its release never swings", function()
	for _, mode in { "Charging", "Set" } do
		local pickups, swing = holding("Sword")
		T.check(swing:powerPress(pickups) == "charging", mode .. ": right press charges")
		run(pickups, swing, 0.3)
		if mode == "Set" then
			pickups:holdCharge()
		end
		T.check(pickups.throwMode == mode, "mode " .. mode)
		local action, launch = swing:press(pickups, true, launcher(pickups))
		T.check(action == "throw" and launch ~= nil, mode .. ": the left press throws")
		local sword = pickups:get("Sword") :: Pickups.Item
		T.check(sword.status == "InFlight" and sword.throws == 1 and pickups.held == nil, mode .. ": thrown exactly once")
		T.check(swing:release() == "" and swing.phase == "Idle", mode .. ": the release does nothing")
		run(pickups, swing, 0.5)
		local again = swing:press(pickups, true, launcher(pickups))
		T.check(again == "" and sword.throws == 1, mode .. ": a second press with an empty hand does nothing")
		swing:release()
	end
end)

T.test("swing: a swing blocks throwing until its recovery ends", function()
	local pickups, swing = holding("Sword")
	swing:press(pickups, true, launcher(pickups))
	local seen: { [string]: boolean } = {}
	local blocked = true
	T.check(swing:powerPress(pickups) == "blocked", "held: right press blocked")
	run(pickups, swing, 0.05)
	swing:release()
	for _ = 1, ticks(1.0) do
		if swing.phase ~= "Idle" then
			seen[swing.phase] = true
			blocked = blocked and swing:powerPress(pickups) == "blocked" and pickups.throwMode == "Idle"
		end
		pickups:step(DT)
		swing:step(DT, pickups, true)
	end
	T.check(seen.Windup and seen.Active and seen.Recovery, "went through windup, active and recovery")
	T.check(blocked, "every right press during the swing was refused, nothing charged")
	T.check(swing:powerPress(pickups) == "charging", "after recovery the right press charges")
	-- A left press during a swing does nothing (no queued second cut).
	local p2, s2 = holding("Sword")
	s2:press(p2, true, launcher(p2))
	s2:release()
	run(p2, s2, 0.12)
	T.check(s2:press(p2, true, launcher(p2)) == "" and s2.swings == 1, "a press mid-swing is ignored")
end)

T.test("swing: the rock and an empty hand have no attack; not ready does nothing", function()
	for _, id in { "Rock", nil :: string? } do
		local pickups, swing = holding(id)
		local action = swing:press(pickups, true, launcher(pickups))
		T.check(action == "" and swing.phase == "Idle", "no swing with " .. tostring(id))
		T.check(swing:release() == "", "release does nothing")
		local rock = pickups:get("Rock") :: Pickups.Item
		T.check(rock.throws == 0, "nothing thrown")
	end
	local pickups, swing = holding("Sword")
	T.check(swing:press(pickups, false, launcher(pickups)) == "" and swing.phase == "Idle", "not on the feet or cursor free: nothing")
	pickups:beginCharge()
	T.check(swing:press(pickups, false, launcher(pickups)) == "", "not ready: a pending throw does not fire either")
	T.check(pickups.throwMode == "Charging", "and stays pending")
end)

T.test("swing: cancels on a fall, item loss, reset, focus loss and the cursor; the gesture then does nothing", function()
	local cases = {
		fall = function(pickups: Pickups.Pickups, swing: Swing.Swing)
			pickups:step(DT)
			swing:step(DT, pickups, false)
		end,
		itemLoss = function(pickups: Pickups.Pickups, swing: Swing.Swing)
			pickups:dropOnFall(function(item)
				return ItemFlight.dropLaunch(item.def, Vector3.new(0, 3, 20), RIGHT, UPV, Vector3.zero)
			end)
			swing:step(DT, pickups, true)
		end,
		reset = function(pickups: Pickups.Pickups, swing: Swing.Swing)
			pickups:reset()
			swing:reset()
		end,
		focus = function(_, swing: Swing.Swing)
			swing:cancel("focus lost")
		end,
		cursor = function(_, swing: Swing.Swing)
			swing:cancel("cursor freed")
		end,
	}
	for name, interrupt in cases do
		for _, at in { "Held", "Windup", "Active", "Recovery" } do
			local pickups, swing = holding("Sword")
			swing:press(pickups, true, launcher(pickups))
			if at ~= "Held" then
				swing:release()
				local guard = 0
				while swing.phase ~= at and guard < 200 do
					pickups:step(DT)
					swing:step(DT, pickups, true)
					guard += 1
				end
			end
			T.check(swing.phase == at, name .. ": reached " .. at)
			interrupt(pickups, swing)
			T.check(swing.phase == "Idle" and swing.kind == nil, name .. " in " .. at .. ": back to Idle")
			T.check(swing:release() == "", name .. " in " .. at .. ": the release does nothing")
			run(pickups, swing, 0.6)
			T.check(swing.phase == "Idle", name .. " in " .. at .. ": nothing resumes")
			-- A fresh press afterwards starts from the beginning.
			if pickups.held == "Sword" then
				T.check(swing:press(pickups, true, launcher(pickups)) == "swing" and swing.pressTime == 0, name .. ": fresh press")
			end
		end
	end
end)

T.test("swing: the aim follows the view until the active window, then stays locked", function()
	local pickups, swing = holding("Sword")
	swing:press(pickups, true, launcher(pickups))
	swing:setAim(NORTH, 0)
	run(pickups, swing, 0.05)
	local east = Vector3.new(1, 0, 0)
	swing:setAim(east, math.rad(20))
	swing:release()
	T.check(swing.aim.forward == east, "the windup follows the aim")
	run(pickups, swing, Settings.Quick.Windup + 2 * DT)
	T.check(swing.phase == "Active" and swing.locked, "active and locked")
	swing:setAim(NORTH, -math.rad(30))
	T.check(swing.aim.forward == east and math.abs(swing.aim.pitch - math.rad(20)) < 1e-9, "turning the view mid-cut changes nothing")
	run(pickups, swing, 1)
	T.check(swing.phase == "Idle" and not swing.locked, "unlocked after recovery")
end)

T.test("swing: aim height from the crosshair moves the cut high and low", function()
	local forward = NORTH
	local level = Swing.aimPitch(WAIST, forward, WAIST + Vector3.new(1, 3, 8), Vector3.new(0, -0.1, -1).Unit)
	local high = Swing.aimPitch(WAIST, forward, WAIST + Vector3.new(1, 3, 8), Vector3.new(0, 0.35, -1).Unit)
	local low = Swing.aimPitch(WAIST, forward, WAIST + Vector3.new(1, 3, 8), Vector3.new(0, -0.6, -1).Unit)
	T.check(high > level and level > low, "pitch orders high > level > low")
	T.check(high <= Settings.MaxPitchUp + 1e-9 and low >= -Settings.MaxPitchDown - 1e-9, "clamped")
	local function midTipY(pitch: number, kind: string): number
		local timing = Swing.timing(kind :: Swing.Kind)
		local mid = (timing.WindupAngle + timing.EndAngle) * 0.5
		return Swing.poseAt(WAIST, { forward = forward, pitch = pitch }, timing.Roll, mid, 1).tip.Y
	end
	for _, kind in { "Quick", "Committed" } do
		local hi, lo = midTipY(Settings.MaxPitchUp, kind), midTipY(-Settings.MaxPitchDown, kind)
		T.check(hi > lo + 4, kind .. ": the high cut passes well above the low cut")
		T.note(string.format("%s mid-cut tip height: high %.2f, level %.2f, low %.2f (floor 0)", kind, hi, midTipY(0, kind), lo))
	end
end)

T.test("swing: the attack pose stays within arm reach and the blade path never jumps", function()
	local armLength = Rig.UpperArmLength + Rig.ForeArmLength
	local worst = 0
	local worstJump = 0
	local worstWrist = 0
	for _, holdTime in { 0.02, 0.1, Settings.HoldThreshold - DT, 0.3, 0.8 } do
		for _, pitch in { -Settings.MaxPitchDown, 0, Settings.MaxPitchUp } do
			local pickups, swing = holding("Sword")
			swing:setAim(NORTH, pitch)
			swing:press(pickups, true, launcher(pickups))
			local released = false
			local t = 0
			local lastTip: Vector3? = nil
			local lastWrist: Vector3? = nil
			for _ = 1, ticks(holdTime + 1.2) do
				if not released and t >= holdTime - 1e-9 then
					swing:release()
					released = true
				end
				local pose = swing:pose(WAIST)
				if pose then
					worst = math.max(worst, (pose.wrist - pose.shoulder).Magnitude)
					local tip = pose.tip
					if lastTip and lastWrist and swing.phase ~= "Active" then
						worstJump = math.max(worstJump, (tip - (lastTip :: Vector3)).Magnitude)
						worstWrist = math.max(worstWrist, (pose.wrist - (lastWrist :: Vector3)).Magnitude)
					end
					lastTip = tip
					lastWrist = pose.wrist
				end
				pickups:step(DT)
				swing:step(DT, pickups, true)
				t += DT
			end
			T.check(swing.phase == "Idle" and swing.swings == 1, "one swing completed")
		end
	end
	T.check(worst <= armLength - 0.05, string.format("wrist within reach of the shoulder: %.2f of %.2f", worst, armLength))
	-- Outside the active window the tip moves at most 90 studs/s and the wrist 20 studs/s: a quick windup or recovery,
	-- never a pop (at the release, the threshold, the roll change or a hand frame flip).
	T.check(worstJump <= 90 * DT, string.format("largest tip step outside the cut %.3f studs per tick", worstJump))
	T.check(worstWrist <= 20 * DT, string.format("largest wrist step outside the cut %.3f studs per tick", worstWrist))
	T.note(
		string.format(
			"farthest wrist %.2f of arm %.2f; largest step outside the cut: tip %.3f, wrist %.3f studs/tick",
			worst,
			armLength,
			worstJump,
			worstWrist
		)
	)
end)

T.test("swing: the blade, edge and hand frame are orthonormal and the edge leads the cut", function()
	local pickups, swing = holding("Sword")
	swing:setAim(NORTH, 0)
	swing:press(pickups, true, launcher(pickups))
	swing:release()
	local last: Swing.Pose? = nil
	local ok, leads = true, true
	for _ = 1, ticks(0.4) do
		pickups:step(DT)
		swing:step(DT, pickups, true)
		local pose = swing:pose(WAIST)
		if pose then
			ok = ok
				and math.abs(pose.blade:Dot(pose.edge)) < 1e-6
				and math.abs(pose.handUp:Dot(pose.handBack)) < 1e-6
				and math.abs(pose.handRight.Magnitude - 1) < 1e-6
			if swing.phase == "Active" and last ~= nil then
				local motion = pose.tip - (last :: Swing.Pose).tip
				if motion.Magnitude > 1e-3 then
					leads = leads and motion:Dot(pose.edge) > 0
				end
			end
			last = if swing.phase == "Active" then pose else nil
		end
	end
	T.check(ok, "orthonormal frames")
	T.check(leads, "the edge faces the motion through the active window")
end)

-- ---------------------------------------------------------------------------------------------------------
-- Phase 7: the release is the commitment point; a held preparation can be called off (Swing.feint)

local function drawing(holdTime: number): (Pickups.Pickups, Swing.Swing)
	local pickups, swing = holding("Sword")
	swing:setAim(NORTH, 0)
	swing:press(pickups, true, launcher(pickups))
	run(pickups, swing, holdTime)
	return pickups, swing
end

local function toPhase(pickups: Pickups.Pickups, swing: Swing.Swing, phase: string)
	local guard = 0
	while swing.phase ~= phase and guard < 400 do
		pickups:step(DT)
		swing:step(DT, pickups, true)
		guard += 1
	end
	T.check(swing.phase == phase, "reached " .. phase .. ", at " .. swing.phase)
end

T.test("swing: a feint works only while Held; Idle, Windup, Active and Recovery ignore it", function()
	local _, idle = holding("Sword")
	T.check(idle:feint() == false and idle.phase == "Idle" and idle.cancels == 0, "Idle: nothing to call off")
	for _, phase in { "Windup", "Active", "Recovery" } do
		for _, holdTime in { 0.05, 0.3 } do
			local pickups, swing = drawing(holdTime)
			swing:release()
			toPhase(pickups, swing, phase)
			local kind, time, locked, swings = swing.kind, swing.time, swing.locked, swing.swings
			T.check(swing:feint() == false, phase .. " (hold " .. holdTime .. "): the feint is refused")
			T.check(
				swing.phase == phase and swing.kind == kind and swing.time == time and swing.locked == locked,
				phase .. ": nothing changed"
			)
			T.check(swing.cancels == 0 and swing.feints == 0 and swing.swings == swings, phase .. ": nothing counted")
			-- and the cut still runs its normal windows
			run(pickups, swing, 1.5)
			T.check(swing.phase == "Idle" and swing.swings == 1, phase .. ": the cut completes once")
		end
	end
	for _, holdTime in { 0.0, 0.05, 0.3 } do
		local _, held = drawing(holdTime)
		T.check(held:feint() == true and held.phase == "Recovery", "Held after " .. holdTime .. " s: the feint takes")
	end
end)

T.test("swing: a feint lowers the blade through FeintRecovery without a cut, a sweep or a hit; then Idle", function()
	T.note(
		string.format(
			"swing feint: FeintRecovery %.2f s (quick recovery %.2f, committed %.2f)",
			Settings.FeintRecovery,
			Settings.Quick.Recovery,
			Settings.Committed.Recovery
		)
	)
	for _, holdTime in { 0.05, 0.5 } do
		local pickups, swing = drawing(holdTime)
		local wasKind = swing.kind
		local drawn = swing:angleAndWeight()
		T.check(swing:feint() == true, "feint")
		T.check(swing.phase == "Recovery" and not swing.locked, "a feint's recovery is not locked (a cut's always is)")
		T.check(swing.kind == (wasKind or "Quick"), "kind kept, or Quick when undecided: " .. tostring(swing.kind))
		T.check(swing.cancels == 1 and swing.feints == 1 and swing.swings == 0 and swing.hits == 0, "counted as a feint, not a cut")
		T.check(swing.lastEvent == "feinted", "lastEvent: " .. swing.lastEvent)
		T.check(Swing.recoveryTime(swing) == Settings.FeintRecovery, "recovery time is the feint's")
		local angle0 = swing:angleAndWeight()
		T.check(math.abs(angle0 - drawn) < 1e-9, "it starts from the angle the draw had reached")
		-- Nothing starts during it; nothing is swept; weight returns to the carry pose.
		T.check(swing:release() == "", "a release does nothing")
		T.check(Swing.begin(swing, Pickups.findDef("Sword")) == false, "no fresh cut starts in the feint's recovery")
		T.check(swing:powerPress(pickups) == "blocked", "no charge starts in the feint's recovery")
		local swept = 0
		local t = 0
		while swing.phase == "Recovery" and t < 1 do
			local angle = Swing.advance(swing, DT, "Sword", true)
			if angle ~= nil then
				swept += 1
			end
			t += DT
		end
		T.check(swept == 0 and #swing.trail == 0, "no sweep in a feint's recovery")
		T.check(swing.phase == "Idle" and swing.kind == nil, "back to Idle")
		T.check(
			math.abs(t - Settings.FeintRecovery) <= DT * 1.5,
			string.format("Idle after %.4f s (FeintRecovery %.2f)", t, Settings.FeintRecovery)
		)
		-- The next press is a fresh gesture; the old release is gone.
		T.check(Swing.begin(swing, Pickups.findDef("Sword")) == true and swing.phase == "Held", "a fresh press starts after it")
	end
end)

T.test("swing: Swing.recoveryLength and recoveryTime tell a cut's recovery from a feint's", function()
	T.check(Swing.recoveryLength("Quick", true) == Settings.Quick.Recovery, "quick cut")
	T.check(Swing.recoveryLength("Committed", true) == Settings.Committed.Recovery, "committed cut")
	T.check(Swing.recoveryLength("Quick", nil) == Settings.Quick.Recovery, "unknown lock counts as a cut")
	T.check(Swing.recoveryLength(nil, nil) == Settings.Quick.Recovery, "no kind counts as quick")
	T.check(Swing.recoveryLength("Committed", false) == Settings.FeintRecovery, "a committed feint is short")
	T.check(Swing.recoveryLength("Quick", false) == Settings.FeintRecovery, "a quick feint is short")
	T.check(Settings.Committed.Recovery > Settings.Quick.Recovery and Settings.FeintRecovery <= Settings.Committed.Recovery, "ordering")
	-- A cut's recovery really lasts its own length (the angle and the end agree with recoveryTime).
	for _, holdTime in { 0.05, 0.6 } do
		local pickups, swing = drawing(holdTime)
		swing:release()
		toPhase(pickups, swing, "Recovery")
		local expected = Swing.recoveryTime(swing)
		T.check(swing.locked and expected == Swing.timing(swing.kind :: Swing.Kind).Recovery, "a cut's recovery is locked")
		local t = 0
		while swing.phase == "Recovery" and t < 2 do
			swing:step(DT, pickups, true)
			pickups:step(DT)
			t += DT
		end
		T.check(math.abs(t - expected) <= DT * 1.5, string.format("%s cut recovers in %.3f s (%.2f)", tostring(swing.kind), t, expected))
	end
end)

T.test("swing: a deferred verdict of an earlier cut does not act on a feint's recovery", function()
	local fake: any = {
		serial = 0,
		swing = 1,
		cut = "Quick",
		region = "Head",
		part = "Head",
		result = "clean",
		angle = 0.3,
		point = Vector3.zero,
	}
	local pickups, swing = holding("Sword")
	swing:setAim(NORTH, 0)
	-- Cut 1 completes.
	swing:press(pickups, true, launcher(pickups))
	swing:release()
	run(pickups, swing, 1.0)
	T.check(swing.phase == "Idle" and swing.swings == 1, "setup: cut 1 done")
	-- A new preparation, then a feint.
	swing:press(pickups, true, launcher(pickups))
	run(pickups, swing, 0.05)
	swing:feint()
	run(pickups, swing, 0.05)
	local from, time, hits = swing.recoverFrom, swing.time, swing.hits
	T.check(swing.phase == "Recovery" and not swing.locked and swing.swings == 1, "setup: feint recovery, swings still 1")
	local acted = swing:settle(fake, 1, 0.05)
	T.check(acted == false, "the late verdict of cut 1 does not touch the feint")
	T.check(swing.phase == "Recovery" and swing.recoverFrom == from and swing.time == time and swing.hit == nil, "feint recovery untouched")
	T.check(swing.lastEvent == "feinted", "the feint's event is kept: " .. swing.lastEvent)
	T.check(swing.hits == hits + 1 and fake.serial == hits + 1, "the verdict itself is still counted once")
	-- ... and in Held, Windup or Idle too.
	for _, phase in { "Idle", "Held", "Windup" } do
		local p, s = holding("Sword")
		s:setAim(NORTH, 0)
		s:press(p, true, launcher(p))
		s:release()
		run(p, s, 1.0) -- cut 1 done
		if phase ~= "Idle" then
			s:press(p, true, launcher(p))
			run(p, s, 0.02)
			if phase == "Windup" then
				s:release()
			end
		end
		local was = s.phase
		T.check(s:settle(table.clone(fake), 1, 0.05) == false and s.phase == was, phase .. ": a verdict leaves it alone")
	end
	-- A verdict of the CURRENT cut still settles it (unchanged behaviour).
	local p2, s2 = holding("Sword")
	s2:setAim(NORTH, 0)
	s2:press(p2, true, launcher(p2))
	s2:release()
	toPhase(p2, s2, "Active")
	run(p2, s2, 0.03)
	T.check(
		s2:settle(table.clone(fake), s2.swings, 0.0) == true and s2.phase == "Recovery" and s2.locked,
		"the current cut settles into its own recovery"
	)
end)

T.test("swing: a feint's recovery survives capture and restore (and stays short)", function()
	local pickups, swing = drawing(0.5) -- committed, drawn
	swing:feint()
	run(pickups, swing, 0.06)
	local state = Swing.capture(swing)
	T.check(state.phase == "Recovery" and state.locked == false and state.kind == "Committed", "captured as a feint recovery")
	local copy = Swing.new()
	Swing.restore(copy, state)
	T.check(Swing.recoveryTime(copy) == Settings.FeintRecovery, "restored with the feint's length")
	local t = state.time
	local guard = 0
	while copy.phase == "Recovery" and guard < 400 do
		Swing.advance(copy, DT, "Sword", true)
		t += DT
		guard += 1
	end
	T.check(copy.phase == "Idle" and math.abs(t - Settings.FeintRecovery) <= DT * 1.5, string.format("restored feint ends at %.3f s", t))
	-- The plane roll does not jump when a committed draw is called off.
	local p2, s2 = drawing(0.3)
	local rollBefore = s2:roll()
	s2:feint()
	T.check(math.abs(s2:roll() - rollBefore) < 1e-9, "the roll is continuous across the feint")
	local _ = p2
end)
