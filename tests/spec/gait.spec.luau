-- Speeds, momentum, the sprint floor, the 45 degree fall gate, and the responsive first step / dynamic gait.

local Tuning = require(Shared.Tuning)
local Locomotion = require(Shared.Locomotion)
local Controller = require(Shared.Controller)
local Footing = require(Shared.Footing)
local World = require(Shared.World)

local F, B, R, L, N = Drive.FORWARD, Drive.BACK, Drive.RIGHT, Drive.LEFT, Drive.NONE
local LANE = Vector3.new(20, 0, 30)
local DT = 1 / 120
local Move = Tuning.Movement
local FootT = Tuning.Footing

-- Step a controller with a fixed aim (so the facing stays put) for `seconds`; fn(t, state) -> move, sprint.
local function run(c, seconds, fn, aim)
	local steps = math.floor(seconds / DT + 0.5)
	for index = 0, steps - 1 do
		local t = index * DT
		local move, sprint = fn(t, c:getState())
		c:step({ move = move, sprint = sprint and true or false, aim = aim or F }, DT)
	end
end

T.test("speeds: walking tops out at 15 studs/s and sprinting at 25", function()
	T.near(Move.WalkSpeed, 15, 1e-9, "walk speed setting")
	T.near(Move.SprintSpeed, 25, 1e-9, "sprint speed setting")
	local walk = Drive.new()
	local walkTrace = Drive.run(walk, 1.5, 60, function()
		return F, false
	end)
	T.near(walkTrace.maxSpeed, 15, 1e-3, "walk top speed")
	local sprint = Drive.new(LANE)
	local sprintTrace = Drive.run(sprint, 2.5, 60, function()
		return F, true
	end)
	T.near(sprintTrace.maxSpeed, 25, 1e-3, "sprint top speed")
end)

T.test("momentum: halving it halves the time to reverse, and a turn sheds less speed", function()
	local function reversalTime(momentum: number): number
		local saved = Move.Momentum
		Move.Momentum = momentum
		local v = Vector3.new(0, 0, -Move.WalkSpeed)
		local t = 0
		while v.Z < 0 and t < 3 do
			local grip = Locomotion.grip(v.Magnitude, 1)
			v = Locomotion.step(v, Vector3.new(0, 0, Move.WalkSpeed), grip, DT, 1).velocity
			t += DT
		end
		Move.Momentum = saved
		return t
	end
	local full, half = reversalTime(1), reversalTime(0.5)
	T.note(string.format("walk reversal: %.3fs with full momentum, %.3fs with half", full, half))
	T.check(half < full * 0.6 and half > full * 0.4, "reversal takes about half as long")
	-- A sprint-speed 90 degree cut keeps most of its speed.
	local v = Vector3.new(0, 0, -Move.SprintSpeed)
	local minSpeed = math.huge
	for _ = 1, 120 do
		v = Locomotion.step(v, Vector3.new(Move.SprintSpeed, 0, 0), Locomotion.grip(v.Magnitude, 1), DT, 1).velocity
		minSpeed = math.min(minSpeed, v.Magnitude)
	end
	T.note(string.format("sprint 90 degree cut: slowest %.1f studs/s", minSpeed))
	T.check(minSpeed > 0.6 * Move.SprintSpeed, "turn keeps its speed")
end)

T.test("sprint floor: an able sprinter never drops below 8 studs/s, whatever the turns and reversals", function()
	local c = Drive.new(Vector3.new(10, 0, 30))
	local lowest = math.huge
	local engaged = false
	local plan = { F, R, B, L, F, B, R, B, F }
	run(c, 6, function(t, s)
		-- track the speed of a sprint that is able to sprint
		if s.sprintEngaged and s.mode == "Upright" then
			engaged = true
			lowest = math.min(lowest, s.velocity.Magnitude)
		end
		local index = 1 + math.floor(math.max(0, t - 1.2) / 0.35) % #plan
		return if t < 1.2 then F else plan[index], true
	end)
	T.check(engaged, "the sprint engaged")
	T.note(string.format("slowest sprinting speed: %.2f studs/s", lowest))
	T.check(lowest >= Move.MinSprintSpeed - 1e-6, "never below the floor: " .. lowest)
	-- Without shift the floor does not apply: releasing everything still rolls to a stop.
	local stop = Drive.new(LANE)
	run(stop, 4, function(t)
		return if t < 1 then F else N, t < 1
	end)
	T.check(stop:getState().velocity.Magnitude < 0.5, "walking robot still stops")
end)

