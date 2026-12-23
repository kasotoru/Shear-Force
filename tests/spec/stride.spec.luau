-- Smooth procedural gait (movement follow-up, Phase 2). Ordinary footwork: prompt first steps, alternating
-- contacts, planted feet that stay put, swings that keep a stable landing, and hips that move smoothly through
-- starts, stops and cuts. Each probe prints what it measured.

local Controller = require(Shared.Controller)
local FixedStep = require(Shared.FixedStep)
local Footing = require(Shared.Footing)
local Tuning = require(Shared.Tuning)
local World = require(Shared.World)

local FootT = Tuning.Footing
local OPEN = World.fromLayout({
	{ name = "Floor", kind = "floor", center = Vector3.new(0, -0.5, 0), size = Vector3.new(600, 1, 600) },
})
local FORWARD = Vector3.new(0, 0, -1)
local NONE = Vector3.new(0, 0, 0)

local function dirAt(deg: number): Vector3
	local a = math.rad(deg)
	return Vector3.new(math.sin(a), 0, -math.cos(a))
end

export type Stats = {
	maxCrouch: number,
	maxCrouchDrop: number, -- fastest the pelvis dropped (studs/s)
	maxDip: number, -- most the pelvis dropped beyond the smooth rate in any tick (studs): a rescue dip
	slip: number, -- largest movement of a planted foot between ticks
	retargets: number, -- ordinary swings whose landing moved in flight
	maxRetarget: number, -- largest such move (studs)
	shortest: number, -- shortest ordinary swing (s)
	repeats: number, -- the same foot stepping twice in a row while moving
	steps: number,
	stumbles: number,
	falls: number,
	firstLift: number?, -- seconds from the first input to the first lift
}

-- Drive at 60 fps (120 Hz steps). fn(t, state) -> move, sprint, aim?
local function measure(world, spawn: Vector3, facing: Vector3, seconds: number, fn): (Stats, any)
	local c = Controller.new(world, spawn, facing)
	local fixed = FixedStep.new()
	local stats: Stats = {
		maxCrouch = 0,
		maxCrouchDrop = 0,
		maxDip = 0,
		slip = 0,
		retargets = 0,
		maxRetarget = 0,
		shortest = math.huge,
		repeats = 0,
		steps = 0,
		stumbles = 0,
		falls = 0,
		firstLift = nil,
	}
	local lastPlanted = {}
	local lastTarget = {}
	local lastState = {}
	local lastSide: string? = nil
	local previousCrouch = 0
	local inputAt: number? = nil
	for frame = 0, math.floor(seconds * 60 + 0.5) - 1 do
		local t = frame / 60
		local move, sprint, aim = fn(t, c:getState())
		if inputAt == nil and move.Magnitude > 1e-3 then
			inputAt = c:getState().time
		end
		fixed:advance(1 / 60, function(dt)
			c:step({ move = move, sprint = sprint, aim = aim or FORWARD }, dt)
			local s = c:getState()
			if s.mode ~= "Upright" then
				lastPlanted, lastTarget = {}, {}
				previousCrouch = s.crouch
				return
			end
			stats.maxCrouch = math.max(stats.maxCrouch, s.crouch)
			stats.maxCrouchDrop = math.max(stats.maxCrouchDrop, (s.crouch - previousCrouch) / dt)
			stats.maxDip = math.max(stats.maxDip, s.crouch - previousCrouch - Tuning.Rig.CrouchDropRate * dt)
			previousCrouch = s.crouch
			for index, foot in s.feet do
				if foot.state == "Planted" then
					local previous = lastPlanted[index]
					if previous then
						stats.slip = math.max(stats.slip, (foot.position - previous).Magnitude)
					end
					lastPlanted[index] = foot.position
					lastTarget[index] = nil
				else
					lastPlanted[index] = nil
					if lastState[index] == "Planted" then
						-- A new lift.
						stats.steps += 1
						if inputAt and stats.firstLift == nil then
							stats.firstLift = s.time - inputAt
						end
						if lastSide == foot.side and s.velocity.Magnitude > 2 then
							stats.repeats += 1
						end
						lastSide = foot.side
						if foot.state == "Stepping" then
							stats.shortest = math.min(stats.shortest, foot.duration)
						end
					elseif foot.state == "Stepping" and lastTarget[index] then
						local moved = Footing.planarDistance(foot.target, lastTarget[index])
						if moved > 1e-6 then
							stats.retargets += 1
							stats.maxRetarget = math.max(stats.maxRetarget, moved)
						end
						if foot.elapsed <= dt + 1e-9 then
							-- A swing re-based in flight (quick step): count its new length as a swing.
							stats.shortest = math.min(stats.shortest, foot.duration)
						end
					end
					lastTarget[index] = foot.target
				end
				lastState[index] = foot.state
			end
		end)
	end
	local s = c:getState()
	stats.stumbles = s.counters.stumbles
	stats.falls = s.counters.falls
	return stats, s
