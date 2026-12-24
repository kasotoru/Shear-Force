-- Readable stumbles (movement follow-up, Phase 3). Ordinary movement never stumbles; a stumble starts only from a
-- physical event that disrupts support (a swing foot clipped at speed, a hard body collision, no usable ground),
-- answers it with a recovery step, and falls only when no step can land. F3 shows the event and how the catch went
-- (state.disruption, state.balance.catchOutcome). Each probe prints what it measured.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)

local F, N = Drive.FORWARD, Drive.NONE
local FPS = 60
local Balance = Tuning.Balance

local function arenaWith(extra: { any }): World.World
	local boxes = table.clone(Tuning.Arena.Boxes)
	for _, box in extra do
		table.insert(boxes, box)
	end
	return World.fromLayout(boxes)
end

local function eventsOf(s, kind: string): { string }
	local out = {}
	for _, e in s.events do
		if e.kind == kind then
			table.insert(out, e.detail)
		end
	end
	return out
end

-- Every failed check in a test is collected and printed, so one run shows the whole picture.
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
	table.clear(failures)
	T.check(count == 0, string.format("%d checks failed, first: %s", count, first or ""))
end

T.test("events: ordinary movement on clear floor raises no event and never stumbles", function()
	-- A walk and a sprint each: cuts both ways, a reversal, a camera flick, a stop, a sideways restart.
	local open = World.fromLayout({ Tuning.Arena.Boxes[1] })
	for _, sprint in { false, true } do
		local c = Drive.new(Vector3.new(0, 0, 0), open)
		local script = {
			{ 0.0, F },
			{ 1.0, Drive.RIGHT },
			{ 1.6, Drive.LEFT },
			{ 2.4, Drive.BACK },
			{ 3.2, F },
			{ 4.0, N },
			{ 4.8, Drive.RIGHT },
			{ 5.6, N },
		}
		Drive.run(c, 6.5, FPS, function(t)
			local move = N
			for _, entry in script do
				if t >= entry[1] then
					move = entry[2]
				end
			end
			return move, sprint
		end)
		local s = c:getState()
		local label = if sprint then "sprint" else "walk"
		print(
			string.format(
				"%s drill: stumbles %d, event %s",
				label,
				s.counters.stumbles,
				if s.disruption then s.disruption.detail else "none"
			)
		)
		expect(s.counters.stumbles == 0 and s.counters.falls == 0, label .. ": no stumble or fall")
		expect(s.disruption == nil, label .. ": no disrupting event")
	end
	finish()
end)

T.test("events: near passes beside the crate are normal running", function()
	for _, sprint in { false, true } do
		for _, x in { 4.0, -4.0 } do
			local c = Drive.new(Vector3.new(x, 0, 30))
			Drive.run(c, 2.2, FPS, function()
				return F, sprint
			end)
			local s = c:getState()
			local label = string.format("%s near pass x=%.0f", if sprint then "sprint" else "walk", x)
			print(string.format("%-22s trips %d scuffs %d stumbles %d", label, s.counters.trips, s.counters.scuffs, s.counters.stumbles))
			expect(s.counters.trips == 0 and s.counters.scuffs == 0, label .. ": no contact")
			expect(s.counters.stumbles == 0, label .. ": no stumble")
		end
	end
	finish()
end)

T.test("events: a light scuff reacts briefly without a stumble", function()
	-- Walking into the crate face catches a swing foot below trip speed.
	for _, x in { 0, 1.5, 3.0 } do
		local c = Drive.new(Vector3.new(x, 0, 30))
		Drive.run(c, 3, FPS, function()
			return F, false
		end)
		local s = c:getState()
		local label = string.format("walk into crate x=%.1f", x)
		print(string.format("%-22s scuffs %d trips %d stumbles %d", label, s.counters.scuffs, s.counters.trips, s.counters.stumbles))
		expect(s.counters.scuffs >= 1, label .. ": the foot bumped the crate")
		expect(s.counters.trips == 0 and s.counters.stumbles == 0, label .. ": no stumble from a scuff")
	end
	finish()
end)

