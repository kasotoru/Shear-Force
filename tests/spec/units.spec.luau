-- Unit checks for World, Locomotion, Footing and FixedStep.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local Locomotion = require(Shared.Locomotion)
local Footing = require(Shared.Footing)
local FixedStep = require(Shared.FixedStep)
local Controller = require(Shared.Controller)

local world = World.fromLayout(Tuning.Arena.Boxes)
local DT = 1 / 120

T.test("world: ground under the crate top and beside it", function()
	T.near(world:groundAt(0, 0, 5) :: number, 1.0, 1e-6, "crate top")
	T.near(world:groundAt(0, 5, 5) :: number, 0.0, 1e-6, "floor")
	T.near(world:groundAt(0, 0, 0.5) :: number, 0.0, 1e-6, "ray starting below the crate top finds the floor")
	T.check(world:groundAt(100, 0, 5) == nil, "no ground outside the arena")
end)

T.test("world: a low sweep into the crate face reports a side hit below the top", function()
	local hit = world:sweep(Vector3.new(0, 0.4, 3), Vector3.new(0, 0.4, 0), 0.2)
	T.check(hit ~= nil, "expected a hit")
	local h = hit :: World.Hit
	T.near(h.normal.Z, 1, 1e-6, "normal faces +Z")
	T.near(h.position.Z, 1.25 + 0.2, 1e-4, "contact at the face plus radius")
	T.check(h.box.name == "Crate", "hit the crate")
	T.check(world:sweep(Vector3.new(0, 1.6, 3), Vector3.new(0, 1.6, -3), 0.2) == nil, "a high sweep clears it")
end)

T.test("world: body cylinder is pushed out of walls and clear of the low crate", function()
	local corrected, normal = world:pushOut(Vector3.new(39.5, 0, 0), 1, 1.2, 5.6)
	T.near(corrected.X, 39, 1e-4, "pushed off the east wall")
	T.check(normal.X < 0, "normal points back into the arena")
	T.check(world:isClear(Vector3.new(0, 0, 0), 1, 1.2, 5.6), "the crate is below the body clearance")
	T.check(not world:isClear(Vector3.new(0, 0, 0), 0.9, 0.05, 1.2), "but it fills the leg volume")
end)

T.test("locomotion: accelerates to walk speed in time and stops by braking", function()
	local v = Vector3.zero
	local t = 0
	while v.Magnitude < Tuning.Movement.WalkSpeed - 1e-6 and t < 2 do
		v = Locomotion.step(v, Vector3.new(0, 0, -Tuning.Movement.WalkSpeed), 60, DT, 1).velocity
		t += DT
	end
	T.near(t, Tuning.Movement.WalkSpeed / Tuning.Movement.Acceleration, 2 * DT, "time to walk speed")
	local stopT = 0
	while v.Magnitude > 0 and stopT < 2 do
		local r = Locomotion.step(v, Vector3.zero, Locomotion.grip(v.Magnitude, 1), DT, 1)
		T.check(r.excess.Magnitude == 0, "releasing input is a controlled stop with no excess")
		v = r.velocity
		stopT += DT
	end
	T.near(stopT, Tuning.Movement.WalkSpeed / Tuning.Movement.Braking, 3 * DT, "time to stop from walk")
end)

T.test("locomotion: a sharp turn at sprint exceeds grip, the same turn at walk does not", function()
	local sprintTurn = Locomotion.step(Vector3.new(0, 0, -20), Vector3.new(20, 0, 0), Locomotion.grip(20, 1), DT, 1)
	T.check(sprintTurn.excess.Magnitude > 5, "sprint cut leaves unheld demand")
	local walkTurn = Locomotion.step(Vector3.new(0, 0, -9), Vector3.new(9, 0, 0), Locomotion.grip(9, 1), DT, 1)
	T.check(walkTurn.excess.Magnitude == 0, "walk cut is held")
	T.check(Locomotion.grip(20, 1) < Locomotion.grip(9, 1), "grip falls with speed")
end)

T.test("locomotion: facing turns at a bounded rate in the shorter direction", function()
	local f = Locomotion.turnToward(Vector3.new(0, 0, -1), Vector3.new(1, 0, 0), 0.1)
	T.check(f.X > 0 and f.Z < 0, "turned toward +X")
	T.near(math.acos(f:Dot(Vector3.new(0, 0, -1))), 0.1, 1e-6, "by the step angle")
	local g = Locomotion.turnToward(Vector3.new(0, 0, -1), Vector3.new(-1, 0, 0), 0.1)
	T.check(g.X < 0, "turned toward -X")
	local h = Locomotion.turnToward(Vector3.new(0, 0, -1), Vector3.new(0.05, 0, -1), 0.5)
	T.near(h:Dot(Vector3.new(0.05, 0, -1).Unit), 1, 1e-9, "snaps when within the step")
end)

