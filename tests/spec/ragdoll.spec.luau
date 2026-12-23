-- The Controller's side of the ragdoll handoff. The ragdoll itself (Ragdoll.luau, RobotView.luau) needs the Roblox
-- engine; here a synthetic sample stands in for the physics, so these checks cover the hand-off logic only.

local Tuning = require(Shared.Tuning)

local N = Drive.NONE
local LANE = Vector3.new(20, 0, 30)
local CUT = Vector3.new(0.7071, 0, 0.7071)
local FPS = 60

-- A controller on the first frame of a fall on open floor (where the view would attach the ragdoll).
local function fallen(existing)
	-- Sprint at the crate; once it trips, a hard hit knocks it over (the stand-in for a collision or blow).
	local c = existing or Drive.new()
	local start = c:getState().time
	local baseTrips = c:getState().counters.trips
	local knocked = false
	for _ = 0, FPS * 5 do
		T.check(c:getState().time - start < 6, "it keeps running")
		if not knocked and c:getState().counters.trips > baseTrips then
			knocked = true
			Drive.knockOver(c, CUT)
		end
		for _ = 1, 2 do
			c:step({ move = if knocked then N else Drive.FORWARD, sprint = not knocked }, 1 / 120)
		end
		if c:getState().mode == "Fallen" then
			return c
		end
	end
	error("it never fell")
end

-- Step for `seconds`, feeding the same ragdoll sample every frame (nil: feed nothing).
local function feedFor(c, seconds: number, position: Vector3?, speed: number, recoverAt: number?)
	for frame = 0, math.floor(seconds * FPS + 0.5) - 1 do
		if position then
			c:feedRagdoll(position, speed)
		end
		if recoverAt and frame == math.floor(recoverAt * FPS) then
			c:requestRecover()
		end
		for _ = 1, 2 do
			c:step({ move = N, sprint = false }, 1 / 120)
		end
	end
end

T.test("ragdoll: only a fallen robot can hand over to the physics", function()
	local c = Drive.new(LANE)
	T.check(c:attachRagdoll() == false, "nothing to attach to while upright")
	local down = fallen()
	T.check(down:getState().fall.external == false, "the kinematic knockdown runs until the view attaches")
	T.check(down:attachRagdoll() == true, "attached")
	T.check(down:getState().fall.external == true, "external")
end)

T.test("ragdoll: while it tumbles the robot follows the pelvis and does not count as down", function()
	local c = fallen()
	c:attachRagdoll()
	feedFor(c, 1, Vector3.new(21, 0.8, -12), 8)
	local s = c:getState()
	T.check(not (s.fall :: any).settled, "still moving, not lying yet")
	T.near(s.position.X, 21, 1e-6, "follows the pelvis X")
	T.near(s.position.Z, -12, 1e-6, "follows the pelvis Z")
	T.near(s.position.Y, 0, 1e-6, "stands on the floor under the pelvis")
	T.near(s.velocity.Magnitude, 0, 1e-9, "no leftover planar velocity")
	c:requestRecover()
	c:step({ move = N, sprint = false }, 1 / 120)
	T.check(c:getState().mode == "Fallen", "cannot stand while tumbling")
end)