T.test("falls: never happen unless the torso is tipped at least 45 degrees", function()
	local minimum = Tuning.Balance.MinFallTilt
	T.near(minimum, math.pi / 4, 1e-9, "setting is 45 degrees")
	T.check(Controller.minFallLean() * Tuning.Balance.TorsoPitchPerLean >= minimum - 1e-9, "fall lean is at least 45 degrees of tilt")

	local function check(label: string, c)
		local s = c:getState()
		T.check(s.counters.falls >= 1, label .. ": fell")
		T.check(
			(s.fall :: Controller.FallState).entryTilt >= minimum - 1e-6,
			label .. ": torso tilt at the fall " .. (s.fall :: any).entryTilt
		)
	end
	local trip = Drive.new()
	Drive.run(trip, 3, 60, function(_t, st)
		return if st.counters.trips > 0 then Vector3.new(0.7071, 0, 0.7071) else F, true
	end)
	check("trip and cut", trip)
	local ledge = Drive.new(
		Vector3.new(0, 0, 16),
		World.fromLayout({
			{ name = "Floor", kind = "floor", center = Vector3.new(0, -0.5, 10), size = Vector3.new(10, 1, 20) },
		})
	)
	Drive.run(ledge, 4, 60, function()
		return F, false
	end)
	check("ledge", ledge)

	-- A stumble with nothing arresting it keeps catching and recovering until the torso is 45 degrees over; it never
	-- drops the robot at a smaller tilt, however long it lasts.
	local c = Drive.new(LANE)
	Drive.run(c, 4, 60, function(t)
		return if t < 1.5 then F else Vector3.new(0.7071, 0, 0.7071), true
	end)
	local peak = 0
	local tilted = Drive.new(LANE)
	Drive.run(tilted, 4, 60, function(t, st)
		peak = math.max(peak, st.balance.tilt)
		if st.mode == "Fallen" then
			T.check(peak >= minimum - 0.1, "fell only after the torso reached about 45 degrees: " .. peak)
		end
		return if t < 1.5 then F else Vector3.new(0.7071, 0, 0.7071), true
	end)
end)

-- First step -----------------------------------------------------------------------------------------------

local function firstStepOf(direction: Vector3, sprint: boolean)
	local c = Drive.new(LANE)
	local liftAt = nil
	local swingFoot = nil
	local crossing = 0
	local planted = 0
	local slip = 0
	local previous = nil
	run(c, 1.2, function(t, s)
		local right = Footing.right(s.facing)
		crossing = math.max(crossing, -((s.feet[2].position - s.feet[1].position):Dot(right)))
		for index, foot in s.feet do
			if liftAt == nil and foot.state ~= "Planted" then
				liftAt = t
				swingFoot = index
			end
		end
		if previous then
			for index, foot in s.feet do
				if foot.state == "Planted" and previous[index] then
					slip = math.max(slip, (foot.position - previous[index]).Magnitude)
				end
			end
		end
		previous = {}
		for index, foot in s.feet do
			previous[index] = if foot.state == "Planted" then foot.position else nil
		end
		planted += 1
		return if t >= 0.1 then direction else N, sprint
	end)
	return c, liftAt, swingFoot, crossing, slip
end

T.test("first step: lifts almost immediately after intent, forward, sideways, diagonal, walk and sprint", function()
	local directions = {
		forward = F,
		back = B,
		right = R,
		left = L,
		diagonal = Vector3.new(0.7071, 0, -0.7071),
	}
	local worst = 0
	for name, direction in directions do
		for _, sprint in { false, true } do
			local _c, liftAt, _foot, crossing, slip = firstStepOf(direction, sprint)
			T.check(liftAt ~= nil, name .. ": a foot lifted")
			local delay = (liftAt :: number) - 0.1
			worst = math.max(worst, delay)
			T.check(delay <= 0.08, string.format("%s sprint=%s: first lift %.3fs after the input", name, tostring(sprint), delay))
			T.check(crossing < 0.1, name .. ": the feet never cross")
			T.check(slip < 1e-6, name .. ": planted feet do not slide")
		end
	end
	T.note(string.format("slowest first lift after intent: %.3fs", worst))
end)

