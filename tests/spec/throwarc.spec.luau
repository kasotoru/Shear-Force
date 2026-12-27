--!strict
-- Pass 4 Phases 9-12 Step 1: throw power and arc rules, on the production launch (ItemFlight.launch / DuelItems.throwLaunch),
-- the preview (ItemFlight.predict) and the authoritative flight (ItemFlight.step), on the real arena.
-- At the same reachable target and stance, more charge => faster launch, shorter flight, flatter arc (height above the
-- release-to-contact chord). Out of reach the throw lands short, deterministically, and farther with more charge. At matched
-- charge and aim the rock is faster and flatter than the sword and reaches full charge sooner. Written against behaviour:
-- no hard-coded speeds, so retuning the per-item data (or a future hammer) does not break it unless a rule does.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local DuelNet = require(Shared.DuelNet)
local DuelItems = require(Shared.DuelItems)
local ItemFlight = require(Shared.ItemFlight)
local Pickups = require(Shared.Pickups)

local world = World.fromLayout(Tuning.Arena.Boxes)
local openWorld = World.fromLayout({})
local DT = 1 / Tuning.Simulation.StepRate
local RIGHT, UPV = Vector3.new(1, 0, 0), Vector3.new(0, 1, 0)
local CHARGES = { 0, 0.25, 0.5, 0.75, 1 }
local FROM = Vector3.new(20, 4, 36) -- the hand, facing north down the open side of the arena

local sword = assert(Pickups.findDef("Sword"))
local rock = assert(Pickups.findDef("Rock"))
local ITEMS: { { name: string, def: ItemFlight.Def } } = { { name = "Sword", def = sword }, { name = "Rock", def = rock } }

-- The look ray through FROM that meets the floor `distance` studs ahead (planar) of the hand (the camera sits behind and above).
local function aimAt(distance: number): ItemFlight.Aim
	local origin = FROM + Vector3.new(0, 3, 8)
	local target = FROM + Vector3.new(0, -FROM.Y, -distance)
	return { origin = origin, direction = (target - origin).Unit }
end

type Flight = {
	speed: number,
	time: number, -- seconds from release to the first contact
	arc: number, -- the greatest height of the path above the release-to-contact chord
	reach: number, -- planar distance from the release to the first contact
	contact: Vector3?,
}

-- Fly a launch with the production step until the first contact (what the server does), tracking the arc's height.
local function fly(def: ItemFlight.Def, launch: ItemFlight.Launch, stopAt: number?): Flight
	local body: ItemFlight.Body = {
		position = launch.position,
		right = RIGHT,
		up = UPV,
		velocity = Vector3.zero,
		spin = Vector3.zero,
		flightTime = 0,
		slowTime = 0,
		grounded = false,
		impacts = 0,
		lastImpact = "",
	}
	ItemFlight.start(body, launch)
	local path = { body.position }
	local contact: Vector3? = nil
	local steps = 0
	local flightWorld = if stopAt then openWorld else world
	for i = 1, 600 do
		local _, hit = ItemFlight.step(flightWorld, def, body, DT)
		steps = i
		if stopAt ~= nil and launch.position.Z - body.position.Z >= stopAt then
			-- The pivot has crossed the target's plane.
			contact = body.position
			break
		end
		if hit ~= nil then
			contact = hit
			break
		end
		table.insert(path, body.position)
	end
	local end_ = contact or body.position
	local chord = end_ - launch.position
	local arc = 0
	if chord.Magnitude > 1e-6 then
		local axis = chord.Unit
		for _, point in path do
			local d = point - launch.position
			local off = d - axis * d:Dot(axis)
			-- Height above the chord: the vertical share of the offset.
			arc = math.max(arc, off.Y)
		end
	end
	local planar = Vector3.new(end_.X - launch.position.X, 0, end_.Z - launch.position.Z)
	return { speed = launch.velocity.Magnitude, time = steps * DT, arc = arc, reach = planar.Magnitude, contact = contact }
end

-- The reachable-target rules use a target at chest height 14 studs ahead. The launch aims at a thin target wall there (the
-- aim needs a surface to hit); the flight is then followed through open space until the pivot crosses the target's plane, so
-- the comparison is the launch's arc, not where a long, tumbling sword happens to touch the target first.
local REACHABLE = 14
local TARGET_HEIGHT = 5.5
local targetWorld = World.fromLayout({
	table.unpack(Tuning.Arena.Boxes),
	{ name = "Target", kind = "wall", center = Vector3.new(FROM.X, TARGET_HEIGHT, FROM.Z - REACHABLE - 0.5), size = Vector3.new(4, 3, 1) },
})