end

local function report(label: string, st: Stats)
	print(
		string.format(
			"%-22s crouch %.2f (drop %.1f/s, dip %.3f)  slip %.3f  retargets %d (max %.2f)  shortest swing %.3f  repeats %d  steps %d  stumbles %d%s",
			label,
			st.maxCrouch,
			st.maxCrouchDrop,
			st.maxDip,
			st.slip,
			st.retargets,
			st.maxRetarget,
			st.shortest,
			st.repeats,
			st.steps,
			st.stumbles,
			if st.firstLift then string.format("  first lift %.3f s", st.firstLift) else ""
		)
	)
end

-- Every failed check in a test is collected and printed, so one run shows the whole picture; `finish` fails the test
-- if any did.
local failures: { string } = {}
local function expect(condition: boolean, message: string)
	if not condition then
		table.insert(failures, message)
		print("  miss: " .. message)
	end
end
local function finish()
	local count = #failures
	local first = failures[1]
	failures = {}
	T.check(count == 0, string.format("%d checks failed, first: %s", count, first or ""))
end

-- Ordinary-gait limits every probe below must keep. Before this pass the hips dropped at up to 40 studs/s (the crouch
-- fell at once to whatever a leg needed) and reached 0.67 to 0.85 studs in cuts, sideways sprint starts and on the
-- crate; ordinary swings were cut to 0.05 s by the quick step.
local LIMITS = {
	crouch = 0.45, -- deepest crouch for starts, stops, strafes and straight running (studs)
	crouchCut = 0.6, -- hard cuts at every stride phase (the hips lower into the turn, smoothly)
	crouchEight = 0.5, -- a figure eight round the crate
	crouchCrate = 0.8, -- stepping up onto and down off the 1-stud crate
	-- The hips drop at the stance frame's smooth rate: no rescue dip. The guard that drops at once to keep a planted
	-- foot in reach may add at most this much in a tick (a landing a hair farther than planned); the old rescue dips
	-- were 0.1 to 0.3 studs a tick.
	dip = 0.02,
	slip = 1e-6,
	shortest = 0.1, -- no ordinary swing shorter than this
}

local function checkOrdinary(label: string, st: Stats, crouchLimit: number?)
	local limit = crouchLimit or LIMITS.crouch
	report(label, st)
	expect(st.stumbles == 0 and st.falls == 0, label .. ": no stumble or fall")
	expect(st.maxCrouch <= limit, string.format("%s: crouch %.2f <= %.2f", label, st.maxCrouch, limit))
	expect(st.maxDip <= LIMITS.dip, string.format("%s: rescue dip %.3f studs", label, st.maxDip))
	expect(st.slip <= LIMITS.slip, string.format("%s: planted feet stay put (%.4f)", label, st.slip))
	expect(st.shortest >= LIMITS.shortest, string.format("%s: shortest ordinary swing %.3f s", label, st.shortest))
	expect(st.repeats == 0, string.format("%s: feet alternate (%d repeats)", label, st.repeats))
end

local SPAWN = Vector3.new(0, 0, 200)

T.test("stride: starts and stops at a walk and a sprint are prompt, alternating and smooth", function()
	for _, sprint in { false, true } do
		for _, deg in { 0, 90, -90, 180, 45 } do
			local dir = dirAt(deg)
			local st = measure(OPEN, SPAWN, FORWARD, 3.5, function(t)
				return if t >= 0.5 and t < 2.2 then dir else NONE, sprint
			end)
			local label = string.format("%s start/stop %d", if sprint then "sprint" else "walk", deg)
			checkOrdinary(label, st)
			expect(st.firstLift ~= nil and (st.firstLift :: number) <= 0.06, label .. ": prompt first step")
		end
	end
	finish()
end)