T.test("events: a sprint clip of the crate stumbles, lands a recovery step and carries on at speed", function()
	local runs, recovered, shortest, longest, slowest = 0, 0, math.huge, 0, math.huge
	for _, x in { 0, 1, 2, 3 } do
		for k = 0, 11 do
			local z = 30 + k * 0.25 -- every phase of the stride at the crate face
			local c = Drive.new(Vector3.new(x, 0, z))
			local stumbleTime = 0
			local minSpeed = math.huge
			Drive.run(c, 2.4, FPS, function(_t, s)
				if s.mode == "Stumble" then
					stumbleTime = math.max(stumbleTime, s.stumbleTime)
					minSpeed = math.min(minSpeed, s.velocity.Magnitude)
				end
				return F, true
			end)
			local s = c:getState()
			runs += 1
			local label = string.format("clip x=%d z=%.2f", x, z)
			local trips = eventsOf(s, "trip")
			if #trips == 0 then
				continue -- the stride stepped over the face this time
			end
			expect(s.counters.stumbles >= 1, label .. ": a clip always stumbles")
			expect(string.find(trips[1], "Crate", 1, true) ~= nil, label .. ": the event names the crate: " .. trips[1])
			expect(s.counters.falls == 0 and s.mode == "Upright", label .. ": recovered: " .. s.lastReason)
			expect(s.counters.catches >= 1, label .. ": with a recovery step")
			expect(string.sub(s.balance.catchOutcome, 1, 6) == "landed", label .. ": F3 says the catch landed: " .. s.balance.catchOutcome)
			-- No automatic catch brake: the held sprint carries on.
			expect(minSpeed >= 0.9 * Tuning.Movement.SprintSpeed, string.format("%s: kept speed (%.1f)", label, minSpeed))
			if s.counters.falls == 0 then
				recovered += 1
				shortest = math.min(shortest, stumbleTime)
				longest = math.max(longest, stumbleTime)
				slowest = math.min(slowest, minSpeed)
			end
		end
	end
	print(
		string.format(
			"sprint clips: %d runs, %d recovered, stumble %.2f to %.2f s, slowest %.1f studs/s",
			runs,
			recovered,
			shortest,
			longest,
			slowest
		)
	)
	-- Sampled once a frame, so up to a frame short of what the controller held.
	expect(shortest >= Balance.StumbleMinTime - 1 / FPS, string.format("every stumble lasts long enough to read (%.2f s)", shortest))
	finish()
end)

