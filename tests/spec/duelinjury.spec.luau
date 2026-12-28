--!strict
-- Pass 4 Task 1 Phase 2: authoritative limb damage in a duel (DuelInjury, DuelSession.applyDamage).

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local DuelNet = require(Shared.DuelNet)
local DuelItems = require(Shared.DuelItems)
local DuelEdges = require(Shared.DuelEdges)
local DuelSession = require(Shared.DuelSession)
local DuelInjury = require(Shared.DuelInjury)
local Pickups = require(Shared.Pickups)
local Swing = require(Shared.Swing)
local PracticeTarget = require(Shared.PracticeTarget)
local Prediction = require(Shared.Prediction)
local FighterBody = require(Shared.FighterBody)
local Controller = require(Shared.Controller)

local FRAME = 1 / 60
local STEP = 1 / Tuning.Simulation.StepRate
local NONE = Vector3.new(0, 0, 0)
local NORTH, SOUTH = Vector3.new(0, 0, -1), Vector3.new(0, 0, 1)
local world = World.fromLayout(Tuning.Arena.Boxes)
local SWORD, ROCK = 1, 2
local DEFS = Tuning.Pickups.Items
local WAIST = Vector3.new(0, 3.5, 0)

local HOLD: DuelNet.HandReport = DuelNet.quantizeHand({
	item = Vector3.new(1.2, 4.2, -1.0),
	right = Vector3.new(1, 0, 0),
	up = Vector3.new(0, 1, 0),
	view = Vector3.new(3, 6.3, 14),
}) :: DuelNet.HandReport

type Pilot = {
	id: number,
	seq: number, -- the last record sent
	aim: Vector3,
	pitch: number,
	actions: { [number]: DuelNet.Actions },
	move: ((seq: number) -> Vector3)?,
	paused: boolean,
	log: { [number]: DuelNet.Tick },
	override: { [number]: DuelNet.Tick }, -- records a client simulation made itself (DuelEdges), sent as they are
	limit: number?, -- send no record past this one
}

type Rig = { session: DuelSession.Session, pilots: { Pilot }, frames: number }

local function at(x: number, z: number, facing: Vector3): DuelSession.Spawn
	return { position = Vector3.new(x, 0, z), facing = facing }
end

-- Two fighters; the sword is put at the first one's feet and picked up with record 1 (so it is armed from record ~2).
local function newRig(spawns: { DuelSession.Spawn }, armSlot: number?): Rig
	local session = DuelSession.new(world, spawns)
	session:join(1, "a")
	session:join(2, "b")
	session:drain()
	local sword = session.items:itemAt(SWORD) :: Pickups.Item
	local slot = armSlot or 1
	sword.position = Vector3.new(spawns[slot].position.X + 0.4, sword.position.Y, spawns[slot].position.Z)
	local pilots: { Pilot } = {}
	for id = 1, 2 do
		table.insert(pilots, {
			id = id,
			seq = 0,
			aim = spawns[id].facing,
			pitch = 0,
			actions = {},
			move = nil,
			paused = false,
			log = {},
			override = {},
			limit = nil,
		})
	end
	pilots[slot].actions[1] = { pickup = SWORD }
	return { session = session, pilots = pilots, frames = 0 }
end

local function recordOf(p: Pilot, seq: number): DuelNet.Tick
	local made = p.override[seq]
	if made then
		p.log[seq] = made
		return made
	end
	local move = if p.move then (p.move :: (number) -> Vector3)(seq) else NONE
	local tick = DuelNet.quantize(move, false, p.aim, p.pitch, false, p.actions[seq])
	p.log[seq] = tick
	return tick
end

local function sendRecords(rig: Rig, p: Pilot, count: number)
	while count > 0 do
		local n = math.min(count, Tuning.Duel.MaxBatch)
		local ticks = {}
		local throws: { DuelNet.ThrowSample } = {}
		for i = 1, n do
			local tick = recordOf(p, p.seq + i)
			table.insert(ticks, tick)
			if DuelNet.throws(tick) and #throws < DuelNet.MaxThrowSamples then
				table.insert(throws, { seq = p.seq + i, hand = HOLD })
			end
		end
		local packet: DuelNet.InputPacket = {
			first = p.seq + 1,
			ticks = ticks,
			ack = 0,
			hand = HOLD,
			throws = if #throws > 0 then throws else nil,
		}
		-- Through the real codec, as on the wire.
		rig.session:receive(p.id, DuelNet.decodeInput(DuelNet.encodeInput(packet)) :: DuelNet.InputPacket)
		p.seq += n
		count -= n
	end
end