T.test("stride: alternating cuts at every stride phase keep a stable, smooth gait", function()
	for _, sprint in { false, true } do
		for _, deg in { 90, -90, 135, -135 } do
			local worst: Stats? = nil
			for phase = 0, 5 do
				local cutAt = 1.5 + phase * 0.04
				local st = measure(OPEN, SPAWN, FORWARD, 3.2, function(t)
					local dir = if t < cutAt then FORWARD elseif t < cutAt + 0.6 then dirAt(deg) else dirAt(-deg)
					return dir, sprint, dir
				end)
				local label = string.format("%s cut %d phase %d", if sprint then "sprint" else "walk", deg, phase)
				expect(st.stumbles == 0 and st.falls == 0, label .. ": no stumble")
				if worst == nil or st.maxCrouch > (worst :: Stats).maxCrouch then
					worst = st
				end
				expect(st.slip <= LIMITS.slip, label .. ": planted feet stay put")
				expect(st.shortest >= LIMITS.shortest, string.format("%s: shortest ordinary swing %.3f s", label, st.shortest))
				expect(st.maxCrouch <= LIMITS.crouchCut, string.format("%s: crouch %.2f", label, st.maxCrouch))
				expect(st.maxDip <= LIMITS.dip, string.format("%s: rescue dip %.3f studs", label, st.maxDip))
				expect(st.repeats == 0, string.format("%s: feet alternate (%d repeats)", label, st.repeats))
			end
			report(string.format("%s cuts %d (worst)", if sprint then "sprint" else "walk", deg), worst :: Stats)
		end
	end
	finish()
end)

-- Pure pursuit around a figure eight: one loop round the crate (radius R about the origin), the other about a point
-- behind it, crossing between them. The camera (aim) follows the run.
local function figureEight(radius: number)
	local centers = { Vector3.new(0, 0, 0), Vector3.new(0, 0, 2 * radius) }
	local function point(u: number): Vector3
		-- u in [0, 2): loop 1 clockwise from the crossing, then loop 2 counter-clockwise.
		u = u % 2
		local loop = if u < 1 then 1 else 2
		local a = (u % 1) * 2 * math.pi
		local center = centers[loop]
		local sign = if loop == 1 then 1 else -1
		-- Both loops start at the crossing point (0, 0, radius).
		local start = if loop == 1 then 0 else math.pi
		local angle = start + sign * a
		return center + Vector3.new(math.sin(angle) * radius, 0, math.cos(angle) * radius)
	end
	local u = 0
	local perimeter = 2 * math.pi * radius
	return function(_t, s)
		-- Advance u to the path point nearest the body (searching ahead only), then aim a little further on.
		local best, bestDistance = u, math.huge
		for k = 0, 40 do
			local candidate = u + k * 0.005
			local d = Footing.planarDistance(point(candidate), s.position)
			if d < bestDistance then
				best, bestDistance = candidate, d
			end
		end
		u = best
		local ahead = point(u + 4 / perimeter)
		local dir = Vector3.new(ahead.X - s.position.X, 0, ahead.Z - s.position.Z)
		dir = if dir.Magnitude > 1e-3 then dir.Unit else FORWARD
		return dir, dir
	end,
		point(0)
end

T.test("stride: a figure eight round the crate at a walk and a sprint keeps feet planted and hips smooth", function()
	local world = World.fromLayout(Tuning.Arena.Boxes)
	for _, case in { { false, 6 }, { true, 8 } } do
		local sprint, radius = case[1], case[2]
		local steer, start = figureEight(radius)
		local st = measure(world, start, Vector3.new(1, 0, 0), 9, function(t, s)
			local dir, aim = steer(t, s)
			return dir, sprint, aim
		end)
		checkOrdinary(string.format("%s figure eight r=%d", if sprint then "sprint" else "walk", radius), st, LIMITS.crouchEight)
	end
	finish()
end)

T.test("stride: walking across the crate top plants on it and keeps the hips smooth", function()
	local world = World.fromLayout(Tuning.Arena.Boxes)
	local onTop = 0
	local st = measure(world, Vector3.new(0, 0, 8), FORWARD, 3, function()
		return FORWARD, false
	end)
	local c = Controller.new(world, Vector3.new(0, 0, 8), FORWARD)
	for _ = 1, 360 do
		c:step({ move = FORWARD, sprint = false, aim = FORWARD }, 1 / 120)
		for _, foot in c:getState().feet do
			if foot.state == "Planted" and math.abs(foot.position.Y - 1) < 1e-6 then
				onTop += 1
			end
		end
	end
	report("crate walk", st)
	expect(onTop > 0, "a foot planted on the crate top")
	expect(st.stumbles == 0 and st.falls == 0 and st.slip <= LIMITS.slip, "no stumble, planted feet stay put")
	expect(st.repeats == 0, "feet alternate over the crate")
	-- Stepping up and down is allowed a deeper bend than flat ground (the crate is a stud high), but no sudden dip.
	expect(st.maxCrouch <= LIMITS.crouchCrate, string.format("crate walk: crouch %.2f", st.maxCrouch))
	expect(st.maxDip <= LIMITS.dip, string.format("crate walk: rescue dip %.3f studs", st.maxDip))
	print(string.format("first-step swing %.2f s, shortest ordinary swing allowed %.2f s", FootT.FirstStepTime, FootT.MinStepTime))
	finish()
end)