T.test("events: a hard body collision stumbles and is named; a soft one does not", function()
	-- Sprint straight into the north wall (well past the crate).
	local c = Drive.new(Vector3.new(10, 0, -20))
	Drive.run(c, 2.5, FPS, function()
		return F, true
	end)
	local s = c:getState()
	local hits = eventsOf(s, "collision")
	print("sprint into wall: " .. (hits[1] or "no collision") .. "; " .. s.balance.catchOutcome)
	expect(#hits >= 1 and string.find(hits[1], "WallNorth", 1, true) ~= nil, "the collision names the wall")
	expect(s.counters.stumbles == 1, "a hard collision stumbles")
	expect(s.counters.falls == 0 and s.mode == "Upright", "and recovers against an open floor: " .. s.lastReason)

	local w = Drive.new(Vector3.new(10, 0, -30))
	Drive.run(w, 2.5, FPS, function()
		return F, false
	end)
	local ws = w:getState()
	print(string.format("walk into wall: stumbles %d, events %d", ws.counters.stumbles, #eventsOf(ws, "collision")))
	expect(ws.counters.stumbles == 0, "walking into a wall does not stumble")
	finish()
end)

T.test("events: no reachable ground carries the stumble into the fall, and F3 says why", function()
	-- A raised platform in the arena: two 1-stud steps up to a 3-stud top whose far edge drops deeper than a step.
	local platform = arenaWith({
		{ name = "TestStep1", kind = "crate", center = Vector3.new(20, 0.5, 8), size = Vector3.new(6, 1, 3) },
		{ name = "TestStep2", kind = "crate", center = Vector3.new(20, 1, 5), size = Vector3.new(6, 2, 3) },
		{ name = "TestLedge", kind = "crate", center = Vector3.new(20, 1.5, -1), size = Vector3.new(6, 3, 9) },
	})
	for k = 0, 5 do
		local c = Drive.new(Vector3.new(20, 0, 16 + k * 0.3), platform)
		local trace = Drive.run(c, 4, FPS, function()
			return F, false
		end)
		local s = c:getState()
		local label = string.format("walk off the platform %d", k)
		if k == 0 then
			print(label .. ": " .. s.lastReason .. " | F3 outcome: " .. s.balance.catchOutcome)
		end
		expect(trace.maxFootHeight >= 3 - 1e-6, label .. ": walked up onto the top")
		expect(s.counters.falls == 1, label .. ": fell at the edge")
		expect(string.find(s.lastReason, "no reachable ground", 1, true) ~= nil, label .. ": reason " .. s.lastReason)
		expect(s.disruption ~= nil and (s.disruption :: any).kind == "ground", label .. ": F3 event is the missing ground")
		expect(
			string.find(s.balance.catchOutcome, "no reachable ground", 1, true) ~= nil,
			label .. ": F3 outcome " .. s.balance.catchOutcome
		)
	end

	-- A clip at a ledge: the floor ends just past the crate, so the recovery step has nowhere to land.
	local ledge = World.fromLayout({
		{ name = "Floor", kind = "floor", center = Vector3.new(0, -0.5, 20), size = Vector3.new(40, 1, 38) },
		{ name = "Crate", kind = "crate", center = Vector3.new(0, 0.5, 0), size = Vector3.new(5, 1, 2.5) },
	})
	local falls, clips = 0, 0
	for _, x in { 0, 1, 2 } do
		for k = 0, 5 do
			local c = Drive.new(Vector3.new(x, 0, 30 + k * 0.3), ledge)
			Drive.run(c, 2.4, FPS, function()
				return F, true
			end)
			local s = c:getState()
			if s.counters.trips > 0 then
				clips += 1
				local label = string.format("clip at the ledge x=%d k=%d", x, k)
				expect(s.counters.falls == 1, label .. ": the stumble carries into the fall")
				expect(string.find(s.lastReason, "no reachable ground", 1, true) ~= nil, label .. ": " .. s.lastReason)
				if s.counters.falls == 1 then
					falls += 1
					-- The fall keeps the motion the stumble had.
					expect(((s.fall :: any).linearVelocity :: Vector3).Magnitude > 15, label .. ": falls with its speed")
				end
			end
		end
	end
	print(string.format("clips at a ledge: %d of %d fell", falls, clips))
	-- More than half of the 18 runs (the longer Pass 3 legs step clean over it more often than the 1.65 legs did).
	expect(clips > 9, "most runs clip the crate")
	finish()
end)

T.test("events: a catch step stopped by a face is reported as blocked", function()
	-- Knocked toward a wall right in front: the catch foot has to swing into it.
	local walled = World.fromLayout({
		Tuning.Arena.Boxes[1],
		{ name = "Wall", kind = "wall", center = Vector3.new(0, 3, 6.6), size = Vector3.new(20, 6, 1) },
	})
	local c = Drive.new(Vector3.new(0, 0, 10), walled)
	local s = c:getState()
	s.tilt = Vector3.new(0, 0, -0.5)
	s.tiltRate = Vector3.new(0, 0, -1.4)
	s.velocity = Vector3.new(0, 0, -6)
	s.disruption = { time = s.time, kind = "collision", detail = "knocked toward the wall" }
	local seen = ""
	for _ = 1, 360 do
		c:step({ move = N, sprint = false, aim = F }, 1 / 120)
		local outcome = c:getState().balance.catchOutcome
		if string.find(outcome, "blocked", 1, true) then
			seen = outcome
		end
	end
	s = c:getState()
	print("knocked at a wall: " .. s.lastReason .. " | blocked outcome seen: " .. seen)
	expect(s.counters.stumbles == 1, "the hit stumbles")
	expect(seen ~= "", "F3 reports the catch as blocked")
	expect(s.counters.falls == 1, "and the blocked catch falls")
	finish()
end)

T.test("events: without an event a tip is weight, not a stumble", function()
	-- The same moderate forward tip while walking, twice: once with nothing behind it, once just after a clip.
	local function tip(withEvent: boolean)
		local c = Drive.new(Vector3.new(0, 0, 10), World.fromLayout({ Tuning.Arena.Boxes[1] }))
		for _ = 1, 120 do
			c:step({ move = F, sprint = false, aim = F }, 1 / 120)
		end
		local s = c:getState()
		s.tilt = Vector3.new(0, 0, -0.35)
		s.tiltRate = Vector3.new(0, 0, -1.0)
		if withEvent then
			s.disruption = { time = s.time, kind = "trip", detail = "test clip" }
		end
		for _ = 1, 240 do
			c:step({ move = F, sprint = false, aim = F }, 1 / 120)
		end
		return c:getState()
	end
	local quiet, disrupted = tip(false), tip(true)
	print(
		string.format("tip without event: stumbles %d; after an event: stumbles %d", quiet.counters.stumbles, disrupted.counters.stumbles)
	)
	expect(quiet.counters.stumbles == 0 and quiet.counters.falls == 0, "no event: the drive and the gait bring it back")
	expect(disrupted.counters.stumbles == 1 and disrupted.counters.falls == 0, "after an event: a recoverable stumble")
	expect(string.find(disrupted.lastReason, "test clip", 1, true) ~= nil, "the stumble names its event")
	finish()
end)
