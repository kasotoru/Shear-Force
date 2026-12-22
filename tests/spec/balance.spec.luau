-- Phase 4: the torso is a physical body; support comes from the planted feet and a catch step has to land in time.
-- Offline checks of the decisions (TorsoBody forecasts + Controller), not of how it looks.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local TorsoBody = require(Shared.TorsoBody)

local F, N = Drive.FORWARD, Drive.NONE
local FLOOR = { name = "Floor", kind = "floor", center = Vector3.new(0, -0.5, 0), size = Vector3.new(80, 1, 80) }

-- Standing robot with the torso pitched `tilt` radians forward (toward -Z) and moving at `speed`.
local function tipped(world: World.World, tilt: number, rate: number, speed: number)
	local c = Drive.new(Vector3.new(0, 0, 10), world)
	local s = c:getState()
	s.tilt = Vector3.new(0, 0, -tilt)
	s.tiltRate = Vector3.new(0, 0, -rate)
	s.velocity = Vector3.new(0, 0, -speed)
	return c
end

local function settle(c, seconds: number)
	for _ = 1, math.floor(seconds * 120) do
		c:step({ move = N, sprint = false, aim = F }, 1 / 120)
	end
	return c:getState()
end

T.test("torso body: more support room restores more, a faster fall needs a farther catch", function()
	T.check(TorsoBody.authority(3) > TorsoBody.authority(1), "authority grows with support room")
	T.near(TorsoBody.authority(0), 0, 1e-9, "no support, no restoring torque")
	local slow = TorsoBody.capture(Vector3.new(0, 0, -0.2), Vector3.zero).Magnitude
	local fast = TorsoBody.capture(Vector3.new(0, 0, -0.2), Vector3.new(0, 0, -1.2)).Magnitude
	T.check(fast > slow, "a faster tip puts the capture point farther out")
	local tilt, rate = TorsoBody.step(Vector3.new(0, 0, -0.3), Vector3.zero, 0, Vector3.zero, 0.1)
	T.check(tilt.Magnitude > 0.3 and rate.Magnitude > 0, "with no support gravity tips it over")
	local arrested = TorsoBody.arrests(Vector3.new(0, 0, -0.1), Vector3.zero, 3, Vector3.zero)
	T.check(arrested, "good support arrests a small tilt")
	local lost = TorsoBody.arrests(Vector3.new(0, 0, -0.6), Vector3.new(0, 0, -2), 0.45, Vector3.zero)
	T.check(not lost, "a big, fast tip with little support is not arrested")
end)

T.test("balance: the same tip is caught on open floor and not where there is no floor to step on", function()
	local open = World.fromLayout({ FLOOR })
	local a = tipped(open, 0.25, 0.4, 3)
	a:getState().mode = "Stumble"
	local sa = settle(a, 2)
	T.check(sa.counters.falls == 0 and sa.mode == "Upright", "caught on open floor: " .. sa.mode)
	T.check(sa.counters.catches >= 1, "with a catch step")

	-- The same state, with the floor ending just ahead of the feet: nowhere to step.
	local edge = World.fromLayout({
		{ name = "Floor", kind = "floor", center = Vector3.new(0, -0.5, 14), size = Vector3.new(20, 1, 8) },
	})
	local b = tipped(edge, 0.25, 0.4, 3)
	b:getState().mode = "Stumble"
	local sb = settle(b, 3)
	T.check(sb.counters.falls == 1, "falls with no floor ahead: " .. sb.mode)
	T.check(string.find(sb.lastReason, "no catch", 1, true) ~= nil, "reason: " .. sb.lastReason)
	T.check((sb.fall :: any).entryTilt >= Tuning.Balance.MinFallTilt - 1e-6, "and only after tipping 45 degrees")
end)

T.test("balance: a viable catch is planned and taken; a blocked one is reported and the fall continues", function()
	local open = World.fromLayout({ FLOOR })
	local c = tipped(open, 0.3, 0.9, 3)
	local s = c:getState()
	s.mode = "Stumble"
	c:step({ move = N, sprint = false, aim = F }, 1 / 120)
	T.check(s.balance.catchViable or s.balance.arrested, "a catch is viable on open floor")
	T.check(s.balance.bestLanding ~= nil or s.balance.arrested, "a best landing is projected")

	-- A wall right where the foot has to land and swing through.
	local walled = World.fromLayout({
		FLOOR,
		{ name = "Wall", kind = "box", center = Vector3.new(0, 3, 6.6), size = Vector3.new(20, 6, 1) },
	})
	local d = tipped(walled, 0.5, 1.4, 6)
	d:getState().mode = "Stumble"
	local seen = ""
	for _ = 1, 360 do
		d:step({ move = N, sprint = false, aim = F }, 1 / 120)
		local info = d:getState().balance
		if info.catchReason ~= "" then
			seen = info.catchReason
		end
	end
	T.check(seen ~= "", "a failed catch has a reason: " .. seen)
end)

T.test("balance: reset clears the physical state", function()
	local c = tipped(World.fromLayout({ FLOOR }), 0.6, 2, 8)
	c:getState().mode = "Stumble"
	settle(c, 1)
	c:reset()
	local s = c:getState()
	T.check(s.mode == "Upright", "upright")
	T.near(s.tilt.Magnitude, 0, 1e-9, "no tilt")
	T.near(s.tiltRate.Magnitude, 0, 1e-9, "no tilt rate")
	T.check(not s.balance.inevitable, "nothing inevitable")
	T.near(s.velocity.Magnitude, 0, 1e-9, "at rest")
end)
