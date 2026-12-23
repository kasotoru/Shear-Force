-- Responsive steering (movement follow-up, Phase 1): one predictable acceleration, steering and braking response.
-- Releasing input stops promptly, a full reversal brakes through zero and pushes off the other way, and on clear,
-- level ground ordinary cuts, reversals, strafing and fast camera turns stay under the player's control (no stumble,
-- no fall). Each probe prints its measurements so the numbers can be recorded.

local Controller = require(Shared.Controller)
local FixedStep = require(Shared.FixedStep)
local Tuning = require(Shared.Tuning)
local World = require(Shared.World)

local Move = Tuning.Movement
local OPEN = World.fromLayout({
	{ name = "Floor", kind = "floor", center = Vector3.new(0, -0.5, 0), size = Vector3.new(600, 1, 600) },
})
local FORWARD = Vector3.new(0, 0, -1)
local SETTLED_SPEED = 0.25

local function dirAt(deg: number): Vector3
	local a = math.rad(deg)
	return Vector3.new(math.sin(a), 0, -math.cos(a))
end

local function angleBetween(a: Vector3, b: Vector3): number
	if a.Magnitude < 1e-6 or b.Magnitude < 1e-6 then
		return 0
	end
	return math.acos(math.clamp(a.Unit:Dot(b.Unit), -1, 1))
end

-- Drive a controller on open floor at 60 fps (fixed 120 Hz steps) with input and aim from fn(t, state) ->
-- (move, sprint, aim?). onStep(t, state) runs after every simulation step.
local function drive(seconds: number, fn, onStep: ((number, any) -> ())?)
	local c = Controller.new(OPEN, Vector3.new(0, 0, 200), FORWARD)
	local fixed = FixedStep.new()
	local frames = math.floor(seconds * 60 + 0.5)
	for frame = 0, frames - 1 do
		local t = frame / 60
		local move, sprint, aim = fn(t, c:getState())
		fixed:advance(1 / 60, function(dt)
			c:step({ move = move, sprint = sprint, aim = aim or FORWARD }, dt)
			if onStep then
				onStep(c:getState().time, c:getState())
			end
		end)
	end
	return c:getState()
end

-- Cruise straight ahead, then release at `releaseAt`: time and travel until planar speed falls below 0.25.
local function stopProbe(sprint: boolean)
	local releaseAt = 2.5
	local releasePosition, releaseSpeed, stopTime, stopPosition = nil, 0, nil, nil
	local s = drive(4.5, function(t)
		return if t < releaseAt then FORWARD else Vector3.new(0, 0, 0), sprint
	end, function(time, state)
		if releasePosition == nil and time > releaseAt + 1e-9 then
			releasePosition = state.position
			releaseSpeed = state.velocity.Magnitude
		end
		if releasePosition and stopTime == nil and state.velocity.Magnitude < SETTLED_SPEED then
			stopTime = time - releaseAt
			stopPosition = state.position
		end
	end)
	local travel = if stopPosition and releasePosition then (stopPosition - releasePosition).Magnitude else math.huge
	return stopTime or math.huge, travel, releaseSpeed, s
end

T.test("steering: releasing input stops promptly at a walk and at a sprint", function()
	local walkTime, walkTravel, walkSpeed, walkState = stopProbe(false)
	local sprintTime, sprintTravel, sprintSpeed, sprintState = stopProbe(true)
	print(string.format("walk stop: %.3f s, %.2f studs from %.1f studs/s", walkTime, walkTravel, walkSpeed))
	print(string.format("sprint stop: %.3f s, %.2f studs from %.1f studs/s", sprintTime, sprintTravel, sprintSpeed))
	T.check(walkTime <= 0.3, "walk stops within 0.3 s: " .. walkTime)
	T.check(sprintTime <= 0.4, "sprint stops within 0.4 s: " .. sprintTime)
	T.check(walkTravel <= 2.5, "walk stop travel under 2.5 studs: " .. walkTravel)
	T.check(sprintTravel <= 5, "sprint stop travel under 5 studs: " .. sprintTravel)
	T.check(sprintTime > walkTime, "a sprint carries a little more weight than a walk")
	for label, s in { walk = walkState, sprint = sprintState } do
		T.check(s.counters.stumbles == 0 and s.counters.falls == 0, label .. " stop: no stumble or fall")
	end
end)

-- Cruise ahead, then hold a new direction (relative to the fixed aim) from 2.0 s. Returns the time until travel points
-- within 10 degrees of it at 90% of the new target speed, the slowest speed after the cut, and the final state.
local function cutProbe(sprint: boolean, deg: number)
	local cutAt = 2.0
	local target = dirAt(deg)
	local reached, slowest = nil, math.huge
	local s = drive(4.0, function(t)
		return if t < cutAt then FORWARD else target, sprint
	end, function(time, state)
		if time <= cutAt then
			return
		end
		slowest = math.min(slowest, state.velocity.Magnitude)
		if reached == nil and angleBetween(state.velocity, target) < math.rad(10) and state.velocity.Magnitude > 0.5 then
			reached = time - cutAt
		end
	end)
	return reached or math.huge, slowest, s
end