T.test("first step: the swing foot follows the stance and direction", function()
	local _, _, sidewaysRight = firstStepOf(R, false)
	T.check(sidewaysRight == 2, "moving right leads with the right foot")
	local _, _, sidewaysLeft = firstStepOf(L, false)
	T.check(sidewaysLeft == 1, "moving left leads with the left foot")
	-- With one foot already ahead, a forward start swings the rear foot.
	local c = Drive.new(LANE)
	local s = c:getState()
	s.feet[1].position += Vector3.new(0, 0, -0.9) -- left foot ahead
	s.feet[1].target = s.feet[1].position
	run(c, 0.3, function(t)
		return if t >= 0.05 then F else N, false
	end)
	local s2 = c:getState()
	T.check(s2.lastStepped == 2, "the trailing right foot steps first")
	T.check(s2.feet[2].position.Z < s2.feet[1].position.Z + 1e-3 or s2.feet[2].state ~= "Planted", "and it goes ahead")
end)

T.test("first step: it is short, then the normal gait takes over", function()
	local c = Drive.new(LANE)
	local firstDuration = nil
	local laterDuration = nil
	local swings = 0
	local lastSteps = 0
	run(c, 2.5, function(_t, s)
		if s.counters.steps ~= lastSteps then
			lastSteps = s.counters.steps
			swings += 1
			for _, foot in s.feet do
				if foot.state == "Stepping" and foot.elapsed < 0.02 then
					if swings == 1 then
						firstDuration = foot.duration
					end
					laterDuration = foot.duration
				end
			end
		end
		return F, false
	end)
	T.near(firstDuration :: number, FootT.FirstStepTime, 1e-6, "short first swing")
	T.check(
		(laterDuration :: number) >= Footing.stepTime(Move.WalkSpeed) * (1 - FootT.AccelCadence) - 1e-6,
		"cruising swings are the normal length"
	)
	T.near(c:getState().velocity.Magnitude, Move.WalkSpeed, 1e-3, "reached walk speed")
end)