T.test("footing: a landing half on the crate edge is rejected for a flat spot", function()
	local landing = Footing.findLanding(world, {
		desired = Vector3.new(0, 0, 1.25), -- straddling the near face
		hip = Vector3.new(0, 0, 2.5),
		supportY = 0,
		reach = 2.3,
		along = Vector3.new(0, 0, -1),
		pullBack = Vector3.new(0, 0, -1),
	})
	T.check(landing ~= nil, "found an alternative")
	local l = landing :: Vector3
	local onTop = l.Y == 1 and l.Z < 1.25 - 0.45
	local beforeFace = l.Y == 0 and l.Z > 1.25 + 0.45
	T.check(onTop or beforeFace, "landing is flat under the whole foot: " .. tostring(l))
end)

T.test("footing: no landing over missing ground", function()
	local small = World.fromLayout({
		{ name = "Floor", kind = "floor", center = Vector3.new(0, -0.5, 0), size = Vector3.new(4, 1, 4) },
	})
	local landing, reason = Footing.findLanding(small, {
		desired = Vector3.new(0, 0, -8),
		hip = Vector3.new(0, 0, -6.5),
		supportY = 0,
		reach = 2.3,
		along = Vector3.new(0, 0, -1),
		pullBack = Vector3.new(0, 0, -1),
	})
	T.check(landing == nil, "nothing to stand on")
	T.check(reason ~= nil, "a reason is given")
end)

T.test("footing: a walk-length swing can lift over the crate, a sprint-length swing cannot", function()
	local start = Vector3.new(0, 0, 2.2)
	local target = Vector3.new(0, 0, -2.2) -- floor beyond the crate
	local walkArc, walkShort = Footing.planArc(world, start, target, Tuning.Footing.StepTimeWalk)
	local sprintArc, sprintShort = Footing.planArc(world, start, target, Tuning.Footing.StepTimeSprint)
	T.check(not walkShort, "walk swing clears: arc " .. walkArc)
	T.check(sprintShort, "sprint swing is short of the profile: arc " .. sprintArc)
	-- Following the capped sprint arc meets the face.
	local foot = Footing.newFoot("Left", -1, start)
	Footing.startSwing(world, foot, target, Tuning.Footing.StepTimeSprint, false)
	local event = nil
	for _ = 1, 60 do
		event = Footing.advance(world, foot, DT)
		if event then
			break
		end
	end
	T.check(event ~= nil and event.kind == "caught", "the late foot is caught on the crate face")
end)

T.test("fixed step: equal simulated time at different frame rates", function()
	for _, fps in { 30, 60, 144, 240 } do
		local fixed = FixedStep.new()
		local total = 0
		for _ = 1, fps * 2 do
			fixed:advance(1 / fps, function(dt)
				total += dt
			end)
		end
		T.near(total, 2, 1 / Tuning.Simulation.StepRate + 1e-9, "simulated time at " .. fps .. " fps")
	end
end)

T.test("facing spring: smooth start, bounded rate, no overshoot, eases into the target", function()
	local facing, omega = Vector3.new(0, 0, -1), 0
	local target = Vector3.new(-1, 0, 0) -- 90 degrees to the left
	local maxRate, accel, stiffness, dt = 8, 40, 9, 1 / 120
	local firstOmega, previous, peak = nil, 0, 0
	local settled = nil
	for i = 1, 240 do
		facing, omega = Locomotion.turnSpring(facing, target, omega, maxRate, accel, stiffness, dt)
		firstOmega = firstOmega or omega
		T.check(math.abs(omega - previous) <= accel * dt + 1e-9, "turn speed changes smoothly")
		T.check(math.abs(omega) <= maxRate + 1e-9, "turn speed is capped")
		T.check(facing:Dot(target) <= 1 + 1e-9 and facing.X <= 1e-9, "never swings past the target")
		peak = math.max(peak, omega)
		previous = omega
		if settled == nil and facing:Dot(target) > 0.9999 then
			settled = i * dt
		end
	end
	T.check((firstOmega :: number) < maxRate * 0.1, "starts gently instead of at full rate")
	T.check(peak > maxRate * 0.5, "builds up to a real turn speed: " .. peak)
	T.check(settled ~= nil and (settled :: number) < 1.2, "arrives in about a second: " .. tostring(settled))
	T.near(omega, 0, 1e-6, "ends at rest")
	-- Release the input mid-turn: the turn coasts to a stop instead of cutting off.
	local f, w = Vector3.new(0, 0, -1), 0
	for _ = 1, 20 do
		f, w = Locomotion.turnSpring(f, target, w, maxRate, accel, stiffness, dt)
	end
	local before = w
	f, w = Locomotion.turnSpring(f, nil, w, maxRate, accel, stiffness, dt)
	T.check(w > 0 and w < before, "turn speed decays rather than stops dead")
	-- Right turns have the opposite sign.
	local _, right = Locomotion.turnSpring(Vector3.new(0, 0, -1), Vector3.new(1, 0, 0), 0, maxRate, accel, stiffness, dt)
	T.check(right < 0, "right turn is negative")
end)