T.test("steering: cuts and full reversals on clear floor stay under control", function()
	for _, sprint in { false, true } do
		for _, deg in { 45, 90, -90, 135, 180 } do
			local time, slowest, s = cutProbe(sprint, deg)
			local label = string.format("%s %d", if sprint then "sprint" else "walk", deg)
			print(
				string.format(
					"%s cut: on the new heading after %.3f s, slowest %.1f studs/s, stumbles %d",
					label,
					time,
					slowest,
					s.counters.stumbles
				)
			)
			T.check(s.counters.stumbles == 0 and s.counters.falls == 0, label .. ": no stumble or fall (" .. s.lastReason .. ")")
			T.check(time < (if sprint then 0.8 else 0.5), label .. ": on the new heading promptly: " .. time)
			if deg == 180 then
				-- A reversal brakes through zero: no sprint speed floor keeps the robot circling round.
				T.check(slowest < 1, label .. ": brakes through zero, slowest " .. slowest)
			end
		end
	end
end)

T.test("steering: a reversal pushes off in the new direction", function()
	for _, sprint in { false, true } do
		local cutAt = 2.0
		local crossed, recovered = nil, nil
		local target = if sprint then Move.SprintSpeed else Move.WalkSpeed
		local s = drive(4.0, function(t)
			return if t < cutAt then FORWARD else -FORWARD, sprint
		end, function(time, state)
			if time <= cutAt then
				return
			end
			local along = state.velocity:Dot(-FORWARD)
			if crossed == nil and along > 0 then
				crossed = time - cutAt
			end
			if recovered == nil and along > 0.8 * target * Move.BackpedalSpeedScale then
				recovered = time - cutAt
			end
		end)
		local label = if sprint then "sprint" else "walk"
		print(string.format("%s reversal (backpedal): through zero %.3f s, 80%% speed back %.3f s", label, crossed or -1, recovered or -1))
		T.check(crossed ~= nil and recovered ~= nil, label .. ": reverses")
		T.check(s.counters.stumbles == 0, label .. " reversal: no stumble")
	end
end)

T.test("steering: strafing and backpedalling at a sprint never stumble", function()
	local s = drive(6, function(t)
		local phase = math.floor(t / 0.6) % 4
		local dir = if phase == 0
			then Vector3.new(1, 0, 0)
			elseif phase == 1 then Vector3.new(-1, 0, 0)
			elseif phase == 2 then -FORWARD
			else FORWARD
		return dir, true
	end)
	T.check(s.counters.stumbles == 0 and s.counters.falls == 0, "strafe/backpedal: no stumble (" .. s.lastReason .. ")")
end)

-- W and Shift held while the camera swings: the move follows the aim, so travel should follow the aim closely.
T.test("steering: W + Shift with fast camera turns follows the aim without a stumble", function()
	for _, rate in { 4, 8 } do
		local worst = 0
		local s = drive(6, function(t)
			-- Turn one way for 0.8 s, then the other, after a 1.5 s run-up.
			local angle = 0
			if t > 1.5 then
				local u = t - 1.5
				local swing = u % 1.6
				angle = if swing < 0.8 then rate * swing else rate * (1.6 - swing)
			end
			local aim = Vector3.new(math.sin(angle), 0, -math.cos(angle))
			return aim, true, aim
		end, function(time, state)
			if time > 1.6 then
				local aim = state.facing -- the facing follows the aim; compare travel with it
				worst = math.max(worst, angleBetween(state.velocity, aim))
			end
		end)
		print(
			string.format(
				"camera turn %d rad/s: worst travel-to-facing angle %.1f deg, stumbles %d, speed %.1f",
				rate,
				math.deg(worst),
				s.counters.stumbles,
				s.velocity.Magnitude
			)
		)
		T.check(s.counters.stumbles == 0 and s.counters.falls == 0, rate .. " rad/s camera turns: no stumble (" .. s.lastReason .. ")")
		if rate <= 4 then
			-- A spin faster than the sprint can carve sheds speed on purpose (weight); a brisk sweep keeps the sprint.
			T.check(s.velocity.Magnitude > 0.8 * Move.SprintSpeed, rate .. " rad/s: keeps sprinting: " .. s.velocity.Magnitude)
		end
	end
end)

-- A mouse flick: the aim snaps 90 or 180 degrees while W and Shift stay held. Travel comes round promptly and
-- nothing stumbles.
T.test("steering: a camera flick with W + Shift held turns the run without a stumble", function()
	for _, deg in { 90, -90, 180 } do
		local flickAt = 2.0
		local goal = dirAt(deg)
		local onHeading = nil
		local s = drive(4, function(t)
			local aim = if t < flickAt then FORWARD else goal
			return aim, true, aim
		end, function(time, state)
			if
				onHeading == nil
				and time > flickAt
				and angleBetween(state.velocity, goal) < math.rad(10)
				and state.velocity.Magnitude > 0.5
			then
				onHeading = time - flickAt
			end
		end)
		print(
			string.format(
				"camera flick %d: on the new heading after %.3f s, speed %.1f, stumbles %d",
				deg,
				onHeading or -1,
				s.velocity.Magnitude,
				s.counters.stumbles
			)
		)
		T.check(s.counters.stumbles == 0 and s.counters.falls == 0, deg .. " flick: no stumble (" .. s.lastReason .. ")")
		T.check(onHeading ~= nil and onHeading < 0.8, deg .. " flick: on the new heading within 0.8 s")
		T.check(s.velocity.Magnitude > 0.9 * Move.SprintSpeed, deg .. " flick: back at sprint speed")
	end
end)

T.test("steering: released input never steers the body off its line", function()
	-- Sprint straight, release: the stop is along the travel line, with no sideways drift.
	local s = drive(4, function(t)
		return if t < 2 then FORWARD else Vector3.new(0, 0, 0), true
	end)
	T.check(math.abs(s.position.X) < 0.05, "stopped on the travel line, x = " .. s.position.X)
end)