local function aimAtTarget(): ItemFlight.Aim
	local origin = FROM + Vector3.new(0, 3, 8)
	local target = Vector3.new(FROM.X, TARGET_HEIGHT, FROM.Z - REACHABLE)
	return { origin = origin, direction = (target - origin).Unit }
end

local function flyToTarget(def: ItemFlight.Def, charge: number): (ItemFlight.Launch, Flight)
	local launch = ItemFlight.launch(targetWorld, def, FROM, RIGHT, UPV, aimAtTarget(), Vector3.zero, charge)
	local f = fly(def, launch, REACHABLE - 0.5)
	return launch, f
end

local function throwAt(def: ItemFlight.Def, charge: number, distance: number): (ItemFlight.Launch, Flight)
	local launch = ItemFlight.launch(world, def, FROM, RIGHT, UPV, aimAt(distance), Vector3.zero, charge)
	return launch, fly(def, launch)
end

-- Seconds of holding the power key to reach `charge` (0 is a tap).
local function secondsTo(def: ItemFlight.Def, charge: number): number
	return Tuning.Pickups.Throw.TapTime + def.ChargeTime * charge
end

T.test("throwarc: at a reachable target more charge is faster, quicker to arrive and flatter (per item)", function()
	for _, item in ITEMS do
		local last: Flight? = nil
		local line = {}
		for _, charge in CHARGES do
			local _, f = flyToTarget(item.def, charge)
			T.check(f.contact ~= nil, string.format("%s c%.2f: reaches the target", item.name, charge))
			local at = f.contact :: Vector3
			T.check(
				math.abs(at.Y - TARGET_HEIGHT) < 0.6,
				string.format("%s c%.2f: crosses the target plane at height %.2f", item.name, charge, at.Y)
			)
			if last ~= nil then
				local p = last :: Flight
				T.check(f.speed > p.speed + 1e-6, string.format("%s c%.2f: faster (%.1f > %.1f)", item.name, charge, f.speed, p.speed))
				T.check(f.time < p.time - 1e-6, string.format("%s c%.2f: shorter flight (%.3f < %.3f)", item.name, charge, f.time, p.time))
				T.check(f.arc < p.arc - 1e-6, string.format("%s c%.2f: flatter arc (%.3f < %.3f)", item.name, charge, f.arc, p.arc))
			end
			last = f
			table.insert(line, string.format("c%.2f %.1f st/s %.3fs arc %.2f", charge, f.speed, f.time, f.arc))
		end
		T.note("throwarc " .. item.name .. " @" .. REACHABLE .. " studs: " .. table.concat(line, " | "))
	end
end)

T.test("throwarc: matched charge and aim: the rock is faster and flatter than the sword", function()
	local line = {}
	for _, charge in CHARGES do
		local _, s = flyToTarget(sword, charge)
		local _, r = flyToTarget(rock, charge)
		T.check(r.speed > s.speed, string.format("c%.2f: rock faster %.1f > %.1f", charge, r.speed, s.speed))
		T.check(r.arc < s.arc, string.format("c%.2f: rock flatter %.3f < %.3f", charge, r.arc, s.arc))
		T.check(r.time < s.time, string.format("c%.2f: rock arrives sooner %.3f < %.3f", charge, r.time, s.time))
		table.insert(
			line,
			string.format(
				"c%.2f rock %.1f/%.3fs/arc %.2f vs sword %.1f/%.3fs/arc %.2f",
				charge,
				r.speed,
				r.time,
				r.arc,
				s.speed,
				s.time,
				s.arc
			)
		)
	end
	T.note("throwarc matched: " .. table.concat(line, " | "))
end)

T.test("throwarc: the rock reaches full charge sooner than the sword; charge rises with the hold per item", function()
	T.check(
		secondsTo(rock, 1) < secondsTo(sword, 1),
		string.format("full charge: rock %.2f s < sword %.2f s", secondsTo(rock, 1), secondsTo(sword, 1))
	)
	for _, item in ITEMS do
		local last = -1.0
		for _, charge in CHARGES do
			local seconds = secondsTo(item.def, charge)
			T.near(
				ItemFlight.chargeOf(item.def, seconds),
				charge,
				1e-6,
				string.format("%s: %.2f s holds charge %.2f", item.name, seconds, charge)
			)
			T.check(seconds > last, item.name .. ": seconds rise with the charge")
			last = seconds
		end
		T.note(
			string.format(
				"throwarc %s: full charge after %.2f s (tap %.2f + charge %.2f)",
				item.name,
				secondsTo(item.def, 1),
				Tuning.Pickups.Throw.TapTime,
				item.def.ChargeTime
			)
		)
	end
end)