T.test("dynamic gait: braking steps are quicker and shorter than cruising steps", function()
	local c = Drive.new(LANE)
	-- swing durations relative to the base cadence for the speed at the time (1 = unhurried)
	local cruiseDurations, cruiseLead = {}, {}
	local brakeDurations, brakeLead = {}, {}
	local lastSteps = 0
	local releaseAt = 2.2
	run(c, 3.4, function(t, s)
		if s.counters.steps ~= lastSteps then
			lastSteps = s.counters.steps
			for index, foot in s.feet do
				if foot.state == "Stepping" and foot.elapsed < 0.02 then
					local hip = Footing.hipAnchor(s.position, s.facing, foot.sideSign)
					local lead = (foot.target - hip):Dot(F)
					if t > 1.6 and t < releaseAt then
						table.insert(cruiseDurations, foot.duration / Footing.stepTime(s.velocity.Magnitude))
						table.insert(cruiseLead, lead)
					elseif t >= releaseAt and s.velocity.Magnitude > 3 then
						table.insert(brakeDurations, foot.duration / Footing.stepTime(s.velocity.Magnitude))
						table.insert(brakeLead, lead)
					end
				end
				_ = index
			end
		end
		return if t < releaseAt then F else N, t < releaseAt
	end)
	T.check(#cruiseDurations >= 2 and #brakeDurations >= 1, "steps recorded in both phases")
	local function mean(values)
		local sum = 0
		for _, value in values do
			sum += value
		end
		return sum / #values
	end
	T.note(
		string.format(
			"cruise: swing x%.2f lead %.2f; braking: swing x%.2f lead %.2f",
			mean(cruiseDurations),
			mean(cruiseLead),
			mean(brakeDurations),
			mean(brakeLead)
		)
	)
	T.check(mean(brakeDurations) < mean(cruiseDurations) - 0.1, "braking swings are quicker than the speed alone gives")
	T.check(mean(brakeDurations) * Footing.stepTime(0) >= FootT.MinStepTime - 1e-6, "but never below the minimum")
	T.check(mean(brakeLead) < mean(cruiseLead) - 0.2, "and land closer to the body")
end)

T.test("direction change: the feet follow a sprint cut without crossing or stumbling at walk", function()
	local c = Drive.new(LANE)
	local crossing = 0
	run(c, 2.2, function(t, s)
		local right = Footing.right(s.facing)
		crossing = math.max(crossing, -((s.feet[2].position - s.feet[1].position):Dot(right)))
		return if t < 1 then F elseif t < 1.6 then R else F, false
	end)
	T.check(crossing < 0.1, "feet never cross: " .. crossing)
	T.check(c:getState().counters.stumbles == 0 and c:getState().counters.falls == 0, "a walking cut is held")
end)

T.test("crate: a first step right beside the crate lands feet clear and plants on top", function()
	local c = Drive.new(Vector3.new(0, 0, 3.4))
	local highest = -math.huge
	local trace = Drive.run(c, 3, 60, function()
		return F, false
	end)
	highest = trace.maxFootHeight
	T.near(highest, 1.0, 1e-6, "a foot planted on the crate top")
	T.check(c:getState().counters.trips == 0, "no trip")
	T.check(c:getState().counters.falls == 0, "no fall")
end)

-- Leg reach and foot slide ----------------------------------------------------------------------------------

local Legs = require(Shared.Legs)

-- Run a scenario and check every upright frame: each foot is within what its leg can span once the pelvis
-- has settled (so the view never has to drag it), and a planted foot keeps its position and its yaw exactly.
local function checkNoSlide(label: string, c, seconds: number, fn)
	local worstReach = 0
	local worstCrouch = 0
	local planted = {}
	local steps = math.floor(seconds / DT + 0.5)
	for index = 0, steps - 1 do
		local move, sprint, aim = fn(index * DT, c:getState())
		c:step({ move = move, sprint = sprint and true or false, aim = aim }, DT)
		local s = c:getState()
		if s.mode ~= "Upright" and s.mode ~= "Stumble" then
			planted = {}
			continue
		end
		local hips, soles = {}, {}
		for footIndex, foot in s.feet do
			local hip = Footing.hipAnchor(s.position, s.facing, foot.sideSign)
			hips[footIndex], soles[footIndex] = hip, foot.position
			worstReach = math.max(worstReach, Footing.planarDistance(hip, foot.position))
			local before = planted[footIndex]
			if foot.state == "Planted" then
				if before then
					T.check((foot.position - before.position).Magnitude < 1e-9, label .. ": planted foot slid")
					T.check((foot.facing - before.facing).Magnitude < 1e-9, label .. ": planted foot pivoted")
				end
				planted[footIndex] = { position = foot.position, facing = foot.facing }
			else
				planted[footIndex] = nil
			end
		end
		worstCrouch = math.max(worstCrouch, Legs.crouchFor(s.position.Y, hips, soles))
		T.check(worstReach <= Legs.horizontalReach(Tuning.Rig.MaxCrouch) + 1e-6, label .. ": a foot beyond what the leg can reach")
	end
	T.note(string.format("%s: furthest foot %.2f studs from its hip, deepest crouch %.2f", label, worstReach, worstCrouch))
	T.check(worstCrouch < Tuning.Rig.MaxCrouch - 1e-6, label .. ": the pelvis never runs out of drop")
end

T.test("legs: sprinting, walking and starting keep every foot within the leg's reach, with no slide", function()
	checkNoSlide("sprint", Drive.new(LANE), 2.2, function(_t)
		return F, true, F
	end)
	checkNoSlide("walk and stop", Drive.new(LANE), 3, function(t)
		return if t < 1.5 then F else N, false, F
	end)
	checkNoSlide("sideways start", Drive.new(Vector3.new(-30, 0, 36)), 2, function(_t)
		return R, false, F
	end)
end)

T.test("legs: turning on the spot steps the feet round instead of twisting them", function()
	local c = Drive.new(LANE)
	local before = c:getState().counters.steps
	checkNoSlide("turn on the spot", c, 1.6, function(t)
		local angle = math.min(t, 0.6) / 0.6 * math.pi * 0.9
		return N, false, Vector3.new(-math.sin(angle), 0, -math.cos(angle))
	end)
	T.check(c:getState().counters.steps - before >= 2, "the feet stepped to follow the turn")
	for _, foot in c:getState().feet do
		T.check(Footing.facingError(foot.facing, c:getState().facing) < 0.7, "and ended pointing roughly where the body does")
	end
end)

T.test("legs: cuts and a sprint-to-stop keep the feet attached", function()
	checkNoSlide("cuts", Drive.new(Vector3.new(0, 0, 36)), 3, function(t)
		local cuts = { F, Vector3.new(0.7071, 0, -0.7071), R, Vector3.new(0.7071, 0, 0.7071) }
		return cuts[1 + math.floor(t / 0.6) % 4], t > 0.5 and t < 2, nil
	end)
	checkNoSlide("sprint then stop", Drive.new(LANE), 3.2, function(t)
		return if t < 1.5 then F else N, true, F
	end)
end)