T.test("ragdoll: lying still for the settle time ends the tumble, then the minimum time down applies", function()
	local c = fallen()
	c:attachRagdoll()
	feedFor(c, 0.4, Vector3.new(21, 0.4, -12), 0.2)
	T.check(not (c:getState().fall :: any).settled, "not still long enough yet")
	feedFor(c, 0.3, Vector3.new(21, 0.4, -12), 0.2)
	local fall = c:getState().fall :: any
	T.check(fall.settled, "settled after " .. Tuning.Ragdoll.SettleTime .. " s below the speed limit")
	local down = false
	for _, e in c:getState().events do
		if e.kind == "down" then
			down = true
		end
	end
	T.check(down, "a down event was recorded")
	-- Space right away is too soon.
	c:requestRecover()
	c:step({ move = N, sprint = false }, 1 / 120)
	T.check(c:getState().mode == "Fallen" and c:getState().lastNotice == "too soon to stand", "too soon: " .. c:getState().lastNotice)
	-- Moving again resets the settle timer only before settling, so a later bump does not un-settle it.
	feedFor(c, Tuning.Fall.MinDownTime + 0.2, Vector3.new(21, 0.4, -12), 5)
	T.check((c:getState().fall :: any).settled, "stays settled")
	feedFor(c, 0.1, Vector3.new(21, 0.4, -12), 0.1, 0)
	T.check(c:getState().mode == "GettingUp", "Space stands up after the minimum time: " .. c:getState().mode)
	local to = (c:getState().getUp :: any).to
	local world = Drive.arenaWorld()
	T.check(world:isClear(to, Tuning.Rig.StanceHalfWidth + 0.4, to.Y + 0.05, to.Y + Tuning.Rig.BodyClearance), "the stand spot is clear")
	feedFor(c, Tuning.Fall.GetUpTime + 0.2, nil, 0)
	local s = c:getState()
	T.check(s.mode == "Upright" and s.counters.getUps == 1, "upright after the get-up")
	T.near(s.velocity.Magnitude + s.lean.Magnitude, 0, 1e-9, "clean state")
	T.check(s.fall == nil and s.getUp == nil, "no ragdoll state left behind")
	local walk = Drive.run(c, 1, FPS, function()
		return Drive.FORWARD, false
	end)
	T.near(walk.maxSpeed, Tuning.Movement.WalkSpeed, 1e-6, "controls respond again")
end)

T.test("ragdoll: a body that never reports (no samples) still settles at the backstop", function()
	local c = fallen()
	c:attachRagdoll()
	feedFor(c, Tuning.Ragdoll.MaxTime - 0.2, nil, 0)
	T.check(not (c:getState().fall :: any).settled, "not before the backstop")
	feedFor(c, 0.5, nil, 0)
	T.check((c:getState().fall :: any).settled, "settled at the backstop")
end)

T.test("ragdoll: lying across the crate never stands the robot up inside it", function()
	local c = fallen()
	c:attachRagdoll()
	-- Pelvis resting on the crate top.
	feedFor(c, Tuning.Ragdoll.SettleTime + Tuning.Fall.MinDownTime + 0.3, Vector3.new(0, 1.4, 0.3), 0.1)
	T.near(c:getState().position.Y, 1.0, 1e-6, "the support point is the crate top")
	feedFor(c, 0.1, Vector3.new(0, 1.4, 0.3), 0.1, 0)
	local s = c:getState()
	T.check(s.mode == "GettingUp" or s.lastNotice == "no clear floor to stand on", "either stands clear or refuses: " .. s.mode)
	if s.mode == "GettingUp" then
		local to = (s.getUp :: any).to
		local world = Drive.arenaWorld()
		T.check(
			world:isClear(to, Tuning.Rig.StanceHalfWidth + 0.4, to.Y + 0.05, to.Y + Tuning.Rig.BodyClearance),
			"legs clear at " .. tostring(to)
		)
		T.check(world:isClear(to, Tuning.Rig.BodyRadius, to.Y + Tuning.Rig.BodyClearance, to.Y + Tuning.Rig.BodyHeight), "body clear")
	end
end)

T.test("ragdoll: reset drops the ragdoll hand-off completely", function()
	local c = fallen()
	c:attachRagdoll()
	feedFor(c, 0.3, Vector3.new(21, 0.8, -12), 8)
	c:reset()
	T.check(c.ragdollSample == nil, "the sample is cleared on reset")
	local s = c:getState()
	T.check(s.mode == "Upright" and s.fall == nil, "upright, no fall")
	T.check(c.ragdollSample == nil, "the last sample is forgotten")
	T.check(c:attachRagdoll() == false, "nothing left to attach to")
	-- A stale sample must not leak into the next fall.
	-- Same controller, driven back to the start of the lane first.
	c:reset()
	c = fallen(c)
	T.check(c:getState().mode == "Fallen", "falls again")
	T.check((c:getState().fall :: any).external == false, "the new fall starts kinematic")
	c:attachRagdoll()
	feedFor(c, 0.1, nil, 0)
	T.check(c:getState().position.Z ~= -12, "does not jump to the old sample")
end)