-- Smooth delivery: two records per fighter per 1/60 s frame (the fighters' own 120 Hz), then the server steps.
local function frame(rig: Rig)
	for _, p in rig.pilots do
		if not p.paused then
			local count = if p.limit then math.min(2, (p.limit :: number) - p.seq) else 2
			if count > 0 then
				sendRecords(rig, p, count)
			end
		end
	end
	rig.session:step(FRAME)
	rig.session:drain()
	rig.frames += 1
end

local function run(rig: Rig, frames: number)
	for _ = 1, frames do
		frame(rig)
	end
end

local function fighter(rig: Rig, slot: number): DuelSession.Fighter
	return rig.session.slots[slot] :: DuelSession.Fighter
end

-- Schedule an action on record number `seq`.
local function plan(p: Pilot, seq: number, actions: DuelNet.Actions)
	local existing = p.actions[seq]
	if existing then
		for key, value in actions :: any do
			(existing :: any)[key] = value
		end
	else
		p.actions[seq] = actions
	end
end

-- A quick tap: down on record `seq`, up on the next. A hold: up `held` records later.
local function tap(p: Pilot, seq: number)
	plan(p, seq, { throw = true })
	plan(p, seq + 1, { primaryUp = true })
end

local function hold(p: Pilot, seq: number, held: number)
	plan(p, seq, { throw = true })
	plan(p, seq + held, { primaryUp = true })
end

local function describe(hit: DuelSession.HitEvent?): string
	if hit == nil then
		return "no hit"
	end
	return string.format("%s/%s %s %s on %d", tostring(hit.region), hit.part, hit.result, hit.cut, hit.target)
end

local function cutsOf(rig: Rig, attacker: number): { DuelSession.HitEvent }
	local out = {}
	for _, hit in rig.session.hits do
		if hit.attacker == attacker then
			table.insert(out, hit)
		end
	end
	return out
end

-- The usual duel: A (slot 1) with the sword at (-6.5, -3.5) facing north, B `d` studs ahead facing it.
local function faceToFace(d: number): Rig
	return newRig({ at(-6.5, -3.5, NORTH), at(-6.5, -3.5 - d, SOUTH) })
end

-- Copied from duelcombat.spec.luau: a held-back pilot's records arrive in one burst.
local function runWithBurst(rig: Rig, frames: number, slot: number, pauseAt: number, pauseFor: number, after: ((f: number) -> ())?)
	local p = rig.pilots[slot]
	for f = 1, frames do
		for _, other in rig.pilots do
			if other == p and f >= pauseAt and f < pauseAt + pauseFor then
				continue
			end
			if other == p and f == pauseAt + pauseFor then
				sendRecords(rig, other, 2 * (pauseFor + 1)) -- everything held back, and this frame's
			else
				sendRecords(rig, other, 2)
			end
		end
		rig.session:step(FRAME)
		rig.session:drain()
		rig.frames += 1
		if after then
			after(f)
		end
	end
end

local function movingRig(): Rig
	local rig = newRig({ at(-6.5, -3.5, NORTH), at(-2.5, -7.0, SOUTH) })
	rig.pilots[1].pitch = 0.2
	rig.pilots[2].move = function(seq: number): Vector3
		return if seq >= 5 then Vector3.new(-1, 0, 0) else NONE
	end
	tap(rig.pilots[1], 40)
	return rig
end

local function verdictOf(hit: DuelSession.HitEvent?): any
	return if hit then (hit :: any).verdict else nil
end

-- ---------------------------------------------------------------------------------------------------------
-- Setups. PracticeTarget.REGIONS order: Head 1, Torso 2, LeftArm 3, RightArm 4, LeftLeg 5, RightLeg 6.

local HEAD, TORSO, LEFT_ARM, RIGHT_ARM, LEFT_LEG, RIGHT_LEG = 1, 2, 3, 4, 5, 6

-- A stands behind-left of B and cuts B's right arm (pitch 0: a glance on the upper arm; -0.3: a clean cut).
local function rightArmRig(armSlot: number?, back: number?): Rig
	-- A stands `back` studs (default 0.5: the blade now reaches farther, so the old spot cut too close) behind its old spot.
	local facing = Vector3.new(0.5, 0, 0.866).Unit
	local shift = back or 0.5
	return newRig({ at(-10.49 - facing.X * shift, -10.02 - facing.Z * shift, facing), at(-6.5, -7.0, SOUTH) }, armSlot)
end

-- A cuts B's left arm from the front-right (pitch 0.05: a glance on the upper arm).
local function leftArmRig(): Rig
	local off = Vector3.new(math.cos(math.rad(60)) * 4.9, 0, math.sin(math.rad(60)) * 4.9)
	return newRig({ at(-6.5 + off.X, -6.5 + off.Z, (-off).Unit), at(-6.5, -6.5, SOUTH) })
end

-- A cuts B's legs: pitch -1.2 reaches the right shin, -1.0 the left, from A's own side.
local function legRig(): Rig
	local rig = newRig({ at(-10.24, -2.26, NORTH), at(-6.5, -6.0, SOUTH) })
	rig.pilots[1].aim = Vector3.new(2.5, 0, -2.5).Unit
	return rig
end

-- The rock at a fighter's feet, picked up with its record 1.
local function giveRock(rig: Rig, slot: number)
	local rock = rig.session.items:itemAt(ROCK) :: Pickups.Item
	local spawn = rig.session.spawns[slot]
	rock.position = Vector3.new(spawn.position.X + 0.4, rock.position.Y, spawn.position.Z)
	plan(rig.pilots[slot], 1, { pickup = ROCK })
end

-- Setup only: a region already one hit short of its threshold (a real cut then makes the transition).
local function nearBreak(rig: Rig, slot: number, region: number)
	local id = PracticeTarget.REGIONS[region]
	local state = fighter(rig, slot).injury.damage.regions[id]
	state.damage = state.threshold - 1
end

local function valuesOf(rig: Rig, slot: number): { number }
	return fighter(rig, slot).injury:values()
end

local function valuesLine(values: { number }): string
	return table.concat(values, ",")
end

local function damageOf(hit: DuelSession.HitEvent?): DuelSession.HitDamage
	return (hit :: DuelSession.HitEvent).damage :: DuelSession.HitDamage
end

local function itemOf(rig: Rig, index: number): Pickups.Item
	return rig.session.items:itemAt(index) :: Pickups.Item
end

-- Setup only: give a fighter's whole injury at once (the same limits the server applies after a break).
local function setInjury(rig: Rig, slot: number, values: { number })
	local fi = fighter(rig, slot)
	fi.injury = DuelInjury.fromDamage(values)
	fi.controller:setLegs(not fi.injury:isBroken("LeftLeg"), not fi.injury:isBroken("RightLeg"))
	fi.swing:setLimits(fi.injury:gripSide() or 1, fi.injury:canCommit(), fi.injury:canSwing())
	fi.throwCap = fi.injury:throwCap()
end

-- A frame loop that also keeps what the session sends (the correction a restore queues).
local function runCollect(rig: Rig, frames: number, out: { DuelSession.Message })
	for _ = 1, frames do
		for _, p in rig.pilots do
			if not p.paused then
				sendRecords(rig, p, 2)
			end
		end
		rig.session:step(FRAME)
		for _, message in rig.session:drain() do
			table.insert(out, message)
		end
		rig.frames += 1
	end
end

local function decodedPose(rig: Rig): DuelNet.Pose
	return DuelNet.decodePose(DuelNet.encodePose(rig.session.time, rig.session:poseSources(), rig.session:poseItems())) :: DuelNet.Pose
end

local function speedOf(rig: Rig, slot: number): number
	local v = fighter(rig, slot).controller:getState().velocity
	return math.sqrt(v.X * v.X + v.Z * v.Z)
end

-- ---------------------------------------------------------------------------------------------------------
-- 1. One application per final contact

T.test("duelinjury: an immediate contact damages the region once, with the right HitEvent damage", function()
	local rig = faceToFace(4.0)
	local a = rig.pilots[1]
	a.pitch = 0.1
	tap(a, 20)
	run(rig, 60)
	local hit = rig.session.hits[1]
	T.check(
		#rig.session.hits == 1 and hit.region == "Torso" and hit.cut == "Quick" and hit.result == "clean",
		"a clean quick torso cut: " .. describe(hit)
	)
	T.check(verdictOf(hit) == "immediate", "verdict immediate, got " .. tostring(verdictOf(hit)))
	local damage = damageOf(hit)
	T.check(
		damage.dealt == 2 and damage.after == 2 and damage.threshold == 3 and not damage.broke and not damage.down,
		"2 of 3, not broken"
	)
	T.check(damage.dropped == nil and damage.ignored == nil, "nothing dropped, nothing ignored")
	T.check(valuesLine(valuesOf(rig, 2)) == "0,2,0,0,0,0", "B's torso carries 2: " .. valuesLine(valuesOf(rig, 2)))
	T.check(valuesLine(valuesOf(rig, 1)) == "0,0,0,0,0,0", "A is untouched")
	T.check(fighter(rig, 1).damagedSerial == 1, "A's serial guard moved to 1")
	run(rig, 60)
	T.check(valuesLine(valuesOf(rig, 2)) == "0,2,0,0,0,0", "waiting adds nothing")
end)

T.test("duelinjury: a deferred contact (late defender burst) damages once; a glance deals 1", function()
	local rig = movingRig()
	runWithBurst(rig, 70, 2, 24, 9)
	local hit = rig.session.hits[1]
	T.check(#rig.session.hits == 1 and hit ~= nil, "one contact")
	T.check(verdictOf(hit) ~= "immediate", "the verdict was not immediate: " .. tostring(verdictOf(hit)))
	T.check(
		hit.region == "Torso" and hit.result == "glance" and hit.cut == "Quick" and hit.target == 2,
		"a quick torso glance: " .. describe(hit)
	)
	local damage = damageOf(hit)
	T.check(damage.dealt == 1 and damage.after == 1 and not damage.broke, "a glance deals 1")
	T.check(valuesLine(valuesOf(rig, 2)) == "0,1,0,0,0,0", "B's torso carries 1: " .. valuesLine(valuesOf(rig, 2)))
	T.check(fighter(rig, 1).damagedSerial == 1, "one application")
	T.note("duelinjury deferred: verdict " .. tostring(verdictOf(hit)) .. ", " .. describe(hit))
end)

T.test("duelinjury: a duplicated or replayed packet cannot damage twice", function()
	local rig = faceToFace(4.0)
	local a = rig.pilots[1]
	a.pitch = 0.1
	tap(a, 20)
	a.paused = true
	local ticks = {}
	for seq = 1, 24 do
		table.insert(ticks, recordOf(a, seq))
	end
	local packet: DuelNet.InputPacket = { first = 1, ticks = ticks, ack = 0, hand = HOLD }
	local decoded = DuelNet.decodeInput(DuelNet.encodeInput(packet)) :: DuelNet.InputPacket
	rig.session:receive(1, decoded)
	rig.session:receive(1, decoded)
	a.seq = 24
	for _ = 1, 40 do
		sendRecords(rig, rig.pilots[2], 2)
		rig.session:step(FRAME)
		rig.session:receive(1, decoded)
	end
	local old =
		DuelNet.decodeInput(DuelNet.encodeInput({ first = 10, ticks = { table.unpack(ticks, 10, 24) }, ack = 0 })) :: DuelNet.InputPacket
	rig.session:receive(1, old)
	run(rig, 10)
	T.check(#rig.session.hits == 1 and fighter(rig, 1).swing.swings == 1, "one swing and one hit")
	T.check(valuesLine(valuesOf(rig, 2)) == "0,2,0,0,0,0", "damage[Torso] is 2, once: " .. valuesLine(valuesOf(rig, 2)))
	T.check(fighter(rig, 1).damagedSerial == 1, "one application")
end)

T.test("duelinjury: each cut is its own contact: serials rise, the second breaks the torso clamped", function()
	local rig = faceToFace(4.0)
	local a = rig.pilots[1]
	a.pitch = 0.1
	tap(a, 20)
	tap(a, 100)
	run(rig, 160)
	T.check(#rig.session.hits == 2, "two cuts, two contacts: " .. #rig.session.hits)
	T.check(rig.session.hits[1].serial == 1 and rig.session.hits[2].serial == 2, "serials 1 and 2")
	T.check(damageOf(rig.session.hits[1]).dealt == 2 and damageOf(rig.session.hits[2]).dealt == 1, "2, then the 1 left to the threshold")
	T.check(
		damageOf(rig.session.hits[2]).broke and damageOf(rig.session.hits[2]).after == 3,
		"the second cut breaks the torso, clamped at 3"
	)
	T.check(fighter(rig, 1).damagedSerial == 2, "the guard is at 2")
end)

T.test("duelinjury: an arena (crate) contact deals no damage", function()
	local rig = newRig({ at(1.0, 4.2, NORTH), at(1.2, -1.5, SOUTH) })
	rig.pilots[1].pitch = -1.3
	tap(rig.pilots[1], 20)
	run(rig, 50)
	local hit = rig.session.hits[1]
	T.check(hit ~= nil and hit.target == 0 and hit.part == "Crate", "the crate stops it: " .. describe(hit))
	T.check(hit.damage == nil, "no damage on the event")
	T.check(valuesLine(valuesOf(rig, 2)) == "0,0,0,0,0,0" and valuesLine(valuesOf(rig, 1)) == "0,0,0,0,0,0", "nobody is hurt")
	T.check(fighter(rig, 1).damagedSerial == 0, "the guard is untouched")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 2. Six regions: thresholds, glance versus clean

T.test("duelinjury: thresholds, glance and clean amounts follow Tuning.Damage for all six regions", function()
	local injury = DuelInjury.new()
	local want = { 2, 3, 3, 3, 4, 4 }
	for index, id in PracticeTarget.REGIONS do
		T.check(injury.damage.regions[id].threshold == want[index], id .. " threshold " .. want[index])
	end
	T.check(
		Tuning.Damage.Glance == 1 and Tuning.Damage.Clean.Quick == 2 and Tuning.Damage.Clean.Committed == 3,
		"glance 1, quick 2, committed 3"
	)
	local event = injury.damage:apply("Head", "glance", "Quick")
	T.check(event.dealt == 1 and not event.broke, "a head glance: 1")
	event = injury.damage:apply("Head", "clean", "Quick")
	T.check(
		event.dealt == 1 and event.after == 2 and event.broke and event.down,
		"a clean quick on the 1 left: clamped, breaks, the fight is over"
	)
end)

T.test("duelinjury: a real cut breaks each of the six regions from one hit short of its threshold", function()
	local setups: { { name: string, index: number, rig: () -> Rig, pitch: number } } = {
		{
			name = "Head",
			index = HEAD,
			rig = function()
				return faceToFace(4.0)
			end,
			pitch = 0.2,
		},
		{
			name = "Torso",
			index = TORSO,
			rig = function()
				return faceToFace(4.0)
			end,
			pitch = 0.1,
		},
		{ name = "LeftArm", index = LEFT_ARM, rig = leftArmRig, pitch = 0.05 },
		{
			name = "RightArm",
			index = RIGHT_ARM,
			rig = function()
				return rightArmRig(nil)
			end,
			pitch = 0.0,
		},
		{
			name = "LeftLeg",
			index = LEFT_LEG,
			rig = function()
				return faceToFace(4.0)
			end,
			pitch = -1.2,
		},
		{ name = "RightLeg", index = RIGHT_LEG, rig = legRig, pitch = -1.2 },
	}
	for _, setup in setups do
		local rig = setup.rig()
		rig.pilots[1].pitch = setup.pitch
		nearBreak(rig, 2, setup.index)
		tap(rig.pilots[1], 20)
		run(rig, 60)
		local hit = rig.session.hits[1]
		T.check(hit ~= nil and hit.region == setup.name and hit.target == 2, setup.name .. ": the cut reaches it: " .. describe(hit))
		local damage = damageOf(hit)
		T.check(damage.broke and damage.dealt >= 1 and damage.after == damage.threshold, setup.name .. ": it breaks at its threshold")
		T.check(fighter(rig, 2).injury:isBroken(setup.name), setup.name .. ": DuelInjury says broken")
		T.check(damage.down == (setup.index <= TORSO), setup.name .. ": only head and torso end the fight")
		T.check(fighter(rig, 2).injury:destroyed() == (setup.index <= TORSO), setup.name .. ": destroyed iff vital")
		-- Each fixture meets B along the blade, not at the hilt (a hilt contact deals no damage): report the margin.
		local contact: any = fighter(rig, 1).swing.hit
		local along: number = if contact then contact.along else -1
		T.check(
			along >= Tuning.Strike.HiltReach and hit.result ~= "hilt",
			string.format("%s: along the blade, %.2f >= HiltReach %.2f", setup.name, along, Tuning.Strike.HiltReach)
		)
		T.note(
			"duelinjury break "
				.. setup.name
				.. ": "
				.. describe(hit)
				.. " dealt "
				.. damage.dealt
				.. " of "
				.. damage.threshold
				.. string.format(" along %.2f (margin %.2f)", along, along - Tuning.Strike.HiltReach)
		)
	end
end)

T.test("duelinjury: a clean committed cut deals 3, a clean quick 2, a quick glance 1 (real cuts)", function()
	local committed = faceToFace(2.75)
	committed.pilots[1].pitch = 0.2
	hold(committed.pilots[1], 20, 40)
	run(committed, 80)
	local hit = committed.session.hits[1]
	T.check(hit.cut == "Committed" and hit.result == "clean" and damageOf(hit).dealt == 3, "committed clean = 3: " .. describe(hit))
	local quick = faceToFace(4.0)
	quick.pilots[1].pitch = 0.1
	tap(quick.pilots[1], 20)
	run(quick, 60)
	local qhit = quick.session.hits[1]
	T.check(qhit.cut == "Quick" and qhit.result == "clean" and damageOf(qhit).dealt == 2, "quick clean = 2")
	local glance = movingRig()
	run(glance, 70)
	local ghit = glance.session.hits[1]
	T.check(ghit.result == "glance" and damageOf(ghit).dealt == 1, "quick glance = 1")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 3. Broken regions stop intercepting

T.test("duelinjury: once B's left arm is broken the same cut reaches the torso", function()
	local rig = leftArmRig()
	rig.pilots[1].pitch = 0.05
	nearBreak(rig, 2, LEFT_ARM)
	tap(rig.pilots[1], 20)
	tap(rig.pilots[1], 100)
	run(rig, 160)
	local first, second = rig.session.hits[1], rig.session.hits[2]
	T.check(first ~= nil and first.region == "LeftArm" and damageOf(first).broke, "the first cut breaks the guard arm: " .. describe(first))
	T.check(second ~= nil and second.region == "Torso" and second.target == 2, "the same cut now reaches the torso: " .. describe(second))
	local sawRight = false
	for _, box in rig.session:bodyBoxes(2) do
		T.check(box.region ~= "LeftArm", "no left arm box is left: " .. box.name)
		sawRight = sawRight or box.region == "RightArm"
	end
	T.check(sawRight, "the right arm is still there")
	local state = fighter(rig, 2).controller:getState()
	local all = FighterBody.boxes(state, nil)
	local trimmed = FighterBody.boxes(state, { broken = { LeftArm = true, RightLeg = true } })
	T.check(#trimmed == #all - 6, "six boxes of two regions are omitted: " .. #all .. " -> " .. #trimmed)
end)

-- ---------------------------------------------------------------------------------------------------------
-- 4. Grip loss

-- B charges the rock; A's glance breaks B's right arm. `setPower` also sets the power (right button released) first.
local function gripThrowCase(setPower: boolean): (Rig, DuelSession.HitEvent?, string)
	local rig = rightArmRig(1)
	giveRock(rig, 2)
	local a, b = rig.pilots[1], rig.pilots[2]
	a.pitch = 0.0
	nearBreak(rig, 2, RIGHT_ARM)
	tap(a, 30)
	plan(b, 10, { powerDown = true })
	if setPower then
		plan(b, 20, { powerUp = true })
	end
	-- After the arm is gone: the rest of the charge's input arrives (the release, a click, a fresh press and click).
	plan(b, 150, { powerUp = true })
	plan(b, 156, { throw = true })
	plan(b, 170, { powerDown = true })
	plan(b, 180, { powerUp = true })
	plan(b, 186, { throw = true })
	local modeBefore = ""
	local fb = fighter(rig, 2)
	for _ = 1, 100 do
		frame(rig)
		if #rig.session.hits == 0 then
			modeBefore = fb.hand.mode
		end
	end
	return rig, rig.session.hits[1], modeBefore
end

T.test(
	"duelinjury: the grip arm breaks mid-charge (Charging): the throw is cancelled, the rock drops once, nothing is thrown later",
	function()
		local rig, hit, modeBefore = gripThrowCase(false)
		T.check(modeBefore == "Charging", "B was Charging when the cut came, got " .. modeBefore)
		T.check(
			hit ~= nil and hit.region == "RightArm" and damageOf(hit).broke and damageOf(hit).dropped == "Rock",
			"the right arm breaks and the rock drops: " .. describe(hit)
		)
		local fb = fighter(rig, 2)
		local rock = itemOf(rig, ROCK)
		T.check(fb.hand.held == 0 and fb.hand.mode == "Idle" and fb.hand.throwHeld == 0, "the hand is empty and the charge is gone")
		T.check(rock.status ~= "Held" and rig.session.items.holders[rock.id] == nil, "the rock has no owner: " .. rock.status)
		T.check(rig.session.items.dropped == 1, "dropped exactly once, got " .. rig.session.items.dropped)
		T.check(rig.session.items.thrown == 0 and rock.throws == 0, "no throw was ever launched")
		T.check(fb.injury:gripSide() == -1, "the grip is the left hand")
	end
)

T.test("duelinjury: the grip arm breaks with the power Set: the same, and the later click throws nothing", function()
	local rig, hit, modeBefore = gripThrowCase(true)
	T.check(modeBefore == "Set", "B had its power Set when the cut came, got " .. modeBefore)
	T.check(hit ~= nil and damageOf(hit).broke and damageOf(hit).dropped == "Rock", "the rock drops")
	local fb = fighter(rig, 2)
	T.check(fb.hand.held == 0 and fb.hand.mode == "Idle" and fb.hand.setCharge == 0, "no charge left")
	T.check(rig.session.items.dropped == 1 and rig.session.items.thrown == 0 and itemOf(rig, ROCK).throws == 0, "one drop, no throw")
	T.check(itemOf(rig, ROCK).status ~= "Held", "the rock is loose")
end)

-- B holds the sword. A cuts with a stand-in: A's hand index is set to the sword directly, because a real duel has one
-- sword and these cases need two fighters in arms (the item stays B's; only A's swing reads it).
local function swordRig(back: number?): Rig
	local rig = rightArmRig(2, back)
	fighter(rig, 1).hand.held = SWORD
	return rig
end

-- Break B's right arm while it swings: B presses at 25 and releases at `release`.
local function swordGripCase(release: number, press: number?): (Rig, string, DuelSession.HitEvent?)
	local rig = swordRig()
	local a, b = rig.pilots[1], rig.pilots[2]
	a.pitch = 0.0
	nearBreak(rig, 2, RIGHT_ARM)
	tap(a, 20)
	plan(b, press or 25, { throw = true })
	plan(b, release, { primaryUp = true })
	local phaseBefore = ""
	local previous = ""
	local fb = fighter(rig, 2)
	for _ = 1, 70 do
		frame(rig)
		if #rig.session.hits == 0 then
			-- The phase one frame before the last one without a hit: a contact in the same frame B changes phase is not
			-- counted as "met in that phase" (the break would find the next phase).
			phaseBefore = previous
			previous = fb.swing.phase
		end
	end
	return rig, phaseBefore, rig.session.hits[1]
end

T.test("duelinjury: the grip arm breaks while B holds the draw (Held): the swing is cancelled and the sword drops", function()
	local rig, phase, hit = swordGripCase(140)
	T.check(phase == "Held", "B was drawing (Held), got " .. phase)
	T.check(
		hit ~= nil and hit.region == "RightArm" and damageOf(hit).broke and damageOf(hit).dropped == "Sword",
		"the arm breaks, the sword drops: " .. describe(hit)
	)
	local fb = fighter(rig, 2)
	T.check(
		fb.swing.phase == "Idle" and fb.swing.cancels == 1 and string.find(fb.swing.lastEvent, "arm lost", 1, true) ~= nil,
		"cancelled: " .. fb.swing.lastEvent
	)
	T.check(fb.swing.swings == 0 and #cutsOf(rig, 2) == 0, "no cut came of it")
	T.check(fb.hand.held == 0 and itemOf(rig, SWORD).status ~= "Held" and rig.session.items.dropped == 1, "dropped once")
	run(rig, 100) -- the late release does nothing
	T.check(fb.swing.swings == 0 and #cutsOf(rig, 2) == 0 and rig.session.items.dropped == 1, "the release changes nothing")
end)

T.test("duelinjury: the grip arm breaks during B's Windup: the swing is cancelled, no cut follows", function()
	local sawWindup = 0
	for release = 32, 44 do
		local rig, phase, hit = swordGripCase(release, release - 5)
		if phase == "Windup" then
			sawWindup += 1
			local fb = fighter(rig, 2)
			T.check(hit ~= nil and damageOf(hit).dropped == "Sword", "release " .. release .. ": the sword drops")
			T.check(
				fb.swing.phase == "Idle" and fb.swing.cancels == 1 and fb.swing.swings == 0,
				"release " .. release .. ": the windup is cancelled "
			)
			T.check(#cutsOf(rig, 2) == 0, "release " .. release .. ": B never cuts")
		end
	end
	T.check(sawWindup >= 1, "at least one timing breaks the arm in Windup, got " .. sawWindup)
	T.note("duelinjury windup: " .. sawWindup .. " of 13 release timings met the break in Windup")
end)

T.test("duelinjury: with the grip on the left hand B can pick the sword up again and make only quick cuts", function()
	local rig = swordRig()
	local a, b = rig.pilots[1], rig.pilots[2]
	a.pitch = 0.0
	nearBreak(rig, 2, RIGHT_ARM)
	tap(a, 20)
	run(rig, 60)
	local fb = fighter(rig, 2)
	T.check(
		fb.hand.held == 0 and fb.injury:gripSide() == -1 and not fb.injury:canCommit() and fb.injury:canSwing(),
		"left-handed, no committed cut, can swing"
	)
	T.check(fb.swing.side == -1 and not fb.swing.allowCommitted and fb.swing.enabled, "the swing's limits follow")
	fighter(rig, 1).hand.held = 0 -- A's stand-in goes; the real sword lies near B
	T.check(itemOf(rig, SWORD).status ~= "Held", "the sword is loose")
	local from = b.seq
	plan(b, from + 120, { pickup = SWORD })
	hold(b, from + 150, 60) -- a long hold: with two arms it would become the committed cut
	for _ = 1, 260 do
		frame(rig)
	end
	T.check(fb.hand.held == SWORD and rig.session.items.holders["Sword"] == 2, "B holds the sword again: " .. rig.session.items.lastRefusal)
	T.check(
		fb.swing.swings == 1 and fb.swing.quick == 1 and fb.swing.committed == 0,
		"one swing, and a quick one: quick " .. fb.swing.quick .. " committed " .. fb.swing.committed
	)
end)

-- ---------------------------------------------------------------------------------------------------------
-- 5. Retrieval by the other client

T.test("duelinjury: A picks up the sword B dropped and cuts with it", function()
	local rig = swordRig()
	local a = rig.pilots[1]
	local fa, fb = fighter(rig, 1), fighter(rig, 2)
	a.pitch = 0.0
	nearBreak(rig, 2, RIGHT_ARM)
	tap(a, 20)
	run(rig, 60)
	T.check(fb.hand.held == 0 and itemOf(rig, SWORD).status ~= "Held", "B dropped the sword")
	fa.hand.held = 0 -- the stand-in goes; A fetches the real one
	fa.swing:cancel("test setup")
	local item = itemOf(rig, SWORD)
	local pressed = false
	local function gap(): Vector3
		local from = fa.controller:getState().position
		return Vector3.new(item.position.X - from.X, 0, item.position.Z - from.Z)
	end
	a.move = function(_: number): Vector3
		local d = gap()
		return if pressed or d.Magnitude < 1.5 then NONE else d.Unit
	end
	for _ = 1, 300 do
		frame(rig)
		if not pressed and item.status == "Grounded" and gap().Magnitude < 2.2 then
			pressed = true
			plan(a, a.seq + 4, { pickup = SWORD })
		end
	end
	T.check(
		pressed and fa.hand.held == SWORD and rig.session.items.holders["Sword"] == 1,
		"A holds the sword: " .. item.status .. ", " .. rig.session.items.lastRefusal
	)
	T.check(fb.hand.held == 0, "one owner")
	local swungBefore = fa.swing.swings
	local toB = (fb.controller:getState().position - fa.controller:getState().position) * Vector3.new(1, 0, 1)
	a.aim = toB.Unit
	a.pitch = 0.1
	tap(a, a.seq + 10)
	run(rig, 80)
	T.check(fa.swing.swings == swungBefore + 1, "A cuts with the retrieved sword")
	local mine = cutsOf(rig, 1)
	T.check(#mine >= 2, "that cut reached something: " .. #mine .. " contacts by A")
	T.note("duelinjury retrieval: A's second contact: " .. describe(mine[#mine]) .. " verdict " .. tostring(verdictOf(mine[#mine])))
end)

-- ---------------------------------------------------------------------------------------------------------
-- 6. Leg loss

T.test("duelinjury: one leg lost makes B hop: legMissing in the pose, speed about HopSpeed", function()
	local rig = legRig()
	local a, b = rig.pilots[1], rig.pilots[2]
	a.pitch = -1.2
	nearBreak(rig, 2, RIGHT_LEG)
	tap(a, 20)
	b.move = function(seq: number): Vector3
		return if seq >= 100 then Vector3.new(-1, 0, 0) else NONE
	end
	local peak = 0
	for _ = 1, 200 do
		frame(rig)
		peak = math.max(peak, if rig.frames > 60 then speedOf(rig, 2) else 0)
	end
	local fb = fighter(rig, 2)
	local state = fb.controller:getState()
	T.check(
		rig.session.hits[1] ~= nil and rig.session.hits[1].region == "RightLeg" and damageOf(rig.session.hits[1]).broke,
		"the right leg breaks"
	)
	T.check(state.legMissing[2] == true and state.legMissing[1] == false and fb.controller:legCount() == 1, "the controller has one leg")
	T.check(state.mode == "Upright" and not state.destroyed, "still on its feet")
	local pose = decodedPose(rig).fighters[2]
	T.check(
		pose.legMissing[2] == true and pose.legMissing[1] == false and pose.damage[RIGHT_LEG] == 4,
		"the pose carries legMissing and the damage"
	)
	T.check(peak <= Tuning.Injury.HopSpeed + 0.5, "speed capped near HopSpeed: peak " .. peak)
	T.check(peak > 1.5, "it does move (hops): peak " .. peak)
	T.note(string.format("duelinjury hop: peak speed %.2f (HopSpeed %.1f)", peak, Tuning.Injury.HopSpeed))
end)

T.test("duelinjury: two legs lost makes B crawl: slower, a light throw cap through DuelItems.charge, no swing", function()
	local rig = legRig()
	giveRock(rig, 2)
	local a, b = rig.pilots[1], rig.pilots[2]
	nearBreak(rig, 2, RIGHT_LEG)
	nearBreak(rig, 2, LEFT_LEG)
	tap(a, 20)
	tap(a, 100)
	plan(b, 10, { powerDown = true })
	b.move = function(seq: number): Vector3
		return if seq >= 160 then Vector3.new(-1, 0, 0) else NONE
	end
	for _ = 1, 100 do
		a.pitch = if rig.frames < 50 then -1.2 else -1.0
		frame(rig)
	end
	local fb = fighter(rig, 2)
	T.check(
		#cutsOf(rig, 1) == 2 and fb.injury:legs() == 0,
		"both legs are gone: " .. #cutsOf(rig, 1) .. " cuts, " .. fb.injury:legs() .. " legs"
	)
	T.check(
		fb.throwCap == Tuning.Injury.LightThrowCap and fb.injury:throwCap() == Tuning.Injury.LightThrowCap,
		"the throw cap is the light one"
	)
	T.check(fb.controller:legCount() == 0 and fb.controller:getState().mode == "Upright", "the controller crawls, on its feet")
	T.check(not fb.injury:canSwing() and not fb.injury:canCommit() and not fb.swing.enabled, "no swing")
	local peak = 0
	for _ = 1, 160 do
		frame(rig)
		peak = math.max(peak, speedOf(rig, 2))
	end
	T.check(peak <= Tuning.Injury.CrawlSpeed + 0.5 and peak > 0.5, "crawl speed: peak " .. peak)
	-- The charge is capped through DuelItems.charge, on the server's own hand.
	T.check(fb.hand.held == ROCK and fb.hand.mode == "Charging", "B is still charging the rock (it never let go): " .. fb.hand.mode)
	local def = DEFS[ROCK]
	local uncapped = DuelItems.charge(fb.hand, def)
	local capped = DuelItems.charge(fb.hand, def, fb.throwCap)
	T.check(uncapped > Tuning.Injury.LightThrowCap + 0.05, "setup: the held time is a full charge: " .. uncapped)
	T.check(math.abs(capped - Tuning.Injury.LightThrowCap) < 1e-9, "capped at LightThrowCap: " .. capped)
	-- Setting the power keeps the capped value.
	plan(b, b.seq + 6, { powerUp = true })
	run(rig, 10)
	T.check(fb.hand.mode == "Set" and fb.hand.setCharge <= Tuning.Injury.LightThrowCap + 1e-9, "Set at the cap: " .. fb.hand.setCharge)
	T.note(
		string.format(
			"duelinjury crawl: peak %.2f (CrawlSpeed %.1f), charge %.2f -> %.2f",
			peak,
			Tuning.Injury.CrawlSpeed,
			uncapped,
			capped
		)
	)
end)

T.test("duelinjury: a legless fighter with the sword does not swing", function()
	local rig = swordRig()
	local b = rig.pilots[2]
	local fb = fighter(rig, 2)
	setInjury(rig, 2, { 0, 0, 0, 0, 4, 4 })
	tap(b, 20)
	hold(b, 60, 40)
	run(rig, 120)
	T.check(fb.hand.held == SWORD, "B holds the sword")
	T.check(fb.swing.swings == 0 and fb.swing.phase == "Idle" and #cutsOf(rig, 2) == 0, "but no cut starts")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 7. An ordinary fall still recovers

T.test("duelinjury: an ordinary fall (no damage) still recovers to standing", function()
	local rig = faceToFace(4.0)
	local b = rig.pilots[2]
	for seq = 200, 1400, 15 do
		b.override[seq] = DuelNet.quantize(NONE, false, b.aim, b.pitch, true, nil)
	end
	run(rig, 20)
	Drive.knockOver(fighter(rig, 2).controller, Vector3.new(1, 0, 0))
	local sawFallen, stood = false, false
	for _ = 1, 600 do
		frame(rig)
		local mode = fighter(rig, 2).controller:getState().mode
		sawFallen = sawFallen or mode == "Fallen"
		if sawFallen and mode == "Upright" then
			stood = true
			break
		end
	end
	local fb = fighter(rig, 2)
	T.check(sawFallen, "B went down")
	T.check(stood and fb.controller:getState().destroyed == nil, "and got up, not destroyed")
	T.check(valuesLine(valuesOf(rig, 2)) == "0,0,0,0,0,0" and not fb.injury:destroyed(), "no damage")
	T.check(decodedPose(rig).fighters[2].destroyed == false, "the pose does not say destroyed")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 8. Terminal break and restore

local BACK_OFF_RECORDS = 18

T.test(
	"duelinjury: a head break destroys B: no more damage, no pickup or swing, the pose says destroyed; restored after DisabledResetTime",
	function()
		local rig = faceToFace(3.5)
		local rock = itemOf(rig, ROCK)
		rock.position = Vector3.new(-6.1, rock.position.Y, -6.0) -- lying at B's feet, never picked up by its record 1
		local a, b = rig.pilots[1], rig.pilots[2]
		nearBreak(rig, 2, LEFT_LEG)
		nearBreak(rig, 2, HEAD)
		a.pitch = -1.25 -- at -1.2 the solved arm now brings the cut onto B's hanging left hand first
		-- The leg is cut from close; before the head cut A backs off 1.5 studs, so the blade meets the head along its
		-- length rather than at the hilt (a contact nearer the grip than Tuning.Strike.HiltReach deals no damage).
		a.move = function(seq: number): Vector3
			return if seq >= 55 and seq < 55 + BACK_OFF_RECORDS then Vector3.new(0, 0, 1) else Vector3.new(0, 0, 0)
		end
		tap(a, 20)
		tap(a, 100)
		tap(a, 180)
		local messages: { DuelSession.Message } = {}
		runCollect(rig, 50, messages)
		local fb = fighter(rig, 2)
		T.check(fb.injury:isBroken("LeftLeg") and fb.controller:getState().legMissing[1] == true, "the left leg is gone first")
		a.pitch = 0.3 -- the head is lower on one leg: 0.5 now passes over it
		local backedOff = fighter(rig, 1).controller:getState().position
		-- One frame at a time: the swing's contact record is read the frame the head is hit.
		local headAlong = -1
		for _ = 1, 50 do
			runCollect(rig, 1, messages)
			local contact: any = fighter(rig, 1).swing.hit
			if headAlong < 0 and #rig.session.hits >= 2 and contact then
				headAlong = contact.along
			end
		end
		local headHit = rig.session.hits[2]
		-- The head cut comes after the back-off and meets the head along the blade, not at the hilt.
		T.check(headHit ~= nil and headHit.seq > 55 + BACK_OFF_RECORDS, "the head cut is after the back-off")
		T.check(
			headAlong >= Tuning.Strike.HiltReach and headHit ~= nil and headHit.result ~= "hilt",
			string.format("head contact along the blade: %.2f >= HiltReach %.2f", headAlong, Tuning.Strike.HiltReach)
		)
		T.note(
			string.format(
				"duelinjury head break: along %.2f (margin %.2f), A at z %.2f",
				headAlong,
				headAlong - Tuning.Strike.HiltReach,
				backedOff.Z
			)
		)
		T.check(
			headHit ~= nil and headHit.region == "Head" and damageOf(headHit).broke and damageOf(headHit).down,
			"the head breaks and the fight is over: " .. describe(headHit)
		)
		T.check(fb.injury:destroyed() and fb.controller:getState().destroyed ~= nil and fb.destroyedAt ~= nil, "B is destroyed")
		local destroyedAt = fb.destroyedAt :: number
		local pose = decodedPose(rig).fighters[2]
		T.check(pose.destroyed and pose.damage[HEAD] == 2 and pose.legMissing[1], "the pose carries destroyed, the head and the leg")
		local generation = fb.generation
		-- B presses to pick up and swings while destroyed; A cuts again.
		plan(b, b.seq + 5, { pickup = ROCK })
		plan(b, b.seq + 12, { throw = true })
		local frozen = valuesLine(valuesOf(rig, 2))
		runCollect(rig, 100, messages)
		for index = 3, #rig.session.hits do
			local hit = rig.session.hits[index]
			if hit.target == 2 then
				T.check(
					damageOf(hit).dealt == 0 and damageOf(hit).ignored ~= nil,
					"a later contact deals nothing: " .. tostring(damageOf(hit).ignored)
				)
			end
		end
		T.check(valuesLine(valuesOf(rig, 2)) == frozen, "no further damage: " .. frozen .. " -> " .. valuesLine(valuesOf(rig, 2)))
		T.check(
			fb.hand.held == 0 and itemOf(rig, ROCK).status == "Grounded" and rig.session.items.pickedUp == 1,
			"no pickup by the destroyed fighter: held "
				.. fb.hand.held
				.. " rock "
				.. itemOf(rig, ROCK).status
				.. " picked "
				.. rig.session.items.pickedUp
		)
		T.check(not fb.injury:canPickUp() and not fb.injury:canSwing() and fb.swing.swings == 0, "it cannot pick up or swing")
		-- The restore.
		local before = #messages
		runCollect(rig, 300, messages)
		T.check(rig.session.time - destroyedAt >= Tuning.Duel.DisabledResetTime, "five seconds have passed")
		T.check(not fb.injury:destroyed() and valuesLine(valuesOf(rig, 2)) == "0,0,0,0,0,0" and fb.destroyedAt == nil, "a fresh injury")
		local state = fb.controller:getState()
		T.check(state.destroyed == nil and state.legMissing[1] == false and state.legMissing[2] == false, "both legs are back")
		T.check(fb.generation > generation and fb.hand.held == 0 and fb.swing.phase == "Idle", "a new generation, empty hand, idle swing")
		T.check(fb.throwCap == 1 and fb.swing.enabled and fb.swing.allowCommitted and fb.swing.side == 1, "the limits are the whole body's")
		local correction: DuelSession.Message? = nil
		for index = before + 1, #messages do
			local m = messages[index]
			if m.kind == "correction" and m.to == 2 and m.rebase == true then
				correction = m
			end
		end
		T.check(correction ~= nil, "a rebase correction went to B")
		local snap = (correction :: DuelSession.Message).state :: any
		T.check(
			snap ~= nil and snap.destroyed == nil and snap.legMissing[1] == false and snap.legMissing[2] == false,
			"it carries the restored state"
		)
		local after = decodedPose(rig).fighters[2]
		T.check(after.destroyed == false and after.damage[HEAD] == 0 and after.legMissing[1] == false, "and the pose is whole again")
		T.note(string.format("duelinjury restore: destroyed at %.3f s, restored by %.3f s", destroyedAt, rig.session.time))
	end
)

T.test("duelinjury: with both arms gone a pickup press is refused (no hand)", function()
	local rig = newRig({ at(-6.5, -3.5, NORTH), at(-6.5, -7.0, SOUTH) })
	giveRock(rig, 2)
	setInjury(rig, 2, { 0, 0, 3, 3, 0, 0 })
	local fb = fighter(rig, 2)
	T.check(fb.injury:gripSide() == nil and not fb.injury:canPickUp(), "no grip side, no pickup")
	run(rig, 20)
	T.check(
		fb.hand.held == 0 and rig.session.items.lastRefusal == "no hand" and rig.session.items.refused >= 1,
		"refused: " .. rig.session.items.lastRefusal
	)
	T.check(itemOf(rig, ROCK).status == "Grounded", "the rock stays on the ground")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 9. The trade

-- B swings at A too (its aim toward A); A's records come late in one burst, so B's sweeps wait for A's pose.
local function tradeRun(tapB: number, pauseAt: number, pauseFor: number): (Rig, DuelSession.HitEvent?, DuelSession.HitEvent?)
	local rig = swordRig()
	local a, b = rig.pilots[1], rig.pilots[2]
	a.pitch = 0.0
	b.aim = Vector3.new(-3.2, 0, -2.4).Unit
	b.pitch = 0.1
	setInjury(rig, 2, { 0, 0, 0, 3, 0, 0 }) -- left-handed: B's body turns to A, and A's cut meets its left (holding) arm
	nearBreak(rig, 2, LEFT_ARM)
	tap(a, 40)
	tap(b, tapB)
	runWithBurst(rig, 140, 1, pauseAt, pauseFor, nil)
	local hitA, hitB = nil, nil
	for _, hit in rig.session.hits do
		if hit.attacker == 1 and hitA == nil then
			hitA = hit
		elseif hit.attacker == 2 and hitB == nil then
			hitB = hit
		end
	end
	return rig, hitA, hitB
end

T.test("duelinjury: a trade: B's pending sweep never lands after A's cut broke B's holding arm", function()
	local scanned, both, later = 0, 0, 0
	local lines: { string } = {}
	for tapB = 30, 62, 2 do
		for _, pause in { { 24, 8 }, { 28, 10 }, { 20, 14 } } do
			local rig, hitA, hitB = tradeRun(tapB, pause[1], pause[2])
			scanned += 1
			local broke = hitA ~= nil and hitA.damage ~= nil and (hitA.damage :: DuelSession.HitDamage).dropped == "Sword"
			if broke and hitB ~= nil then
				both += 1
				local fb = fighter(rig, 2)
				local a = hitA :: DuelSession.HitEvent
				local b = hitB :: DuelSession.HitEvent
				if b.time > a.time + 1e-9 then
					later += 1
					table.insert(
						lines,
						string.format(
							"tapB %d pause %d/%d: B's %s (verdict %s, swing %d) at t=%.4f, A's contact broke its arm at t=%.4f; B swings %d cancels %d; A hurt %s",
							tapB,
							pause[1],
							pause[2],
							describe(b),
							tostring(verdictOf(b)),
							b.swing,
							b.time,
							a.time,
							fb.swing.swings,
							fb.swing.cancels,
							valuesLine(valuesOf(rig, 1))
						)
					)
				end
			end
		end
	end
	T.note(
		string.format(
			"duelinjury trade: %d runs, %d where both published, %d where B's hit is later than A's contact",
			scanned,
			both,
			later
		)
	)
	for _, line in lines do
		T.note("duelinjury trade late: " .. line)
	end
	T.check(both >= 1, "the scan reaches a trade (both fighters publish a contact), got " .. both)
	T.check(
		later == 0,
		"B's sweep landing after A's contact broke its holding arm must not publish or damage A: " .. later .. " of " .. both .. " trades"
	)
end)

-- Terminal trade: B's head and torso are one point short of breaking; B aims at A. A (pitch 0.30) is delayed by a burst,
-- so B's cut waits for A's pose. Returns the rig and the hits in publication order.
local function terminalTrade(tapB: number, pauseAt: number, pauseFor: number): Rig
	local rig = swordRig(-0.5) -- 0.5 studs closer than the other sword rigs, so both blades reach (the head is hit by A's tip)
	local a, b = rig.pilots[1], rig.pilots[2]
	a.pitch = 0.30
	b.aim = (rig.session.spawns[1].position - rig.session.spawns[2].position).Unit
	b.pitch = 0.1
	nearBreak(rig, 2, HEAD)
	nearBreak(rig, 2, TORSO)
	tap(a, 40)
	tap(b, tapB)
	runWithBurst(rig, 80, 1, pauseAt, pauseFor, nil)
	return rig
end

local function hitLine(hit: DuelSession.HitEvent): string
	local d = hit.damage
	return string.format(
		"attacker %d record %d t=%.4f %s verdict %s%s%s",
		hit.attacker,
		hit.seq,
		hit.time,
		describe(hit),
		tostring(verdictOf(hit)),
		if d and d.broke then " broke" else "",
		if d and d.down then " DOWN" else ""
	)
end

T.test("duelinjury: a terminal hit on B's head: B's deferred cut after it never publishes or damages A", function()
	local rig = terminalTrade(44, 28, 10)
	local fb = fighter(rig, 2)
	local terminal: DuelSession.HitEvent? = nil
	for _, hit in rig.session.hits do
		T.note("duelinjury terminal: " .. hitLine(hit))
		if hit.attacker == 1 and hit.damage ~= nil and (hit.damage :: DuelSession.HitDamage).down and terminal == nil then
			terminal = hit
		end
	end
	T.note(
		string.format(
			"duelinjury terminal: B swing %s cancels %d lastEvent %q; A values %s; B values %s",
			fb.swing.phase,
			fb.swing.cancels,
			fb.swing.lastEvent,
			valuesLine(valuesOf(rig, 1)),
			valuesLine(valuesOf(rig, 2))
		)
	)
	T.check(terminal ~= nil, "A's cut breaks B's head and takes B down")
	local t = terminal :: DuelSession.HitEvent
	T.check(t.region == "Head" and damageOf(t).broke and damageOf(t).down, "the terminal hit is a head break: " .. describe(t))
	local late = 0
	for _, hit in cutsOf(rig, 2) do
		if hit.time > t.time + 1e-9 then
			late += 1
		end
	end
	T.check(late == 0, "no hit from B is published after A's terminal hit (t=" .. string.format("%.4f", t.time) .. "): " .. late)
	T.check(valuesLine(valuesOf(rig, 1)) == "0,0,0,0,0,0", "A is undamaged: " .. valuesLine(valuesOf(rig, 1)))
	T.check(
		fb.swing.phase == "Idle" and string.find(fb.swing.lastEvent, "disabled", 1, true) ~= nil,
		"B's swing ended, disabled: " .. fb.swing.phase .. " / " .. fb.swing.lastEvent
	)
end)

T.test("duelinjury: a trade at or before A's terminal hit still publishes B's cut and damages A exactly once", function()
	-- Scan B's tap record (an earlier tap lands B's cut at or before A's terminal contact).
	local scanned, kept = 0, 0
	for tapB = 30, 44, 2 do
		for _, pause in { { 28, 10 }, { 24, 8 } } do
			local rig = terminalTrade(tapB, pause[1], pause[2])
			scanned += 1
			local terminal: DuelSession.HitEvent? = nil
			for _, hit in rig.session.hits do
				if hit.attacker == 1 and hit.damage ~= nil and (hit.damage :: DuelSession.HitDamage).down and terminal == nil then
					terminal = hit
				end
			end
			if terminal == nil then
				continue
			end
			local t = terminal :: DuelSession.HitEvent
			local before: { DuelSession.HitEvent } = {}
			for _, hit in cutsOf(rig, 2) do
				if hit.time <= t.time + 1e-9 and hit.damage ~= nil and (hit.damage :: DuelSession.HitDamage).dealt > 0 then
					table.insert(before, hit)
				end
			end
			if #before == 0 then
				continue
			end
			kept += 1
			T.note(
				string.format(
					"duelinjury trade-kept: tapB %d pause %d/%d: A terminal t=%.4f, B %s",
					tapB,
					pause[1],
					pause[2],
					t.time,
					hitLine(before[1])
				)
			)
			T.check(#before == 1, "B's earlier contact publishes exactly once, got " .. #before)
			T.check(valuesLine(valuesOf(rig, 1)) ~= "0,0,0,0,0,0", "A took B's earlier contact: " .. valuesLine(valuesOf(rig, 1)))
		end
	end
	T.note(string.format("duelinjury trade-kept: %d runs, %d with a B contact at or before A's terminal hit", scanned, kept))
	T.check(kept >= 1, "the scan reaches a B contact at or before A's terminal hit, got " .. kept)
end)

T.test("duelinjury: grip loss still cancels the swing as 'arm lost' (not 'disabled')", function()
	local rig = swordGripCase(140)
	local fb = fighter(rig, 2)
	T.check(
		fb.swing.phase == "Idle" and string.find(fb.swing.lastEvent, "arm lost", 1, true) ~= nil,
		"grip path reason: " .. fb.swing.lastEvent
	)
	T.check(string.find(fb.swing.lastEvent, "disabled", 1, true) == nil, "not tagged disabled: " .. fb.swing.lastEvent)
end)

-- ---------------------------------------------------------------------------------------------------------
-- 10. Pose round trip; DuelInjury.fromDamage

T.test("duelinjury: damage values round-trip in the pose; fromDamage gives the same gripSide, legs and canCommit", function()
	local cases: { { values: { number }, grip: number?, legs: number, commit: boolean, destroyed: boolean } } = {
		{ values = { 0, 0, 0, 0, 0, 0 }, grip = 1, legs = 2, commit = true, destroyed = false },
		{ values = { 1, 2, 0, 0, 3, 0 }, grip = 1, legs = 2, commit = true, destroyed = false },
		{ values = { 0, 0, 0, 3, 0, 0 }, grip = -1, legs = 2, commit = false, destroyed = false },
		{ values = { 0, 0, 3, 0, 0, 4 }, grip = 1, legs = 1, commit = false, destroyed = false },
		{ values = { 0, 0, 3, 3, 4, 4 }, grip = nil, legs = 0, commit = false, destroyed = false },
		{ values = { 0, 3, 0, 0, 0, 0 }, grip = 1, legs = 2, commit = true, destroyed = true },
		{ values = { 2, 0, 0, 0, 4, 0 }, grip = 1, legs = 1, commit = false, destroyed = true },
	}
	for index, case in cases do
		local session = DuelSession.new(world, { at(-6.5, -3.5, NORTH), at(-6.5, -7.0, SOUTH) })
		session:join(1, "a")
		session:join(2, "b")
		session:drain()
		local fb = session.slots[2] :: DuelSession.Fighter
		fb.injury = DuelInjury.fromDamage(case.values)
		local pose = DuelNet.decodePose(DuelNet.encodePose(1, session:poseSources(), session:poseItems())) :: DuelNet.Pose
		local seen = pose.fighters[2].damage
		T.check(valuesLine(seen) == valuesLine(case.values), "case " .. index .. ": the damage round-trips: " .. valuesLine(seen))
		local rebuilt = DuelInjury.fromDamage(seen)
		T.check(rebuilt:gripSide() == case.grip and rebuilt:gripSide() == fb.injury:gripSide(), "case " .. index .. ": gripSide")
		T.check(rebuilt:legs() == case.legs and rebuilt:legs() == fb.injury:legs(), "case " .. index .. ": legs")
		T.check(rebuilt:canCommit() == case.commit and rebuilt:canCommit() == fb.injury:canCommit(), "case " .. index .. ": canCommit")
		T.check(
			rebuilt:destroyed() == case.destroyed and rebuilt:throwCap() == fb.injury:throwCap(),
			"case " .. index .. ": destroyed and throw cap"
		)
		T.check(valuesLine(rebuilt:values()) == valuesLine(case.values), "case " .. index .. ": values")
	end
	-- Out-of-range wire values are clamped to the thresholds.
	local clamped = DuelInjury.fromDamage({ 9, 9, 9, 9, 9, 9 })
	T.check(valuesLine(clamped:values()) == "2,3,3,3,4,4", "clamped: " .. valuesLine(clamped:values()))
	T.check(DuelNet.VERSION == 8, "wire version 8")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 11. Client prediction parity

T.test("duelinjury: DuelEdges.stepFighter with record.cap matches the server's charge for a legless fighter", function()
	local rig = newRig({ at(6.3, -1.8, NORTH), at(6.3, -6.0, SOUTH) })
	giveRock(rig, 2)
	local b = rig.pilots[2]
	local fb = fighter(rig, 2)
	setInjury(rig, 2, { 0, 0, 0, 0, 4, 4 })
	plan(b, 10, { powerDown = true })
	plan(b, 90, { powerUp = true })
	b.limit = 100
	run(rig, 80)
	T.check(
		fb.nextSeq > 100 and b.seq == 100 and fb.hand.held == ROCK and fb.hand.mode == "Set",
		"the server's B holds the rock with its power Set"
	)
	local function replay(cap: number?): DuelNet.Hand
		local hand = DuelItems.newHand()
		hand.held = ROCK
		local cut = Swing.new(nil)
		for seq = 2, 100 do
			DuelEdges.stepFighter(hand, cut, { tick = b.log[seq], dt = STEP, onFeet = true, waist = WAIST, cap = cap })
		end
		return hand
	end
	local capped = replay(fb.throwCap)
	local uncapped = replay(nil)
	T.check(
		math.abs(capped.setCharge - fb.hand.setCharge) < 1e-9 and capped.mode == fb.hand.mode,
		"capped replay equals the server: " .. capped.setCharge .. " vs " .. fb.hand.setCharge
	)
	T.check(fb.hand.setCharge <= Tuning.Injury.LightThrowCap + 1e-9, "the charge is the light cap")
	T.check(uncapped.setCharge > capped.setCharge + 0.1, "without the cap it would differ: " .. uncapped.setCharge)
	-- The predicted controller takes the same legs, as the client does at reconcile.
	local controller = Controller.new(world, Vector3.new(6.3, 0, -6.0), SOUTH)
	local prediction = Prediction.new(controller, 0, 1)
	T.check(prediction:mirrorInjury({ true, true }, false, nil), "the predicted legs are removed")
	T.check(controller:legCount() == 0 and not prediction:mirrorInjury({ true, true }, false, nil), "once")
end)
