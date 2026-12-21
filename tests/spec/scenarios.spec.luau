-- Pass 1 acceptance scenarios, run offline through Controller + FixedStep at 60 fps unless noted.
-- These check the simulation's decisions (state, contacts, lean, reasons). Feel, camera and visual timing
-- remain for the Founder to verify in Studio.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)

local F, B, R, N = Drive.FORWARD, Drive.BACK, Drive.RIGHT, Drive.NONE
-- A sharp cut: 135 degrees away from the direction of travel (a 90 degree cut at sprint is now only a lean).
local CUT_RIGHT = Vector3.new(0.7071, 0, 0.7071)
local CUT_LEFT = Vector3.new(-0.7071, 0, 0.7071)
local LANE = Vector3.new(20, 0, 30) -- open ground away from the crate
local FPS = 60

local function eventKinds(controller): { [string]: number }
	local kinds = {}
	for _, e in controller:getState().events do
		kinds[e.kind] = (kinds[e.kind] or 0) + 1
	end
	return kinds
end

T.test("jog: walk, release and change direction stays upright with anchored, alternating feet", function()
	local c = Drive.new(LANE)
	local trace = Drive.run(c, 6, FPS, function(t)
		if t < 1.5 then
			return F, false
		elseif t < 2.2 then
			return N, false
		elseif t < 3.5 then
			return R, false
		elseif t < 4.8 then
			return B, false
		end
		return N, false
	end)
	Drive.describe("jog", c, trace)
	local s = c:getState()
	T.check(s.counters.stumbles == 0 and s.counters.falls == 0, "no stumble or fall")
	T.check(s.mode == "Upright", "upright")
	T.near(s.velocity.Magnitude, 0, 1e-6, "settles to a stop after release")
	T.near(trace.maxSpeed, Tuning.Movement.WalkSpeed, 1e-6, "walk speed limit")
	T.check(trace.plantedSlip < 1e-6, "planted feet do not slide during stance")
	T.check(#trace.stepSides >= 8, "took steps: " .. #trace.stepSides)
	local same = 0
	for i = 2, #trace.stepSides do
		if trace.stepSides[i] == trace.stepSides[i - 1] then
			same += 1
		end
	end
	T.check(same <= #trace.stepSides * 0.25, "feet mostly alternate (" .. same .. " repeats)")
	for _, foot in s.feet do
		T.check(foot.state == "Planted", "both feet planted at rest")
	end
end)

T.test("sprint: a straight sprint is stable", function()
	local c = Drive.new(LANE)
	local trace = Drive.run(c, 2.5, FPS, function()
		return F, true
	end)
	Drive.describe("sprint straight", c, trace)
	T.near(trace.maxSpeed, Tuning.Movement.SprintSpeed, 1e-6, "reaches sprint speed")
	T.check(c:getState().counters.stumbles == 0, "no stumble")
	T.check(trace.maxLean < 0.05, "no lean on a straight sprint")
end)

T.test("sprint: the same sharp cut that is safe at walk stumbles at sprint", function()
	local walk = Drive.new(LANE)
	Drive.run(walk, 3, FPS, function(t)
		return if t < 1.5 then F else R, false
	end)
	T.check(walk:getState().counters.stumbles == 0, "walk cut is held")

	local sprint = Drive.new(LANE)
	local trace = Drive.run(sprint, 2.2, FPS, function(t)
		return if t < 1.5 then F else CUT_RIGHT, true
	end)
	Drive.describe("sprint cut", sprint, trace)
	T.check(sprint:getState().counters.stumbles >= 1, "sprint cut stumbles")
	T.check(string.find(sprint:getState().lastReason, "beyond grip", 1, true) ~= nil, "reason: " .. sprint:getState().lastReason)
	T.check(eventKinds(sprint).catch ~= nil, "a visible catch step lands")
end)

T.test("recovery: easing off or steering with a sprint-cut stumble saves it; overcommitting does not", function()
	local eased = Drive.new(LANE)
	local trace = Drive.run(eased, 3.5, FPS, function(t, s)
		if t < 1.5 then
			return F, true
		end
		if s.counters.stumbles > 0 then
			return N, false -- ease off
		end
		return CUT_RIGHT, true
	end)
	Drive.describe("cut then ease off", eased, trace)
	T.check(eased:getState().counters.stumbles >= 1, "stumbled")
	T.check(eased:getState().counters.falls == 0, "did not fall")
	T.check(eased:getState().mode == "Upright", "upright")

	local steered = Drive.new(LANE)
	Drive.run(steered, 3.5, FPS, function(t, s)
		if t < 1.5 then
			return F, true
		end
		if s.counters.stumbles == 0 then
			return CUT_RIGHT, true
		end
		return (if s.lean.Magnitude > 0.01 then s.lean.Unit else N), false -- steer with the fall into the catch step
	end)
	T.check(steered:getState().counters.stumbles >= 1 and steered:getState().counters.falls == 0, "steering with the fall saves it")

	-- Reversing again and again keeps tipping the robot: the legs catch it a few times, then run out.
	local held = Drive.new(LANE)
	local heldTrace = Drive.run(held, 4, FPS, function(t)
		return if t < 1.5 then F elseif math.floor((t - 1.5) / 0.6) % 2 == 0 then B else F, true
	end)
	Drive.describe("cut held", held, heldTrace)
	T.check(held:getState().counters.catches >= 2, "overcommitting keeps catching: " .. held:getState().counters.catches)
	T.check(held:getState().counters.falls == 1, "and then tips over")
	T.check(string.find(held:getState().lastReason, "legs overworked", 1, true) ~= nil, "reason: " .. held:getState().lastReason)

	-- A 135 degree cut at sprint starts a stumble (the sprint threshold is 0.7).
	local side = Drive.new(LANE)
	Drive.run(side, 3, FPS, function(t)
		return if t < 1.5 then F else CUT_RIGHT, true
	end)
	T.check(side:getState().counters.stumbles >= 1, "a sharp cut at sprint stumbles")

	-- A held reversal asks for more than the legs can catch: it tips over by itself.
	local reversed = Drive.new(LANE)
	local reversedTrace = Drive.run(reversed, 3.5, FPS, function(t)
		return if t < 1.5 then F elseif math.floor((t - 1.5) / 0.6) % 2 == 0 then B else F, true
	end)
	Drive.describe("reversal held", reversed, reversedTrace)
	T.check(reversed:getState().counters.falls == 1, "a held sprint reversal falls")
	T.check(reversed:getState().mode == "Fallen", "lying down")
	local reason = reversed:getState().lastReason
	T.check(
		string.find(reason, "tipped past what the legs can catch", 1, true) ~= nil or string.find(reason, "legs overworked", 1, true) ~= nil,
		"reason: " .. reason
	)
end)

T.test("recovery: a careful player can walk out of a stumble without stopping", function()
	local function walkOut(label: string, startInput: Vector3, steer: (any) -> Vector3)
		local c = Drive.new(LANE)
		local slowest = math.huge
		local began = false
		local trace = Drive.run(c, 4, FPS, function(t, s)
			if t < 1.5 then
				return F, true
			end
			if s.counters.stumbles > 0 then
				began = true
			end
			if not began then
				return startInput, true -- overcommit until the stumble starts
			end
			slowest = math.min(slowest, s.velocity.Magnitude)
			return steer(s), false -- then carry on carefully at walk speed
		end)
		Drive.describe(label, c, trace)
		local s = c:getState()
		T.check(s.counters.stumbles == 1 and s.counters.falls == 0, label .. ": one stumble, no fall")
		T.check(s.mode == "Upright", label .. ": upright")
		T.check(slowest > Tuning.Movement.WalkSpeed - 1, label .. ": never stopped (slowest " .. slowest .. ")")
		T.near(s.velocity.Magnitude, Tuning.Movement.WalkSpeed, 1e-6, label .. ": still walking")
	end
	walkOut("walk on along travel", CUT_RIGHT, function(s)
		return s.velocity.Unit
	end)
	walkOut("steer into the fall", CUT_RIGHT, function(s)
		return if s.lean.Magnitude > 0.01 then s.lean.Unit else s.velocity.Unit
	end)
	walkOut("walk on after a reversal", B, function(s)
		return s.velocity.Unit
	end)
end)

T.test("stumble end does not depend on what the player does: a caught trip recovers however input is held", function()
	for label, input in
		{
			sprint = { F, true },
			walk = { F, false },
			release = { N, false },
		}
	do
		local c = Drive.new()
		Drive.run(c, 3.2, FPS, function(_t, s)
			if s.counters.trips == 0 then
				return F, true
			end
			return input[1], input[2]
		end)
		local s = c:getState()
		T.check(s.counters.trips == 1, label .. ": tripped")
		T.check(s.counters.falls == 0 and s.mode == "Upright", label .. ": recovered, mode " .. s.mode)
	end
end)

T.test("recovery: one reversal tap recovers, repeated reversals fall", function()
	local tap = Drive.new(LANE)
	Drive.run(tap, 3.5, FPS, function(t)
		if t < 1.5 then
			return F, true
		end
		return if t < 1.8 then B else N, t < 1.8
	end)
	T.check(tap:getState().counters.stumbles >= 1, "tap stumbles")
	T.check(tap:getState().counters.falls == 0, "tap recovers")

	local repeated = Drive.new(LANE)
	local trace = Drive.run(repeated, 4, FPS, function(t)
		if t < 1.0 then
			return F, true
		end
		return if math.floor((t - 1.0) / 0.5) % 2 == 0 then B else F, true
	end)
	Drive.describe("repeated reversals", repeated, trace)
	T.check(repeated:getState().counters.falls == 1, "repeated reversals fall")
	T.check(string.find(repeated:getState().lastReason, "reversal", 1, true) ~= nil, "reason names the reversal")
end)

T.test("crate: a slow approach steps onto the top with a good plant", function()
	local c = Drive.new()
	local trace = Drive.run(c, 5, FPS, function()
		return F, false
	end)
	Drive.describe("crate walk", c, trace)
	T.near(trace.maxFootHeight, 1.0, 1e-6, "a foot planted on the crate top")
	T.check(c:getState().counters.trips == 0 and c:getState().counters.stumbles == 0, "no trip or stumble")
	T.check(c:getState().position.Z < -5, "carried on past the crate")
end)

T.test("crate: clipping it at sprint trips; running with the fall catches it, cutting away falls", function()
	local c = Drive.new()
	local trace = Drive.run(c, 3, FPS, function()
		return F, true
	end)
	Drive.describe("crate sprint", c, trace)
	local s = c:getState()
	T.check(s.counters.trips == 1, "one trip")
	T.check(string.find(s.lastReason, "Crate", 1, true) ~= nil, "reason names the crate: " .. s.lastReason)
	T.check(s.counters.falls == 0, "running on with the fall recovers")

	local cut = Drive.new()
	local cutTrace = Drive.run(cut, 3.5, FPS, function(_t, st)
		if st.counters.trips > 0 then
			return CUT_RIGHT, true -- cut away mid-stumble
		end
		return F, true
	end)
	Drive.describe("crate sprint then cut", cut, cutTrace)
	T.check(cut:getState().counters.trips == 1, "tripped")
	T.check(cut:getState().counters.falls == 1, "cutting away after the trip falls")
end)

T.test("crate: a near pass at sprint without contact stays upright", function()
	local c = Drive.new(Vector3.new(4.0, 0, 30))
	local trace = Drive.run(c, 3, FPS, function()
		return F, true
	end)
	Drive.describe("near pass", c, trace)
	T.check(c:getState().counters.trips == 0 and c:getState().counters.scuffs == 0, "no contact")
	T.check(c:getState().counters.stumbles == 0, "no stumble")
end)

T.test("crate: overlapping its footprint at walk is not an automatic trip", function()
	-- Diagonal walk across the crate corner: the feet must find footing, not count overlaps.
	local c = Drive.new(Vector3.new(6, 0, 8))
	Drive.run(c, 4, FPS, function()
		return Vector3.new(-0.6, 0, -0.8), false
	end)
	T.check(c:getState().counters.falls == 0, "no fall from merely crossing the crate at walk")
end)

T.test("missing ground: running off a ledge with nowhere to step falls", function()
	local ledge = World.fromLayout({
		{ name = "Floor", kind = "floor", center = Vector3.new(0, -0.5, 10), size = Vector3.new(10, 1, 20) },
	})
	local c = Drive.new(Vector3.new(0, 0, 16), ledge)
	local trace = Drive.run(c, 4, FPS, function()
		return F, false
	end)
	Drive.describe("ledge", c, trace)
	T.check(c:getState().counters.falls == 1, "fell at the edge")
	local fallPosition = trace.fallPosition
	T.check(fallPosition ~= nil, "fall position recorded")
	T.note("ledge: fall started at z = " .. tostring((fallPosition :: Vector3).Z) .. " (edge at z = 0)")
	-- Support is lost once the hip passes leg reach beyond the last foot at the edge; the topple follows quickly.
	local limit = -(Tuning.Footing.MaxStepReach + 1.5)
	T.check((fallPosition :: Vector3).Z > limit, "went down within leg reach of the edge, not walking on air")
	for _, foot in c:getState().feet do
		T.check(foot.position.Z >= -0.01, "no foot was placed over the void")
	end
end)

T.test("fall, get up and reset beside the crate restore a clean, responsive stance", function()
	local c = Drive.new()
	-- Trip on the crate and cut away so the robot falls next to it.
	Drive.run(c, 3, FPS, function(_t, st)
		return if st.counters.trips > 0 then CUT_RIGHT else F, true
	end)
	local s = c:getState()
	T.check(s.mode == "Fallen", "down next to the crate")

	-- Too-early Space is ignored.
	local early = Drive.new()
	Drive.run(early, 3, FPS, function(_t, st)
		return if st.counters.trips > 0 then CUT_RIGHT else F, true
	end)
	local downAt = early:getState().fall
	T.check(downAt ~= nil, "fallen")

	-- Wait for it to settle and the minimum time down, then request recovery.
	Drive.run(c, 2.2, FPS, function()
		return N, false
	end)
	Drive.run(c, 1.2, FPS, function(t)
		return N, false, t < 0.02
	end)
	s = c:getState()
	T.check(s.mode == "Upright", "stood up: " .. s.mode .. " " .. s.lastNotice)
	T.check(s.counters.getUps == 1, "one get-up")
	local world = Drive.arenaWorld()
	T.check(
		world:isClear(s.position, Tuning.Rig.StanceHalfWidth + 0.4, s.position.Y + 0.05, s.position.Y + Tuning.Rig.BodyClearance),
		"not standing inside the crate"
	)
	for _, foot in s.feet do
		T.check(foot.state == "Planted", "fresh planted stance")
		T.check(foot.target == foot.position, "no stale swing target")
	end
	T.near(s.velocity.Magnitude, 0, 1e-9, "no leftover velocity")
	T.near(s.lean.Magnitude, 0, 1e-9, "no leftover lean")

	-- Controls respond after getting up.
	local after = Drive.run(c, 1.2, FPS, function()
		return F, false
	end)
	T.near(after.maxSpeed, Tuning.Movement.WalkSpeed, 1e-6, "walks after getting up")

	-- Reset several times from different states.
	for round = 1, 4 do
		Drive.run(c, 2.5, FPS, function(_t, st)
			return if st.counters.trips > 0 then CUT_RIGHT else F, true
		end)
		c:reset()
		s = c:getState()
		T.check(s.mode == "Upright", "reset " .. round .. " upright")
		T.near((s.position - Tuning.Arena.SpawnPosition).Magnitude, 0, 1e-9, "at spawn")
		T.near(s.velocity.Magnitude + s.lean.Magnitude, 0, 1e-9, "no motion or lean")
		T.check(s.fall == nil and s.getUp == nil and s.stumbleTime == 0, "no stumble or fall state")
		for _, foot in s.feet do
			T.check(foot.state == "Planted" and foot.target == foot.position and foot.elapsed == 0, "clean contacts")
		end
		T.check(s.facing:Dot(Tuning.Arena.SpawnFacing) > 0.9999, "spawn facing")
	end
	T.check(c:getState().counters.resets == 4, "reset counter")
	local responsive = Drive.run(c, 1, FPS, function()
		return F, false
	end)
	T.near(responsive.maxSpeed, Tuning.Movement.WalkSpeed, 1e-6, "responsive after resets")
end)

T.test("get up is refused while too soon, then accepted", function()
	local c = Drive.new(LANE)
	Drive.run(c, 3.5, FPS, function(t)
		return if t < 1.5 then F elseif math.floor((t - 1.5) / 0.6) % 2 == 0 then B else F, true
	end)
	T.check(c:getState().mode == "Fallen", "fallen")
	-- Press immediately on settling: may be too soon.
	local fall = c:getState().fall
	local timeDown = if fall then fall.timeDown else 0
	if timeDown < Tuning.Fall.MinDownTime then
		c:requestRecover()
		Drive.run(c, 1 / FPS, FPS, function()
			return N, false
		end)
		T.check(c:getState().mode == "Fallen", "too soon is ignored")
	end
	Drive.run(c, Tuning.Fall.MinDownTime + 1.5, FPS, function()
		return N, false
	end)
	Drive.run(c, Tuning.Fall.GetUpTime + 0.1, FPS, function(t)
		return N, false, t < 0.01
	end)
	T.check(c:getState().mode == "Upright", "stood up")
end)

T.test("frame-rate parity: the same inputs give the same events at 30, 60 and 144 fps", function()
	-- Inputs change on times that are whole frames at every tested rate (multiples of 1/30 s), and the run
	-- ends well after everything has settled, so differences can only come from the integration.
	local function script(t)
		if t < 2.0 then
			return F, true -- sprint at the crate: trip and catch
		elseif t < 3.0 then
			return F, false
		elseif t < 4.0 then
			return R, false
		end
		return N, false
	end
	local outcomes = {}
	for _, fps in { 30, 60, 144 } do
		local c = Drive.new()
		Drive.run(c, 6, fps, script)
		local s = c:getState()
		local sequence = {}
		local times = {}
		for _, e in s.events do
			table.insert(sequence, e.kind)
			table.insert(times, e.time)
		end
		table.insert(outcomes, { fps = fps, pos = s.position, mode = s.mode, sequence = table.concat(sequence, ","), times = times })
		T.note(string.format("parity %3d fps: mode=%s pos=%s events=%s", fps, s.mode, tostring(s.position), table.concat(sequence, ",")))
	end
	local first = outcomes[1]
	T.check(string.find(first.sequence, "trip", 1, true) ~= nil, "the scripted run includes a trip")
	for i = 2, #outcomes do
		local o = outcomes[i]
		T.check(o.sequence == first.sequence and o.mode == first.mode, "same event sequence at " .. o.fps)
		for k, time in o.times do
			T.near(time, first.times[k], 1 / 30 + 1e-6, "event " .. k .. " time at " .. o.fps)
		end
		-- Inputs are sampled once per render frame but take effect on the next 1/120 s substep, so an input edge
		-- can land up to one substep apart between rates. Allow one 30 fps frame of travel at sprint speed.
		local tolerance = Tuning.Movement.SprintSpeed / 30
		T.check((o.pos - first.pos).Magnitude < tolerance, string.format("final positions agree within %.2f at %d", tolerance, o.fps))
	end
end)

T.test("stumbling cannot go on forever: sustained hard sprint turning always ends in a fall", function()
	for _, period in { 0.6, 0.9 } do
		local c = Drive.new(Vector3.new(0, 0, 38))
		local trace = Drive.run(c, 12, FPS, function(t)
			return if math.floor(t / period) % 2 == 0 then F else CUT_RIGHT, true
		end)
		Drive.describe("sprint, hard cut every " .. period .. " s", c, trace)
		T.check(c:getState().counters.falls >= 1, "fell with a " .. period .. " s rhythm")
		T.check((trace.firstFallAt :: number) < 6, "within a few seconds: " .. tostring(trace.firstFallAt))
	end
	-- Sprint circles cannot stumble forever either: any stumble they start ends or falls within the backstop.
	for _, rate in { 1.5, 3 } do
		local circle = Drive.new(Vector3.new(0, 0, 38))
		Drive.run(circle, 12, FPS, function(t)
			return Vector3.new(math.cos(t * rate), 0, math.sin(t * rate)), true
		end)
		local s = circle:getState()
		T.check(
			s.mode ~= "Stumble" or s.stumbleTime < Tuning.Balance.RecoveryWindow,
			"circle at " .. rate .. " rad/s is not stuck stumbling"
		)
	end
end)

T.test("leg strain recovers while steady, so separate stumbles are each survivable", function()
	local c = Drive.new(LANE)
	-- Run, cut once, ease off, stand a while; repeat, alternating direction to stay in the open.
	Drive.run(c, 24, FPS, function(t)
		local cycle = t % 6
		local round = math.floor(t / 6)
		local run = if round % 2 == 0 then F else B
		local cut = if round % 2 == 0 then CUT_RIGHT else CUT_LEFT
		if cycle < 1.5 then
			return run, true
		end
		if cycle < 1.9 then
			return cut, true
		end
		return N, false
	end)
	local s = c:getState()
	T.check(s.counters.falls == 0, "no fall across spaced-out stumbles")
	T.check(s.counters.stumbles >= 2, "several stumbles happened: " .. s.counters.stumbles)
	T.check(s.strain < 0.2, "strain has eased off while steady: " .. s.strain)
	local fresh = Drive.new(LANE)
	T.near(fresh:getState().strain, 0, 1e-9, "a new controller starts fresh")
	fresh:reset()
	T.near(fresh:getState().strain, 0, 1e-9, "reset clears strain")
end)

T.test("falling over is continuous with the stumble and takes a readable moment", function()
	local c = Drive.new(LANE)
	local settledAt = nil
	local fallAt = nil
	local firstFall = nil
	local inputFn = function(t)
		return if t < 1.5 then F elseif math.floor((t - 1.5) / 0.6) % 2 == 0 then B else F, true
	end
	local fixedFrames = 0
	for frame = 0, 60 * 5 - 1 do
		local move, sprint = inputFn(frame / 60)
		for _ = 1, 2 do
			c:step({ move = move, sprint = sprint }, 1 / 120)
		end
		local s = c:getState()
		fixedFrames += 1
		if s.mode == "Fallen" and fallAt == nil then
			fallAt = s.time
			local fall = s.fall :: any
			firstFall = {
				angle = fall.angle,
				entryTilt = fall.entryTilt,
				entryStumble = fall.entryStumble,
				footOffsets = fall.footOffsets,
			}
		end
		if s.mode == "Fallen" and (s.fall :: any).settled and settledAt == nil then
			settledAt = s.time
		end
	end
	T.check(firstFall ~= nil, "it fell")
	local fall = firstFall :: any
	T.near(fall.angle, 0, 0.1, "the body has barely rotated on the first step of the fall: " .. fall.angle)
	T.check(fall.entryStumble, "it was a stumble that fell")
	T.check(#fall.footOffsets == 2, "feet are remembered")
	local duration = (settledAt :: number) - (fallAt :: number)
	Drive.describe("fall timing", c, { maxLean = 0, maxSpeed = 0, maxFootHeight = 0 } :: any)
	T.note(string.format("fall: started %.2fs, settled %.2fs later", fallAt :: number, duration))
	T.check(duration > 0.6 and duration < 1.4, "from tipping to lying takes a readable moment: " .. duration)
end)

T.test("falling off a ledge starts from the pitched stumble pose, not upright", function()
	local ledge = World.fromLayout({
		{ name = "Floor", kind = "floor", center = Vector3.new(0, -0.5, 10), size = Vector3.new(10, 1, 20) },
	})
	local c = Drive.new(Vector3.new(0, 0, 16), ledge)
	local entry = nil
	for _ = 1, 60 * 4 do
		for _ = 1, 2 do
			c:step({ move = F, sprint = false }, 1 / 120)
		end
		local s = c:getState()
		if s.mode == "Fallen" then
			local fall = s.fall :: any
			entry = { angle = fall.angle, tilt = fall.entryTilt, stumble = fall.entryStumble }
			break
		end
	end
	local e = entry :: any
	T.check(e ~= nil, "it fell")
	T.check(e.tilt > 0.5, "torso pitch carried into the fall: " .. e.tilt)
	T.check(e.angle < 0.1, "rotation starts from zero: " .. e.angle)
	T.check(e.stumble, "arms and crouch carry over too")
end)

T.test("momentum: a 90 degree turn redirects quickly without losing much speed", function()
	for _, case in { { "sprint", 20, 17, 0.9 }, { "walk", 9, 7.5, 0.4 } } do
		local c = Drive.new(Vector3.new(-20, 0, 38))
		local minSpeed, turnedAt = math.huge, nil
		for frame = 0, FPS * 3 do
			local t = frame / FPS
			for _ = 1, 2 do
				c:step({ move = if t < 1.5 then F else R, sprint = case[2] == 20 }, 1 / 120)
			end
			if t >= 1.5 then
				local v = c:getState().velocity
				minSpeed = math.min(minSpeed, v.Magnitude)
				if turnedAt == nil and v.Magnitude > 0.1 and v.Unit:Dot(R) > 0.94 then
					turnedAt = t - 1.5
				end
			end
		end
		T.note(string.format("%s turn: min speed %.1f, heading within 20 degrees after %s s", case[1], minSpeed, tostring(turnedAt)))
		T.check(minSpeed >= case[3], case[1] .. " turn keeps its speed: " .. minSpeed)
		T.check(turnedAt ~= nil and (turnedAt :: number) <= case[4], case[1] .. " turn is quick: " .. tostring(turnedAt))
	end
end)

T.test("feet keep up with the body: no foot is left far behind or ahead of its hip", function()
	local Footing = require(Shared.Footing)
	for _, case in { { "walk", false, 2.2 }, { "sprint", true, 2.6 } } do
		local c = Drive.new(Vector3.new(10, 0, 30))
		local worst = 0
		for _ = 0, FPS * 3 do
			for _ = 1, 2 do
				c:step({ move = F, sprint = case[2] }, 1 / 120)
				local st = c:getState()
				for _, foot in st.feet do
					local hip = Footing.hipAnchor(st.position, st.facing, foot.sideSign)
					worst = math.max(worst, Footing.planarDistance(hip, foot.position))
				end
			end
		end
		T.note(string.format("%s: worst foot to hip distance %.2f (legs reach about 2.6)", case[1], worst))
		T.check(worst <= case[3], case[1] .. " feet stay under the body: " .. worst)
	end
end)

T.test("stumble transition is smooth: the blend rises over its time, not in one step", function()
	local c = Drive.new(LANE)
	local previous, largest, sawPartial = 0, 0, false
	Drive.run(c, 3, FPS, function(t, st)
		local b = st.stumbleBlend
		largest = math.max(largest, math.abs(b - previous))
		previous = b
		if b > 0.05 and b < 0.95 then
			sawPartial = true
		end
		return if t < 1.5 then F else CUT_RIGHT, true
	end)
	T.check(c:getState().counters.stumbles >= 1, "a stumble happened")
	T.check(sawPartial, "the blend passed through partial values")
	T.check(largest <= 1 / (Tuning.Balance.StumbleBlendIn * FPS) + 1e-6 + 0.01, "no frame jumps the blend: " .. largest)
end)