T.test("lean limits: stumble 1.1 / fall 1.7 walking, 0.7 / 1.8 from 11 studs/s, blended between", function()
	local walk = Tuning.Balance.StumbleThreshold
	local sprint = Tuning.Balance.StumbleThresholdSprint
	T.near(Controller.stumbleThreshold(0), walk, 1e-9, "standing")
	T.near(Controller.stumbleThreshold(Tuning.Movement.WalkSpeed), walk, 1e-9, "walking")
	T.near(Controller.stumbleThreshold(Tuning.Balance.StumbleSprintSpeed), sprint, 1e-9, "fast run")
	T.near(Controller.stumbleThreshold(Tuning.Movement.SprintSpeed), sprint, 1e-9, "sprint")
	local middle = Controller.stumbleThreshold((Tuning.Movement.WalkSpeed + Tuning.Balance.StumbleSprintSpeed) / 2)
	T.near(middle, (walk + sprint) / 2, 1e-9, "halfway")
	T.near(walk, 1.1, 1e-9, "walk stumble value")
	T.near(sprint, 0.7, 1e-9, "sprint stumble value")
	local sprintSpeed = Tuning.Balance.StumbleSprintSpeed
	T.near(Controller.fallThreshold(0), 1.7, 1e-9, "walk fall value")
	T.near(Controller.fallThreshold(Tuning.Movement.WalkSpeed), 1.7, 1e-9, "walking fall")
	T.near(Controller.fallThreshold(sprintSpeed), 1.8, 1e-9, "sprint fall value")
	T.near(Controller.fallThreshold(Tuning.Movement.SprintSpeed), 1.8, 1e-9, "full sprint fall")
	T.near(Controller.fallThreshold((Tuning.Movement.WalkSpeed + sprintSpeed) / 2), 1.75, 1e-9, "halfway fall")
end)

T.test("aim: the robot turns to face the aim direction while idle and while walking sideways", function()
	local c = Controller.new(world, Vector3.new(20, 0, 20), Vector3.new(0, 0, -1))
	local aim = Vector3.new(1, 0, 0)
	for _ = 1, 120 do
		c:step({ move = Vector3.zero, sprint = false, aim = aim }, DT)
	end
	T.check(c:getState().facing:Dot(aim) > 0.99, "idle robot faces the aim")
	local start = c:getState().position
	for _ = 1, 240 do
		c:step({ move = Vector3.new(0, 0, -1), sprint = false, aim = aim }, DT)
	end
	local s = c:getState()
	T.check(s.facing:Dot(aim) > 0.99, "still faces the aim while moving across it")
	T.check(s.position.Z < start.Z - 5, "and moved along the requested direction")
end)

T.test("gait: feet land on their own side when moving sideways or diagonally with a fixed facing", function()
	for _, move in { Vector3.new(1, 0, 0), Vector3.new(-1, 0, 0), Vector3.new(1, 0, -1).Unit, Vector3.new(-1, 0, 1).Unit } do
		for _, sprint in { false, true } do
			local c = Controller.new(world, Vector3.new(-move.X * 30, 0, if move.Z == 0 then 25 else -move.Z * 20), Vector3.new(0, 0, -1))
			local worst = math.huge
			local landings = 0
			local lastPlanted = { false, false }
			for i = 1, 420 do
				c:step({ move = move, sprint = sprint, aim = Vector3.new(0, 0, -1) }, DT)
				local s = c:getState()
				for index, foot in s.feet do
					local planted = foot.state == "Planted"
					if planted and not lastPlanted[index] and i > 120 and s.mode == "Upright" then
						-- Just landed: measure against the body now.
						local right = Footing.right(s.facing)
						worst = math.min(worst, (foot.position - s.position):Dot(right) * foot.sideSign)
						landings += 1
					end
					lastPlanted[index] = planted
				end
			end
			T.check(landings >= 2, "the feet actually stepped")
			T.check(worst > -0.3, string.format("feet land on their own side (worst %.2f, sprint %s)", worst, tostring(sprint)))
		end
	end
end)

T.test("stumble: catch steps are quicker the slower the body is", function()
	local function stepTimeAt(speed: number): number
		local share = math.clamp(speed / Tuning.Movement.SprintSpeed, 0, 1)
		local B = Tuning.Balance
		return B.RecoveryStepTimeStill + (B.RecoveryStepTime - B.RecoveryStepTimeStill) * share
	end
	T.check(stepTimeAt(0) < stepTimeAt(9) and stepTimeAt(9) < stepTimeAt(20), "monotonic in speed")
	T.near(stepTimeAt(20), Tuning.Balance.RecoveryStepTime, 1e-9, "sprint value")
end)