local FAR = 70 -- studs: past a quick toss's reach, and past most charges'

T.test("throwarc: an out-of-reach target is fallen short of, deterministically, and farther with more charge", function()
	for _, item in ITEMS do
		local last = -1.0
		local short = 0
		local line = {}
		for _, charge in CHARGES do
			local launch, f = throwAt(item.def, charge, FAR)
			local again, g = throwAt(item.def, charge, FAR)
			T.check(
				launch.velocity == again.velocity and f.reach == g.reach and f.time == g.time,
				string.format("%s c%.2f: two runs agree exactly", item.name, charge)
			)
			table.insert(line, string.format("c%.2f lands %.1f", charge, f.reach))
			if f.reach < FAR - 2 then
				short += 1
				T.check(
					f.reach > last + 0.5,
					string.format("%s c%.2f: farther than the weaker throw (%.1f > %.1f)", item.name, charge, f.reach, last)
				)
				last = f.reach
			end
		end
		T.check(short >= 3, string.format("%s: at least three charges fall short of %d studs, got %d", item.name, FAR, short))
		T.note(string.format("throwarc %s toward %d studs: %s", item.name, FAR, table.concat(line, " | ")))
	end
end)

T.test("throwarc: the preview's first contact is the stepped flight's (one model for preview and release)", function()
	for _, item in ITEMS do
		for _, charge in CHARGES do
			for _, distance in { 14, FAR } do
				local launch, f = throwAt(item.def, charge, distance)
				local prediction = ItemFlight.predict(world, item.def, launch, DT, Tuning.Pickups.Preview.MaxTime + 3)
				local label = string.format("%s c%.2f %d studs", item.name, charge, distance)
				T.check(prediction.contact ~= nil and f.contact ~= nil, label .. ": both find a contact")
				if prediction.contact ~= nil and f.contact ~= nil then
					T.check(
						((prediction.contact :: Vector3) - (f.contact :: Vector3)).Magnitude < 1e-4,
						string.format(
							"%s: preview contact matches the flight (%.5f apart)",
							label,
							((prediction.contact :: Vector3) - (f.contact :: Vector3)).Magnitude
						)
					)
				end
			end
		end
	end
end)

-- A fighter state and the record a throw carries for one aim sample. Mouse and touch both reach the release as the same
-- quantized look direction in the record (TouchGestures only decides which button was pressed and drives yaw/pitch); the
-- authoritative launch reads nothing else of the input device, so one sample stands for both.
T.test("throwarc: the release launch depends only on the aim sample, not on the device that made it", function()
	local state = { position = Vector3.new(20, 0, 36), facing = Vector3.new(0, 0, -1), velocity = Vector3.zero }
	local hold: DuelNet.HandReport = DuelNet.quantizeHand({
		item = Vector3.new(1.2, 4.2, -1.0),
		right = RIGHT,
		up = UPV,
		view = Vector3.new(3, 6.3, 14),
	}) :: DuelNet.HandReport
	local yaw, pitch = 0.1, -0.12
	local aim = Vector3.new(-math.sin(yaw), 0, -math.cos(yaw))
	local mouse = DuelNet.quantize(Vector3.zero, false, aim, pitch, false)
	local touch = DuelNet.quantize(Vector3.zero, false, aim, pitch, false)
	for _, item in ITEMS do
		for _, charge in CHARGES do
			local a = DuelItems.throwLaunch(world, item.def :: any, state, hold, mouse, charge)
			local b = DuelItems.throwLaunch(world, item.def :: any, state, hold, touch, charge)
			T.check(a.velocity == b.velocity and a.position == b.position, string.format("%s c%.2f: identical launches", item.name, charge))
			-- And it is the production launch of the held pose and the record's look ray.
			local from, right, up, view = DuelItems.heldPose(state, hold)
			local direct = ItemFlight.launch(
				world,
				item.def,
				from,
				right,
				up,
				{ origin = view, direction = DuelNet.lookOf(mouse) },
				state.velocity,
				charge
			)
			T.check(
				direct.velocity == a.velocity,
				string.format("%s c%.2f: throwLaunch is ItemFlight.launch on the held pose", item.name, charge)
			)
		end
	end
	T.note("throwarc: touch aim reaches the release as the same quantized record tick as mouse look, so one sample covers both")
end)
