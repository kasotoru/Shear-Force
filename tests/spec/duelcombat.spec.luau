--!strict
-- Pass 4 Phase 3 Phase A: authoritative sword contact between two fighters.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local DuelNet = require(Shared.DuelNet)
local DuelItems = require(Shared.DuelItems)
local DuelEdges = require(Shared.DuelEdges)
local DuelSession = require(Shared.DuelSession)
local DuelInjury = require(Shared.DuelInjury)
local Pickups = require(Shared.Pickups)
local Swing = require(Shared.Swing)

local FRAME = 1 / 60
local STEP = 1 / Tuning.Simulation.StepRate
local NONE = Vector3.new(0, 0, 0)
local NORTH, SOUTH = Vector3.new(0, 0, -1), Vector3.new(0, 0, 1)
local world = World.fromLayout(Tuning.Arena.Boxes)
local SWORD = 1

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

-- A hit with the fields that must not depend on the slot.
local function outcomeOf(hit: DuelSession.HitEvent?): string
	if hit == nil then
		return "none"
	end
	return string.format("%s|%s|%s|%s", tostring(hit.region), hit.part, hit.result, hit.cut)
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

-- ---------------------------------------------------------------------------------------------------------
-- Sword contact on the server

T.test("duelcombat: a quick tap and a committed hold both land, as their own cut", function()
	local rig = faceToFace(4.0)
	local a = rig.pilots[1]
	a.pitch = 0.2
	tap(a, 20)
	run(rig, 50)
	local hits = cutsOf(rig, 1)
	T.check(#hits == 1, "one hit from the tap: " .. #hits)
	T.check(hits[1].cut == "Quick" and hits[1].target == 2 and hits[1].region == "Head", "a quick cut on B's head: " .. describe(hits[1]))
	T.check(fighter(rig, 1).swing.swings == 1 and fighter(rig, 1).swing.quick == 1, "one quick swing")
	T.check(#cutsOf(rig, 2) == 0, "B did not hit A")

	local rig2 = faceToFace(3.5)
	local a2 = rig2.pilots[1]
	a2.pitch = 0.2
	hold(a2, 20, 50)
	run(rig2, 80)
	local hits2 = cutsOf(rig2, 1)
	T.check(#hits2 == 1 and hits2[1].cut == "Committed" and hits2[1].target == 2, "a committed cut on B: " .. describe(hits2[1]))
	T.check(fighter(rig2, 1).swing.committed == 1 and fighter(rig2, 1).swing.quick == 0, "one committed swing")
	T.note("duelcombat: tap -> " .. describe(hits[1]) .. "; hold -> " .. describe(hits2[1]))
end)

T.test("duelcombat: a moving opponent is hit where it is when the blade gets there", function()
	local points: { Vector3 } = {}
	for _, r in { 10, 30, 50 } do
		local rig = newRig({ at(-6.5, -3.5, NORTH), at(-2.5, -7.0, SOUTH) })
		rig.pilots[1].pitch = 0.2
		rig.pilots[2].move = function(seq: number): Vector3
			return if seq >= 5 then Vector3.new(-1, 0, 0) else NONE
		end
		tap(rig.pilots[1], r)
		run(rig, 70)
		local hits = cutsOf(rig, 1)
		T.check(#hits == 1 and hits[1].target == 2 and hits[1].region ~= nil, "swing at record " .. r .. " hit B: " .. describe(hits[1]))
		table.insert(points, hits[1].point)
	end
	T.check(points[1].X > points[2].X + 1 and points[2].X > points[3].X + 1, "the contact moves west with B as the swing is later")
	T.note(string.format("duelcombat: contact x %.2f, %.2f, %.2f for swings at records 10, 30, 50", points[1].X, points[2].X, points[3].X))
	-- Late enough, B has walked out of reach.
	local rig = newRig({ at(-6.5, -3.5, NORTH), at(-2.5, -7.0, SOUTH) })
	rig.pilots[1].pitch = 0.2
	rig.pilots[2].move = function(seq: number): Vector3
		return if seq >= 5 then Vector3.new(-1, 0, 0) else NONE
	end
	tap(rig.pilots[1], 80)
	run(rig, 80)
	T.check(#rig.session.hits == 0, "a swing at B's old place hits nothing: " .. describe(rig.session.hits[1]))
end)

T.test("duelcombat: high and low aim reach different regions", function()
	local function aimed(pitch: number): DuelSession.HitEvent?
		local rig = faceToFace(4.0)
		rig.pilots[1].pitch = pitch
		tap(rig.pilots[1], 20)
		run(rig, 50)
		return rig.session.hits[1]
	end
	local high, low = aimed(0.5), aimed(-1.2)
	T.check(high ~= nil and low ~= nil, "both cuts land")
	T.check((high :: DuelSession.HitEvent).region == "Head", "high aim: " .. describe(high))
	T.check((low :: DuelSession.HitEvent).region == "LeftLeg", "low aim: " .. describe(low))
	T.check((high :: DuelSession.HitEvent).target == 2 and (low :: DuelSession.HitEvent).target == 2, "both on B")
	T.check((high :: DuelSession.HitEvent).point.Y > (low :: DuelSession.HitEvent).point.Y + 4, "the contacts are at different heights")
end)

T.test("duelcombat: the crate intercepts a cut; the same cut aimed higher passes over it", function()
	local function cut(pitch: number): Rig
		local rig = newRig({ at(1.0, 2.6, NORTH), at(1.2, -1.5, SOUTH) })
		rig.pilots[1].pitch = pitch
		tap(rig.pilots[1], 20)
		run(rig, 50)
		return rig
	end
	local over = cut(-1.0)
	T.check(
		over.session.hits[1] ~= nil and over.session.hits[1].target == 2,
		"aimed lower, over the crate, B's leg: " .. describe(over.session.hits[1])
	)
	local stopped = cut(-1.3)
	local hit = stopped.session.hits[1]
	T.check(hit ~= nil and hit.region == nil and hit.part == "Crate" and hit.target == 0, "the crate stops it: " .. describe(hit))
	T.check(fighter(stopped, 1).swing.outcome == "stopped by Crate", "the outcome names the box: " .. fighter(stopped, 1).swing.outcome)
	for _, event in stopped.session.hits do
		T.check(event.target ~= 2, "B was not hit")
	end
	T.check(fighter(stopped, 1).lastHit ~= nil and (fighter(stopped, 1).lastHit :: DuelNet.HitCue).part == "Crate", "the cue says Crate")
end)

T.test("duelcombat: an arm in front of the torso takes the blade first", function()
	-- A stands south-east of B, aiming at it; B's left arm hangs between A and B's torso.
	local off = Vector3.new(math.cos(math.rad(60)) * 3.5, 0, math.sin(math.rad(60)) * 3.5)
	local rig = newRig({ at(-6.5 + off.X, -6.5 + off.Z, (-off).Unit), at(-6.5, -6.5, SOUTH) })
	rig.pilots[1].pitch = 0.05
	tap(rig.pilots[1], 20)
	run(rig, 50)
	local hit = rig.session.hits[1]
	T.check(hit ~= nil and hit.region == "LeftArm" and hit.target == 2, "the arm, not the torso: " .. describe(hit))
	-- The torso is behind it: farther from A than the contact.
	local source = fighter(rig, 1).controller:getState().position
	local planar = Vector3.new(1, 0, 1)
	local sawTorso = false
	for _, box in rig.session:bodyBoxes(2) do
		if box.name == "Torso" then
			sawTorso = true
			local toTorso = ((box.center - source) * planar).Magnitude
			local toContact = (((hit :: DuelSession.HitEvent).point - source) * planar).Magnitude
			T.check(toTorso > toContact, "the torso lies beyond the contact")
		end
	end
	T.check(sawTorso, "found B's torso box")
	-- From the front the same cut reaches the torso.
	local front = faceToFace(3.5)
	front.pilots[1].pitch = 0.1
	tap(front.pilots[1], 20)
	run(front, 50)
	T.check(front.session.hits[1] ~= nil and front.session.hits[1].region == "Torso", "from the front: " .. describe(front.session.hits[1]))
end)

T.test("duelcombat: one outcome per swing; a second swing is a second outcome", function()
	local rig = faceToFace(3.5)
	local a = rig.pilots[1]
	a.pitch = 0.2
	tap(a, 20)
	run(rig, 30)
	T.check(#rig.session.hits == 1, "one contact within the swing")
	run(rig, 60) -- recovery and well past: nothing more
	T.check(#rig.session.hits == 1 and fighter(rig, 1).swing.hits == 1, "still one")
	local swingAfter = fighter(rig, 1).swing
	T.check(swingAfter.phase == "Idle" and swingAfter.swings == 1, "back to Idle after one swing")
	-- Pass 4 Task 1: the first clean cut broke B's head and destroyed it. This test counts outcomes, not damage: B is put
	-- back (a fresh DuelInjury, the controller at its spawn) so the second swing meets the same body.
	local victim = fighter(rig, 2)
	victim.injury = DuelInjury.new()
	victim.destroyedAt = nil
	victim.controller:reset()
	victim.bodyBoxes = nil
	tap(a, a.seq + 10)
	run(rig, 50)
	local hits = rig.session.hits
	T.check(#hits == 2 and hits[1].swing == 1 and hits[2].swing == 2 and hits[2].serial == 2, "the second swing is the second outcome")
	T.check(
		#hits == 2 and hits[1].serial == 1 and (fighter(rig, 1).lastHit :: DuelNet.HitCue).serial == 2,
		"serials rise by one per outcome"
	)
end)

T.test("duelcombat: a duplicated or replayed packet cannot make a second swing or hit", function()
	local rig = faceToFace(3.5)
	local a = rig.pilots[1]
	a.pitch = 0.2
	tap(a, 20)
	a.paused = true
	local ticks = {}
	for seq = 1, 24 do
		table.insert(ticks, recordOf(a, seq))
	end
	local packet: DuelNet.InputPacket = { first = 1, ticks = ticks, ack = 0, hand = HOLD }
	local decoded = DuelNet.decodeInput(DuelNet.encodeInput(packet)) :: DuelNet.InputPacket
	T.check(rig.session:receive(1, decoded), "taken")
	T.check(rig.session:receive(1, decoded), "the same packet again, before it is stepped")
	a.seq = 24
	local b = rig.pilots[2]
	for _ = 1, 40 do
		sendRecords(rig, b, 2)
		rig.session:step(FRAME)
		rig.session:receive(1, decoded) -- and again, every frame, while it steps and after
	end
	local f = fighter(rig, 1)
	T.check(f.swing.swings == 1 and #rig.session.hits == 1, "one swing and one hit: " .. f.swing.swings .. ", " .. #rig.session.hits)
	T.check(f.duplicates >= 20, "the repeats counted as duplicates: " .. f.duplicates)
	-- A packet reaching back over stepped records (a stale resend with the click) changes nothing either.
	local old =
		DuelNet.decodeInput(DuelNet.encodeInput({ first = 10, ticks = { table.unpack(ticks, 10, 24) }, ack = 0 })) :: DuelNet.InputPacket
	rig.session:receive(1, old)
	run(rig, 10)
	T.check(f.swing.swings == 1 and #rig.session.hits == 1, "a late resend adds nothing")
end)

T.test("duelcombat: a click with a power set throws once and never swings; a power press is refused mid-swing", function()
	local rig = faceToFace(3.5)
	local a = rig.pilots[1]
	a.pitch = 0.2
	plan(a, 10, { powerDown = true })
	plan(a, 11, { powerUp = true })
	tap(a, 30) -- down: a THROW (the power is set); its up does nothing
	run(rig, 40)
	local f = fighter(rig, 1)
	local sword = rig.session.items:itemAt(SWORD) :: Pickups.Item
	T.check(sword.throws == 1 and f.hand.held == 0, "the sword was thrown once")
	T.check(f.swing.swings == 0 and f.swing.phase == "Idle" and #rig.session.hits == 0, "no cut started or landed")

	-- The reverse: a swing under way refuses the power press, and it works again once the swing is over.
	local rig2 = faceToFace(3.5)
	local b = rig2.pilots[1]
	b.pitch = 0.2
	plan(b, 20, { throw = true })
	plan(b, 24, { powerDown = true }) -- while Held
	plan(b, 26, { primaryUp = true })
	plan(b, 30, { powerDown = true }) -- Windup/Active
	run(rig2, 10)
	local fb = fighter(rig2, 1)
	T.check(fb.hand.mode == "Idle" and fb.swing:busy(), "power refused while the swing is under way: " .. fb.hand.mode)
	run(rig2, 60)
	T.check(not fb.swing:busy() and fb.hand.held == SWORD and fb.hand.mode == "Idle", "the swing ended, the sword is still held")
	plan(b, b.seq + 5, { powerDown = true })
	run(rig2, 10)
	T.check(fb.hand.mode == "Charging", "a power press after the swing works")

	-- Left down and the power press in the SAME record: the power starts, then the click throws at once; no cut.
	local rig3 = faceToFace(3.5)
	local c = rig3.pilots[1]
	plan(c, 20, { powerDown = true, throw = true })
	run(rig3, 20)
	T.check(fighter(rig3, 1).swing.swings == 0 and fighter(rig3, 1).swing.phase == "Idle", "no cut from a record that also starts a power")
end)

T.test(
	"duelcombat: a swing cancel calls off a swing still Held; after the release the cut is committed and the bit does nothing",
	function()
		local rig = faceToFace(3.5)
		local a = rig.pilots[1]
		a.pitch = 0.2
		plan(a, 20, { throw = true })
		plan(a, 30, { swingCancel = true }) -- still Held
		plan(a, 40, { primaryUp = true })
		run(rig, 40)
		local f = fighter(rig, 1)
		T.check(f.swing.phase == "Idle" and f.swing.swings == 0 and f.swing.cancels == 1, "cancelled while drawn")
		T.check(#rig.session.hits == 0, "no contact")
		-- Phase 7: a cancel bit in the Windup (a tap, then the bit) is ignored: the release was the commitment point.
		local rig2 = faceToFace(3.5)
		local b = rig2.pilots[1]
		b.pitch = 0.2
		tap(b, 20)
		plan(b, 22, { swingCancel = true })
		run(rig2, 40)
		local fb = fighter(rig2, 1)
		T.check(
			fb.swing.swings == 1 and fb.swing.cancels == 0 and #rig2.session.hits == 1,
			"a cancel in the windup is ignored: the cut goes"
		)
		-- Cancel after contact is harmless: the cut already happened once.
		local rig3 = faceToFace(3.5)
		local c = rig3.pilots[1]
		c.pitch = 0.2
		tap(c, 20)
		plan(c, 55, { swingCancel = true }) -- in the recovery after the contact
		run(rig3, 40)
		T.check(#rig3.session.hits == 1, "one hit, cancel or no cancel")
	end
)

-- ---------------------------------------------------------------------------------------------------------
-- Consistent simulation time, and slot symmetry

-- Run `frames`, delaying pilot `slot`'s records for `pauseFor` frames from frame `pauseAt`: they then arrive in one burst
-- (bounded by the 24-record batch), so the server steps them several to an update.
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

T.test("duelcombat: a fighter catching up several queued records in one update gets the outcome smooth delivery gives", function()
	local smooth = movingRig()
	run(smooth, 70)
	local reference = smooth.session.hits[1]
	T.check(reference ~= nil and reference.target == 2, "setup: the smooth swing hits B: " .. describe(reference))
	for _, pauseFor in { 3, 6, 9 } do
		local rig = movingRig()
		runWithBurst(rig, 70, 1, 24, pauseFor) -- A's records 47..: held back through the cut's active window
		local hit = rig.session.hits[1]
		T.check(#rig.session.hits == 1 and hit ~= nil, "a burst of " .. pauseFor .. " frames still gives one hit")
		T.check(
			outcomeOf(hit) == outcomeOf(reference) and hit.target == reference.target,
			"same outcome: " .. describe(hit) .. " vs " .. describe(reference)
		)
		T.check(hit.seq == reference.seq, "at the same record of A: " .. hit.seq .. " vs " .. reference.seq)
		T.note(
			string.format(
				"burst %d frames: seq %d vs %d, point gap %.3f studs, time %.4f vs %.4f, %s",
				pauseFor,
				hit.seq,
				reference.seq,
				(hit.point - reference.point).Magnitude,
				hit.time,
				reference.time,
				describe(hit)
			)
		)
		-- The other fighter's boxes come from its box history at each catch-up step's timestamp (DuelSession), so any burst
		-- within MaxLead gives the contact at the same point as smooth delivery.
		local gap = (hit.point - reference.point).Magnitude
		T.check(gap < 1e-3, "at the same point to " .. gap)
		T.check(
			math.abs(hit.time - reference.time) < 3 * FRAME,
			string.format("at about the same simulation time %.3f vs %.3f", hit.time, reference.time)
		)
	end
	-- Both fighters catching up together agrees too (every fighter due at a timestamp steps before any blade sweeps).
	local both = movingRig()
	for f = 1, 70 do
		local burst = f == 33
		for _, p in both.pilots do
			if not (f >= 24 and f < 33) then
				sendRecords(both, p, if burst then 2 * 10 else 2)
			end
		end
		both.session:step(FRAME)
		both.session:drain()
	end
	local hit = both.session.hits[1]
	T.check(hit ~= nil and outcomeOf(hit) == outcomeOf(reference) and hit.target == reference.target, "both caught up: " .. describe(hit))
end)

-- Pass 4 Phase A follow-up: the contact must not depend on when a fighter's records arrive.
local function contactLine(label: string, hit: DuelSession.HitEvent?, reference: DuelSession.HitEvent?): string
	if hit == nil then
		return label .. ": hits=0"
	end
	local gap = if reference then (hit.point - reference.point).Magnitude else 0
	return string.format(
		"%s: attacker record %d, target %d, region %s (%s), result %s, cut %s, point (%.3f, %.3f, %.3f), time %.4f, point gap vs smooth %.4f",
		label,
		hit.seq,
		hit.target,
		tostring(hit.region),
		hit.part,
		hit.result,
		hit.cut,
		hit.point.X,
		hit.point.Y,
		hit.point.Z,
		hit.time,
		gap
	)
end

local function verdictOf(hit: DuelSession.HitEvent?): any
	return if hit then (hit :: any).verdict else nil
end

local function pendingOf(rig: Rig, slot: number): number
	return (DuelSession :: any).pendingCount(rig.session, slot) :: number
end

local function bothBurst(): Rig
	local both = movingRig()
	for f = 1, 70 do
		local burst = f == 33
		for _, p in both.pilots do
			if not (f >= 24 and f < 33) then
				sendRecords(both, p, if burst then 2 * 10 else 2)
			end
		end
		both.session:step(FRAME)
		both.session:drain()
	end
	return both
end

-- One whole run with a cue watcher on the attacker (slot 1): counts distinct lastHit serials, and notes any cue that shows
-- while a verdict is still pending (a provisional cue) or before the hit log has the matching event.
type Watched = { rig: Rig, cues: number, early: number, last: DuelNet.HitCue? }

local function cueWatcher(rig: Rig): (Watched, () -> ())
	local w: Watched = { rig = rig, cues = 0, early = 0, last = nil }
	local seen = 0
	local function sample()
		local cue = fighter(rig, 1).lastHit
		if cue ~= nil and cue.serial ~= seen then
			seen = cue.serial
			w.cues += 1
			w.last = cue
			if #rig.session.hits < w.cues then
				w.early += 1
			end
		end
		if pendingOf(rig, 1) > 0 and #rig.session.hits == 0 and cue ~= nil then
			w.early += 1
		end
	end
	return w, sample
end

local function watched(rig: Rig, slot: number?, pauseAt: number?, pauseFor: number?): Watched
	local w, sample = cueWatcher(rig)
	if slot then
		runWithBurst(rig, 70, slot, pauseAt :: number, pauseFor :: number, sample)
	else
		for _ = 1, 70 do
			frame(rig)
			sample()
		end
	end
	return w
end

T.test("duelcombat: a late defender gets the contact smooth delivery gives (target, region, glance, record, point)", function()
	local smooth = movingRig()
	run(smooth, 70)
	local reference = smooth.session.hits[1]
	T.check(#smooth.session.hits == 1 and reference ~= nil, "setup: smooth delivery gives one hit")
	-- The baseline: one Quick torso glance on attacker record 63 (62 before the Phase 9 pose pass: the cut's plane is flatter,
	-- so the blade meets the walking B one record later). The press is record 40, the release 41: Active runs from record
	-- 41 + Windup to 41 + Windup + Active (about 53 to 67), and the contact lies inside it, 10 records after it opens.
	T.check(reference.target == 2 and reference.cut == "Quick", "baseline: a Quick cut on B: " .. describe(reference))
	T.check(tostring(reference.region) == "Torso" and reference.result == "glance", "baseline: a torso glance: " .. describe(reference))
	local activeFrom = 41 + math.floor(Tuning.Swing.Quick.Windup * Tuning.Simulation.StepRate + 0.5)
	local activeTo = activeFrom + math.ceil(Tuning.Swing.Quick.Active * Tuning.Simulation.StepRate)
	T.check(
		reference.seq >= activeFrom and reference.seq <= activeTo,
		"baseline: the contact is inside Active, records " .. activeFrom .. " to " .. activeTo
	)
	T.check(reference.seq == 63, "baseline: attacker record 63, got " .. reference.seq)
	T.note("duelcombat late-defender: hits=" .. #smooth.session.hits .. " " .. contactLine("smooth", reference, nil))

	local late = movingRig()
	runWithBurst(late, 70, 2, 24, 9) -- only the defender (slot 2) is held back; A's input stays smooth
	local hit = late.session.hits[1]
	T.check(#late.session.hits == 1 and hit ~= nil, "the delayed defender still gives exactly one result per swing")
	T.note("duelcombat late-defender: hits=" .. #late.session.hits .. " " .. contactLine("defender late 9", hit, reference))
	T.check(hit.target == reference.target, "late defender: same target")
	T.check(tostring(hit.region) == tostring(reference.region), "late defender: same region")
	T.check(hit.result == reference.result, "late defender: same clean/glance result")
	T.check(hit.cut == reference.cut, "late defender: same cut")
	T.check(hit.seq == reference.seq, "late defender: same attacker record")
	T.check((hit.point - reference.point).Magnitude < 1e-3, "late defender: same contact point")

	-- Both fighters catching up together agrees too.
	local both = bothBurst()
	T.note("duelcombat late-defender: hits=" .. #both.session.hits .. " " .. contactLine("both burst", both.session.hits[1], reference))
	local bh = both.session.hits[1]
	T.check(#both.session.hits == 1 and bh ~= nil, "both burst: one hit")
	T.check(bh.target == reference.target and tostring(bh.region) == tostring(reference.region), "both burst: same target and region")
	T.check(bh.result == reference.result and bh.seq == reference.seq, "both burst: same result and record")
	T.check((bh.point - reference.point).Magnitude < 1e-3, "both burst: same contact point")

	-- A longer stale defender: at most one hit, never a provisional (non-final) one.
	for _, pauseFor in { 18, 30 } do
		local stale = movingRig()
		runWithBurst(stale, 70, 2, 24, pauseFor)
		T.note(
			"duelcombat late-defender: hits="
				.. #stale.session.hits
				.. " "
				.. contactLine("defender stale " .. pauseFor, stale.session.hits[1], reference)
		)
		T.check(#stale.session.hits <= 1, "stale " .. pauseFor .. ": at most one hit")
		local sh = stale.session.hits[1]
		if sh ~= nil then
			T.check(
				verdictOf(sh) ~= "immediate",
				"stale " .. pauseFor .. ": not judged as if the pose were current: " .. tostring(verdictOf(sh))
			)
		end
	end
end)

-- Pass 4 Phase A follow-up, split catch-up: a defender's catch-up split across updates must match smooth delivery.

type Stepped = { frame: number, time: number, stepCount: number, from: number, to: number } -- defender records stepped in a frame

-- Pilot `slot` sends 2 records a frame, nothing for `pauseFor` frames from `pauseAt`, then `sizes[k]` records on the k-th
-- frame after the pause (2 again once `sizes` runs out). `resend` = { atK, count }: on that k-th frame the pilot first
-- rewinds `count` records, so the duplicates ride along through the codec. Returns what the defender stepped per frame.
local function runWithSplit(
	rig: Rig,
	frames: number,
	slot: number,
	pauseAt: number,
	pauseFor: number,
	sizes: { number },
	resend: { atK: number, count: number }?,
	onFrame: (() -> ())?
): { Stepped }
	local p = rig.pilots[slot]
	local steps: { Stepped } = {}
	for f = 1, frames do
		local k = f - (pauseAt + pauseFor) + 1
		for _, other in rig.pilots do
			if other ~= p or f < pauseAt then
				sendRecords(rig, other, 2)
			elseif k >= 1 then
				local count = sizes[k] or 2
				if resend and resend.atK == k then
					other.seq -= resend.count
					count += resend.count
				end
				sendRecords(rig, other, count)
			end
		end
		local fi = fighter(rig, slot)
		local before = fi.nextSeq
		rig.session:step(FRAME)
		rig.session:drain()
		rig.frames += 1
		if onFrame then
			onFrame()
		end
		if fi.nextSeq ~= before then
			table.insert(
				steps,
				{ frame = f, time = rig.session.time, stepCount = rig.session.stepCount, from = before, to = fi.nextSeq - 1 }
			)
		end
	end
	return steps
end

-- Which update stepped each of records 44..70 of the defender, as one line.
local function steppedLine(label: string, steps: { Stepped }): string
	local parts = {}
	for _, s in steps do
		if s.to >= 44 and s.from <= 70 then
			table.insert(
				parts,
				string.format("f%d(u%d t=%.4f):%d-%d", s.frame, s.stepCount, s.time, math.max(s.from, 44), math.min(s.to, 70))
			)
		end
	end
	return "duelcombat split stepping " .. label .. ": " .. table.concat(parts, " ")
end

local function splitLine(label: string, rig: Rig, reference: DuelSession.HitEvent): string
	local hit = rig.session.hits[1]
	local x: any = hit
	return string.format(
		"%s | verdict %s poseTime %s poseSeq %s resolved %s",
		contactLine(label, hit, reference),
		tostring(x and x.verdict),
		if x and x.poseTime then string.format("%.4f", x.poseTime) else "nil",
		tostring(x and x.poseSeq),
		tostring(x and x.resolved)
	)
end

T.test("duelcombat: a defender's catch-up split across updates matches smooth delivery", function()
	local smooth = movingRig()
	local smoothSteps = runWithSplit(smooth, 70, 2, 100, 0, {}) -- never paused
	local reference = smooth.session.hits[1]
	T.check(#smooth.session.hits == 1 and reference ~= nil, "setup: smooth delivery gives one hit")
	T.check(
		reference.target == 2 and reference.cut == "Quick" and tostring(reference.region) == "Torso" and reference.result == "glance",
		"baseline: a Quick torso glance: " .. describe(reference)
	)
	local activeFrom = 41 + math.floor(Tuning.Swing.Quick.Windup * Tuning.Simulation.StepRate + 0.5)
	local activeTo = activeFrom + math.ceil(Tuning.Swing.Quick.Active * Tuning.Simulation.StepRate)
	T.check(
		reference.seq >= activeFrom and reference.seq <= activeTo,
		"baseline: the contact is inside Active, records " .. activeFrom .. " to " .. activeTo
	)
	T.check(reference.seq == 63, "baseline: attacker record 63, got " .. reference.seq)
	T.note(splitLine("smooth", smooth, reference))
	T.note(steppedLine("smooth", smoothSteps))

	-- Seq check: with the pause from frame 24 the defender has sent 46 records, so frame 33 starts at 47.
	local probe = movingRig()
	runWithSplit(probe, 32, 2, 24, 9, { 2, 20 })
	T.check(probe.pilots[2].seq == 46, "defender seq before frame 33 is 46, got " .. probe.pilots[2].seq)

	local runs: { { label: string, sizes: { number }, resend: { atK: number, count: number }? } } = {
		{ label = "split 2/20", sizes = { 2, 20 } },
		{ label = "split 6/16", sizes = { 6, 16 } },
		{ label = "overlap 2/22 (47-48 resent)", sizes = { 2, 20 }, resend = { atK = 2, count = 2 } },
	}
	for _, spec in runs do
		local rig = movingRig()
		local w, sample = cueWatcher(rig)
		local steps = runWithSplit(rig, 70, 2, 24, 9, spec.sizes, spec.resend, sample)
		T.check(rig.pilots[2].seq == 140, spec.label .. ": defender ends at record " .. rig.pilots[2].seq)
		local hit = rig.session.hits[1]
		T.note(splitLine(spec.label, rig, reference))
		T.note(steppedLine(spec.label, steps))
		T.check(#rig.session.hits == 1 and hit ~= nil, spec.label .. ": exactly one hit per swing, got " .. #rig.session.hits)
		if hit == nil then
			continue
		end
		local x: any = hit
		local ref: any = reference
		T.check(hit.target == reference.target, spec.label .. ": same target as smooth: " .. describe(hit))
		T.check(tostring(hit.region) == tostring(reference.region), spec.label .. ": same region as smooth: " .. describe(hit))
		T.check(hit.result == reference.result, spec.label .. ": same clean/glance result as smooth: " .. describe(hit))
		T.check(hit.cut == reference.cut, spec.label .. ": same cut as smooth: " .. hit.cut)
		T.check(hit.seq == reference.seq, spec.label .. ": same attacker record as smooth: " .. hit.seq .. " vs " .. reference.seq)
		T.check(
			(hit.point - reference.point).Magnitude < 1e-3,
			spec.label .. ": contact point within 0.001 studs of smooth: " .. describe(hit)
		)
		T.check(
			x.poseSeq == ref.poseSeq,
			spec.label .. ": selected defender record matches smooth: " .. tostring(x.poseSeq) .. " vs " .. tostring(ref.poseSeq)
		)
		T.check(
			x.poseTime ~= nil and ref.poseTime ~= nil and math.abs(x.poseTime - ref.poseTime) < 1e-9,
			spec.label .. ": judged on the same pose time as smooth: " .. tostring(x.poseTime) .. " vs " .. tostring(ref.poseTime)
		)
		T.check(w.cues == 1, spec.label .. ": one cue per cut, got " .. w.cues)
		T.check(w.early == 0, spec.label .. ": no provisional cue, got " .. w.early)
		T.check(
			(rig.session :: any).timelineBreaks == 0,
			spec.label .. ": no forced timeline re-anchor, got " .. tostring((rig.session :: any).timelineBreaks)
		)
	end
end)

T.test("duelcombat: a defender that starts sending late, then catches up in a split, still gets one contact and no early cue", function()
	-- The defender is silent for the first 6 frames, then 2 + 14 records, then steady: a different start than the attacker.
	local rig = movingRig()
	local w, sample = cueWatcher(rig)
	runWithSplit(rig, 70, 2, 1, 6, { 2, 14 }, nil, sample)
	T.check(#rig.session.hits == 1, "late-start split: exactly one hit per swing, got " .. #rig.session.hits)
	T.check(w.cues == 1, "late-start split: exactly one cue, got " .. w.cues)
	T.check(
		(rig.session :: any).timelineBreaks == 0,
		"late-start split: no forced timeline re-anchor, got " .. tostring((rig.session :: any).timelineBreaks)
	)
	T.check(w.early == 0, "late-start split: no provisional cue, got " .. w.early)
	T.check(pendingOf(rig, 1) == 0, "late-start split: nothing left pending")
end)

T.test("duelcombat: a sweep is never judged on the defender's pose one step earlier", function()
	local smooth = movingRig()
	run(smooth, 70)
	for _, hit in smooth.session.hits do
		T.check(verdictOf(hit) == "immediate", "smooth delivery: every verdict is immediate, got " .. tostring(verdictOf(hit)))
		if hit.target ~= 0 then
			T.check(math.abs((hit :: any).poseTime - hit.time) < 1e-9, "smooth: judged on the pose at t")
		end
	end
	for burst = 1, 12 do
		local rig = movingRig()
		runWithBurst(rig, 70, 2, 24, burst)
		for _, hit in rig.session.hits do
			local verdict = verdictOf(hit)
			if hit.target ~= 0 and (verdict == "deferred" or verdict == "immediate") then
				local poseTime = (hit :: any).poseTime
				T.check(
					poseTime ~= nil and math.abs(poseTime - hit.time) < 1e-9,
					string.format("burst %d: judged on pose %s, sweep t %.5f (%s)", burst, tostring(poseTime), hit.time, tostring(verdict))
				)
			end
		end
		T.check(#rig.session.hits <= 1, "burst " .. burst .. ": one result at most")
		if burst == 9 then
			T.check(
				verdictOf(rig.session.hits[1]) == "deferred",
				"late 9: the verdict waited for the defender: " .. tostring(verdictOf(rig.session.hits[1]))
			)
		end
	end
end)

T.test("duelcombat: a stale defender is force-resolved at the deadline, deterministically", function()
	local function once(): Rig
		local rig = movingRig()
		rig.session.contactDeadline = 3 * STEP
		runWithBurst(rig, 70, 2, 24, 9)
		return rig
	end
	local a, b = once(), once()
	T.check(#a.session.hits == 1 and #b.session.hits == 1, "one hit each run")
	local ha, hb = a.session.hits[1], b.session.hits[1]
	T.check(verdictOf(ha) == "deadline" and verdictOf(hb) == "deadline", "verdict deadline: " .. tostring(verdictOf(ha)))
	T.check(
		ha.target == hb.target and tostring(ha.region) == tostring(hb.region) and ha.result == hb.result and ha.seq == hb.seq,
		"same outcome both runs: " .. describe(ha) .. " vs " .. describe(hb)
	)
	T.check((ha.point - hb.point).Magnitude < 1e-9 and ha.time == hb.time, "same point and time both runs")
	T.check((ha :: any).poseTime ~= nil and (ha :: any).poseTime <= ha.time + 1e-9, "the fallback uses a snapshot at or before t")
	local w = watched(once(), 2, 24, 9)
	T.check(w.cues == 1, "deadline: exactly one cue, got " .. w.cues)
end)

T.test("duelcombat: exactly one final cue per cut, equal to the hit event, never a provisional one", function()
	local function check(label: string, w: Watched)
		local hits = w.rig.session.hits
		T.check(#hits == 1, label .. ": one hit event, got " .. #hits)
		T.check(w.cues == 1, label .. ": exactly one cue, got " .. w.cues)
		T.check(w.early == 0, label .. ": no cue before the verdict (" .. w.early .. ")")
		local cue, hit = w.last, hits[1]
		T.check(cue ~= nil and hit ~= nil, label .. ": cue and hit exist")
		T.check(
			cue.region == hit.region
				and cue.result == hit.result
				and cue.target == hit.target
				and cue.part == hit.part
				and cue.cut == hit.cut
				and cue.serial == hit.serial
				and (cue.point - hit.point).Magnitude < 1e-9,
			label .. ": the cue is the final hit event"
		)
	end
	check("smooth", watched(movingRig()))
	check("late 9", watched(movingRig(), 2, 24, 9))
	local deadline = movingRig()
	deadline.session.contactDeadline = 3 * STEP
	check("deadline", watched(deadline, 2, 24, 9))
	-- Both fighters bursting: sample the cue after every update.
	local rig = movingRig()
	local w: Watched = { rig = rig, cues = 0, early = 0, last = nil }
	local seen = 0
	for f = 1, 70 do
		for _, p in rig.pilots do
			if not (f >= 24 and f < 33) then
				sendRecords(rig, p, if f == 33 then 20 else 2)
			end
		end
		rig.session:step(FRAME)
		rig.session:drain()
		local cue = fighter(rig, 1).lastHit
		if cue ~= nil and cue.serial ~= seen then
			seen = cue.serial
			w.cues += 1
			w.last = cue
			if #rig.session.hits < w.cues then
				w.early += 1
			end
		end
	end
	check("both burst", w)
end)

T.test("duelcombat: a defender leaving with a verdict pending is never named by the cue, even when the slot is refilled", function()
	local rig = movingRig()
	local pendingSeen = 0
	local joinTime = math.huge
	local namedNewcomer = false
	runWithBurst(rig, 70, 2, 24, 9, function(f: number)
		if f == 27 then
			pendingSeen = pendingOf(rig, 1)
			T.check(rig.session:leave(2) == 2, "the defender leaves")
			rig.pilots[2].paused = true
			rig.pilots[2].limit = rig.pilots[2].seq
		end
		if f == 29 then
			T.check(rig.session:join(3, "c") == 2, "the slot is refilled")
			joinTime = rig.session.time
		end
	end)
	T.check(pendingSeen > 0, "setup: a verdict was pending when the defender left (" .. pendingSeen .. ")")
	for _, hit in rig.session.hits do
		T.note(
			string.format(
				"duelcombat departure: %s verdict %s time %.4f resolved %.4f",
				describe(hit),
				tostring(verdictOf(hit)),
				hit.time,
				hit.resolved
			)
		)
		if hit.time < joinTime then
			-- A sweep queued against the departed defender resolves against the arena only.
			T.check(hit.target ~= 2, "no queued sweep names slot 2: " .. describe(hit))
			T.check(verdictOf(hit) == "departed", "a queued sweep resolves as departed, got " .. tostring(verdictOf(hit)))
		elseif hit.target == 2 then
			-- A fresh sweep after the join may hit the newcomer, but only on the newcomer's own pose.
			namedNewcomer = (hit.poseTime :: number) < joinTime - 1e-9
		end
	end
	T.check(not namedNewcomer, "no queued sweep or pre-join pose names the newcomer")
	T.check(#rig.session.hits <= 1, "at most one hit")
	T.check(pendingOf(rig, 1) == 0, "nothing left pending")
end)

T.test("duelcombat: assignment cleanup: attacker leave, defender rebase, attacker rebase, a new swing reaching Active", function()
	-- Attacker leaves with a verdict pending: its queue is dropped, nothing is published, nothing is left over.
	local leaver = movingRig()
	local seen = 0
	runWithBurst(leaver, 70, 2, 24, 9, function(f: number)
		if f == 27 then
			seen = pendingOf(leaver, 1)
			T.check(leaver.session:leave(1) == 1, "the attacker leaves")
			leaver.pilots[1].paused = true
		end
	end)
	T.check(seen > 0, "setup: a verdict was pending when the attacker left (" .. seen .. ")")
	T.check(#leaver.session.hits == 0, "attacker leave: its queued sweeps publish nothing, got " .. #leaver.session.hits)
	T.check(pendingOf(leaver, 1) == 0, "attacker leave: nothing left pending")
	T.check((leaver.session :: any).timelineBreaks == 0, "attacker leave: no timeline re-anchor")

	-- Defender rebase with a verdict pending: resolved at once, before its history is cleared. Scan the frame it happens at;
	-- at least one frame must have a queued sweep that makes contact (verdict "rebase").
	local rebaseHits = 0
	for resyncAt = 25, 33 do
		local rebased = movingRig()
		local w, sample = cueWatcher(rebased)
		local queued = 0
		runWithBurst(rebased, 70, 2, 24, 9, function(f: number)
			if f == resyncAt then
				queued = pendingOf(rebased, 1)
				rebased.session:resync(2)
				T.check(pendingOf(rebased, 1) == 0, "defender rebase @" .. f .. ": the queue is decided before the history is cleared")
			end
			sample()
		end)
		local hit = rebased.session.hits[1]
		T.check(#rebased.session.hits <= 1 and w.cues == #rebased.session.hits, "defender rebase @" .. resyncAt .. ": one result, one cue")
		T.check(w.early == 0 and pendingOf(rebased, 1) == 0, "defender rebase @" .. resyncAt .. ": no provisional cue, nothing pending")
		T.check((rebased.session :: any).timelineBreaks == 0, "defender rebase @" .. resyncAt .. ": no timeline re-anchor")
		if hit ~= nil and verdictOf(hit) == "rebase" then
			rebaseHits += 1
			T.check(
				queued > 0 and hit.target == 2,
				"defender rebase @" .. resyncAt .. ": a queued sweep hit on the old boxes: " .. describe(hit)
			)
		end
		T.note(
			"duelcombat defender rebase @"
				.. resyncAt
				.. ": queued "
				.. queued
				.. ", "
				.. (if hit then describe(hit) .. " verdict " .. tostring(verdictOf(hit)) else "no hit")
		)
	end
	T.check(rebaseHits >= 1, "defender rebase: at least one frame decides a queued sweep as verdict rebase, got " .. rebaseHits)

	-- Attacker rebase: its pending sweeps are kept and still resolve once the defender is covered.
	local keeper = movingRig()
	local kept, after = 0, -1
	runWithBurst(keeper, 70, 2, 24, 9, function(f: number)
		if f == 27 then
			kept = pendingOf(keeper, 1)
			keeper.session:resync(1)
			after = pendingOf(keeper, 1)
			keeper.pilots[1].paused = true
		end
	end)
	T.check(kept > 0 and after == kept, "attacker rebase keeps its pending sweeps: " .. kept .. " -> " .. after)
	T.check(pendingOf(keeper, 1) == 0, "attacker rebase: the kept sweeps resolved, nothing left pending")
	T.check(#keeper.session.hits <= 1, "attacker rebase: at most one hit")

	-- A new swing reaching Active first resolves the old queue (verdict "deadline"). With the shipped tuning this path is
	-- unreachable through input: a silent defender is covered by StaleTime (0.2 s) or the MaxLead gap (0.3 s), and the
	-- default contactDeadline (~0.217 s) fires first, all well before the next swing can reach Active (>= ~0.45 s after
	-- the first). So the test widens StaleTime and MaxLead and disables the timed deadline, to isolate the new-swing drain.
	local savedLead, savedStale = Tuning.Duel.MaxLead, Tuning.Duel.StaleTime
	Tuning.Duel.MaxLead, Tuning.Duel.StaleTime = 1.0, 3
	local rig = movingRig()
	rig.session.contactDeadline = 1e6 -- only the new swing can force it
	tap(rig.pilots[1], 96)
	local pendingBefore, pendingAtSecond, hitsAtSecond = 0, -1, -1
	runWithBurst(rig, 140, 2, 24, 80, function(_f: number)
		local fi = fighter(rig, 1)
		pendingBefore = math.max(pendingBefore, pendingOf(rig, 1))
		if hitsAtSecond < 0 and (fi.swing :: any).swings == 2 and fi.swing.phase == "Active" then
			hitsAtSecond = #rig.session.hits -- the first swing's verdict is stamped as the second reaches Active
			pendingAtSecond = pendingOf(rig, 1)
		end
	end)
	Tuning.Duel.MaxLead, Tuning.Duel.StaleTime = savedLead, savedStale
	T.check(pendingBefore >= 10, "setup: the first swing's sweeps waited on the silent defender, got " .. pendingBefore)
	T.check(hitsAtSecond == 1 and pendingAtSecond == 0, "new swing: the old queue resolved as the second reached Active")
	T.check(#rig.session.hits == 2, "new swing: exactly one result per swing, got " .. #rig.session.hits)
	T.check(
		verdictOf(rig.session.hits[1]) == "deadline",
		"new swing: old swing's verdict is deadline, got " .. tostring(verdictOf(rig.session.hits[1]))
	)
	T.check(rig.session.hits[1].time < rig.session.hits[2].time, "new swing: results in swing order")
	T.check(pendingOf(rig, 1) == 0, "new swing: nothing left pending")
	T.check((rig.session :: any).timelineBreaks == 0, "new swing: no timeline re-anchor")
end)

T.test("duelcombat: the attacker keeps stepping, and moving, while a verdict is pending", function()
	local rig = movingRig()
	rig.pilots[1].move = function(seq: number): Vector3
		return if seq >= 80 then Vector3.new(1, 0, 0) else NONE
	end
	local pendingFrames, steppedWhilePending = 0, 0
	local previous = fighter(rig, 1).nextSeq
	runWithBurst(rig, 70, 2, 24, 18, function(_f: number)
		local now = fighter(rig, 1).nextSeq
		if pendingOf(rig, 1) > 0 then
			pendingFrames += 1
			if now > previous then
				steppedWhilePending += 1
			end
		end
		previous = now
	end)
	T.check(pendingFrames > 0, "setup: verdicts were pending for a while")
	T.check(steppedWhilePending == pendingFrames, "the attacker's records stepped every frame while pending")
	T.check(fighter(rig, 1).nextSeq > 100, "the attacker's records kept stepping")
end)

T.test("duelcombat: mirrored setups in swapped slots give equivalent outcomes", function()
	local function setups(): { { name: string, spawns: { DuelSession.Spawn }, pitch: number, held: number } }
		return {
			{ name = "front high", spawns = { at(-6.5, -3.5, NORTH), at(-6.5, -6.0, SOUTH) }, pitch = 0.5, held = 1 },
			{ name = "front low", spawns = { at(-6.5, -3.5, NORTH), at(-6.5, -6.0, SOUTH) }, pitch = -1.2, held = 1 },
			{ name = "committed", spawns = { at(-6.5, -3.5, NORTH), at(-6.5, -7.0, SOUTH) }, pitch = 0.2, held = 50 },
			{
				name = "diagonal",
				spawns = { at(-6.5 + 1.75, -6.5 + 3.03, Vector3.new(-0.5, 0, -0.866)), at(-6.5, -6.5, SOUTH) },
				pitch = 0.05,
				held = 1,
			},
			{ name = "crate", spawns = { at(1.0, 2.6, NORTH), at(1.2, -1.5, SOUTH) }, pitch = -1.3, held = 1 },
		}
	end
	for _, setup in setups() do
		local normal = newRig({ setup.spawns[1], setup.spawns[2] }, 1)
		normal.pilots[1].pitch = setup.pitch
		hold(normal.pilots[1], 20, setup.held)
		run(normal, 100)
		local swapped = newRig({ setup.spawns[2], setup.spawns[1] }, 2)
		swapped.pilots[2].pitch = setup.pitch
		hold(swapped.pilots[2], 20, setup.held)
		run(swapped, 100)
		local a, b = normal.session.hits[1], swapped.session.hits[1]
		T.check(a ~= nil and b ~= nil, setup.name .. ": both land")
		T.check(outcomeOf(a) == outcomeOf(b), setup.name .. ": " .. outcomeOf(a) .. " vs " .. outcomeOf(b))
		T.check(a.attacker == 1 and b.attacker == 2, setup.name .. ": the attacker is whoever holds the sword")
		T.check(
			a.target == (if a.part == "Crate" then 0 else 2) and b.target == (if b.part == "Crate" then 0 else 1),
			setup.name .. ": the target is the other slot"
		)
		T.check((a.point - b.point).Magnitude < 1e-3 and a.seq == b.seq, setup.name .. ": same point and record")
	end
	-- Both armed at once: the sword is one item, but both fighters swing their fists... only the holder cuts.
	local rig = faceToFace(3.5)
	tap(rig.pilots[2], 20)
	rig.pilots[1].pitch = 0.2
	tap(rig.pilots[1], 20)
	run(rig, 60)
	T.check(#cutsOf(rig, 2) == 0 and #cutsOf(rig, 1) == 1, "the fighter without the sword cannot cut")
end)

-- ---------------------------------------------------------------------------------------------------------
-- The client's prediction, through the real edge decision and the shared record step (DuelEdges)

local WAIST = Vector3.new(-6.5, 4.5, -3.5)

type Sim = {
	hand: DuelNet.Hand,
	cut: Swing.Swing,
	pendingDown: boolean,
	pendingUp: boolean,
	pendingThrow: boolean,
	pendingPrimaryUp: boolean,
	pendingFeint: boolean, -- Phase 7: Throw Prep pressed while Held
	pendingPickup: number,
	cancelPending: boolean,
	powerKeyDown: boolean,
	ticks: { DuelNet.Tick },
	throws: { number }, -- records predicted as throws
}

local function newSim(): Sim
	return {
		hand = DuelItems.newHand(),
		cut = Swing.new(nil),
		pendingDown = false,
		pendingUp = false,
		pendingThrow = false,
		pendingPrimaryUp = false,
		pendingFeint = false,
		pendingPickup = 0,
		cancelPending = false,
		powerKeyDown = false,
		ticks = {},
		throws = {},
	}
end

-- One fixed step exactly as Duel.luau does it: build the record from the queue, clear the queue, step the hand and cut.
local function simStep(sim: Sim, aim: Vector3, pitch: number): DuelNet.Tick
	local actions: DuelNet.Actions?
	actions, sim.cancelPending = DuelEdges.build({
		pendingDown = sim.pendingDown,
		pendingUp = sim.pendingUp,
		pendingThrow = sim.pendingThrow,
		pendingPickup = sim.pendingPickup,
		cancelPending = sim.cancelPending,
		powerKeyDown = sim.powerKeyDown,
		handMode = sim.hand.mode,
		held = sim.hand.held,
		pendingPrimaryUp = sim.pendingPrimaryUp,
		pendingFeint = sim.pendingFeint,
		swingPhase = sim.cut.phase,
	})
	sim.pendingDown, sim.pendingUp, sim.pendingThrow, sim.pendingPrimaryUp, sim.pendingPickup = false, false, false, false, 0
	sim.pendingFeint = false
	local tick = DuelNet.quantize(NONE, false, aim, pitch, false, actions)
	local record: DuelEdges.Record = { tick = tick, dt = STEP, onFeet = true, waist = WAIST }
	table.insert(sim.ticks, tick)
	if DuelEdges.predictsThrow(sim.hand, sim.cut, record) then
		table.insert(sim.throws, #sim.ticks)
	end
	DuelEdges.stepFighter(sim.hand, sim.cut, record)
	if sim.pendingPickup == 0 and #sim.ticks == 1 and actions and actions.pickup == SWORD then
		sim.hand.held = SWORD -- the server's confirmation, as the reconcile would show it
	end
	return tick
end

local function simRun(sim: Sim, count: number)
	for _ = 1, count do
		simStep(sim, NORTH, 0.2)
	end
end

local function armedSim(): Sim
	local sim = newSim()
	sim.pendingPickup = SWORD
	simStep(sim, NORTH, 0.2)
	sim.hand.held = SWORD
	return sim
end

T.test("duelcombat: client edges: the left button is always primary down/up; the server's rule decides what it does", function()
	local sim = armedSim()
	sim.pendingThrow = true -- left down with the sword, no power
	local down = simStep(sim, NORTH, 0.2)
	T.check(DuelNet.primaryDown(down) and not DuelNet.powerDown(down), "a plain click is a primary-down record")
	T.check(#sim.throws == 0, "it is not predicted as a throw")
	T.check(sim.cut.phase == "Held", "it starts drawing the cut")
	simRun(sim, 10)
	sim.pendingPrimaryUp = true
	local up = simStep(sim, NORTH, 0.2)
	T.check(DuelNet.primaryUp(up) and not DuelNet.primaryDown(up), "the release is a primary-up record")
	T.check(sim.cut.phase == "Windup" and sim.cut.kind == "Quick", "a quick tap: windup")
	simRun(sim, 14)
	T.check(sim.cut.phase == "Active", "then the cut is active: " .. sim.cut.phase)
	simRun(sim, 40)
	T.check(sim.cut.phase == "Idle" and sim.cut.swings == 1, "and over")

	-- A hold becomes the committed cut.
	local held = armedSim()
	held.pendingThrow = true
	simStep(held, NORTH, 0.2)
	simRun(held, 40)
	T.check(held.cut.kind == "Committed", "held past the threshold: committed")
	held.pendingPrimaryUp = true
	simStep(held, NORTH, 0.2)
	T.check(held.cut.phase == "Windup" and held.cut.kind == "Committed", "released: it finishes its draw first: " .. held.cut.phase)
	simRun(held, 12)
	T.check(held.cut.phase == "Active" and held.cut.kind == "Committed", "then the committed cut is active: " .. held.cut.phase)

	-- A pending power: the click is the throw, and no cut starts.
	local power = armedSim()
	power.pendingDown, power.powerKeyDown = true, true
	simStep(power, NORTH, 0.2)
	power.pendingUp, power.powerKeyDown = true, false
	simStep(power, NORTH, 0.2)
	T.check(power.hand.mode == "Set", "setup: the power is set")
	power.pendingThrow = true
	local click = simStep(power, NORTH, 0.2)
	T.check(
		DuelNet.primaryDown(click) and #power.throws == 1 and power.throws[1] == #power.ticks,
		"predicted as a throw (a launch sample goes with it)"
	)
	T.check(power.hand.held == 0 and power.cut.phase == "Idle" and power.cut.swings == 0, "thrown once, no cut")
	power.pendingPrimaryUp = true
	simStep(power, NORTH, 0.2)
	simRun(power, 20)
	T.check(power.cut.phase == "Idle" and power.cut.swings == 0, "the throw's release does nothing")

	-- A power press is refused while the cut is busy (in the record, not just at the handler).
	local busy = armedSim()
	busy.pendingThrow = true
	simStep(busy, NORTH, 0.2)
	busy.pendingDown, busy.powerKeyDown = true, true
	local refused = simStep(busy, NORTH, 0.2)
	T.check(not DuelNet.powerDown(refused) and busy.hand.mode == "Idle", "no power-down record while Held")

	-- Cancelling: M or focus loss while Held sends a swing cancel (a feint); later phases do not (Phase 7), and it beats a queued release.
	local drawn = armedSim()
	drawn.pendingThrow = true
	simStep(drawn, NORTH, 0.2)
	simRun(drawn, 5)
	drawn.pendingPrimaryUp, drawn.cancelPending = true, true
	local cancelled = simStep(drawn, NORTH, 0.2)
	T.check(DuelNet.swingCancel(cancelled) and not DuelNet.primaryUp(cancelled), "a cancel beats a queued release")
	T.check(
		drawn.cut.phase == "Recovery" and not drawn.cut.locked and not drawn.cancelPending,
		"the preparation is called off (a feint); the cancel is consumed"
	)
	T.check(drawn.cut.swings == 0, "no cut was made")
	local active = armedSim()
	active.pendingThrow, active.pendingPrimaryUp = true, true
	simStep(active, NORTH, 0.2)
	simStep(active, NORTH, 0.2)
	simRun(active, 14)
	T.check(active.cut.phase == "Active", "setup: active")
	active.cancelPending = true
	local late = simStep(active, NORTH, 0.2)
	T.check(not DuelNet.swingCancel(late) and active.cut.phase ~= "Idle", "no cancel for a cut already Active")
	local windup = armedSim()
	windup.pendingThrow, windup.pendingPrimaryUp = true, true
	simStep(windup, NORTH, 0.2)
	simStep(windup, NORTH, 0.2)
	T.check(windup.cut.phase == "Windup", "setup: windup")
	windup.cancelPending = true
	local committed = simStep(windup, NORTH, 0.2)
	T.check(not DuelNet.swingCancel(committed) and windup.cut.phase ~= "Idle", "no cancel after the release: the cut is committed")
end)

-- The client's prediction against the server, record for record: the same records through DuelEdges.stepFighter and the
-- session's own per-record order must agree on the hand and the cut (before any contact the client does not see).
T.test("duelcombat: the client's predicted hand and cut match the server's after the same records", function()
	local scripts: { { name: string, run: (Sim) -> () } } = {
		{
			name = "tap",
			run = function(sim: Sim)
				simRun(sim, 10)
				sim.pendingThrow = true
				simStep(sim, NORTH, 0.2)
				sim.pendingPrimaryUp = true
				simStep(sim, NORTH, 0.2)
				simRun(sim, 60)
			end,
		},
		{
			name = "hold",
			run = function(sim: Sim)
				simRun(sim, 10)
				sim.pendingThrow = true
				simStep(sim, NORTH, 0.2)
				simRun(sim, 45)
				sim.pendingPrimaryUp = true
				simStep(sim, NORTH, 0.2)
				simRun(sim, 12)
			end,
		},
		{
			name = "power set then click",
			run = function(sim: Sim)
				simRun(sim, 5)
				sim.pendingDown, sim.powerKeyDown = true, true
				simStep(sim, NORTH, 0.2)
				simRun(sim, 10)
				sim.pendingUp, sim.powerKeyDown = true, false
				simStep(sim, NORTH, 0.2)
				sim.pendingThrow = true
				simStep(sim, NORTH, 0.2)
				sim.pendingPrimaryUp = true
				simStep(sim, NORTH, 0.2)
				simRun(sim, 30)
			end,
		},
		{
			name = "cut, power refused, cancel mid-draw",
			run = function(sim: Sim)
				simRun(sim, 5)
				sim.pendingThrow = true
				simStep(sim, NORTH, 0.2)
				simRun(sim, 8)
				sim.pendingDown, sim.powerKeyDown = true, true
				simStep(sim, NORTH, 0.2)
				sim.cancelPending = true
				simStep(sim, NORTH, 0.2)
				simRun(sim, 10)
				sim.pendingPrimaryUp = true
				simStep(sim, NORTH, 0.2)
				simRun(sim, 20)
			end,
		},
		{
			name = "tap-length feint, then a fresh tap after it",
			run = function(sim: Sim)
				simRun(sim, 5)
				sim.pendingThrow = true
				simStep(sim, NORTH, 0.2)
				simRun(sim, 6)
				sim.pendingFeint = true
				simStep(sim, NORTH, 0.2)
				sim.pendingThrow = true -- dropped: the feint's recovery is under way
				simStep(sim, NORTH, 0.2)
				sim.pendingPrimaryUp = true
				simStep(sim, NORTH, 0.2)
				simRun(sim, 30)
				sim.pendingThrow = true
				simStep(sim, NORTH, 0.2)
				sim.pendingPrimaryUp = true
				simStep(sim, NORTH, 0.2)
				simRun(sim, 20)
			end,
		},
		{
			name = "committed feint at full draw, power spam in the recovery",
			run = function(sim: Sim)
				simRun(sim, 5)
				sim.pendingThrow = true
				simStep(sim, NORTH, 0.2)
				simRun(sim, 60)
				sim.pendingFeint = true
				simStep(sim, NORTH, 0.2)
				for _ = 1, 4 do
					sim.pendingDown, sim.powerKeyDown = true, true
					simStep(sim, NORTH, 0.2)
					sim.pendingUp, sim.powerKeyDown = true, false
					simStep(sim, NORTH, 0.2)
				end
				simRun(sim, 40)
			end,
		},
		{
			name = "release and feint in one record, feint again in the windup and active",
			run = function(sim: Sim)
				simRun(sim, 5)
				sim.pendingThrow = true
				simStep(sim, NORTH, 0.2)
				simRun(sim, 20)
				sim.pendingPrimaryUp, sim.pendingFeint = true, true
				simStep(sim, NORTH, 0.2)
				for _ = 1, 30 do
					sim.pendingFeint = true -- build() sends none outside Held; even a crafted bit would be ignored
					simStep(sim, NORTH, 0.2)
				end
				simRun(sim, 60)
			end,
		},
		{
			name = "feint spam at Held then a hold and release",
			run = function(sim: Sim)
				simRun(sim, 5)
				for _ = 1, 3 do
					sim.pendingThrow = true
					simStep(sim, NORTH, 0.2)
					simRun(sim, 2)
					sim.pendingFeint = true
					simStep(sim, NORTH, 0.2)
					simRun(sim, 40)
				end
				sim.pendingThrow = true
				simStep(sim, NORTH, 0.2)
				simRun(sim, 55)
				sim.pendingPrimaryUp = true
				simStep(sim, NORTH, 0.2)
				simRun(sim, 90)
			end,
		},
	}
	for _, script in scripts do
		-- B far away: nothing for the blade to meet (the client sweeps nothing either way).
		local rig = newRig({ at(-6.5, -3.5, NORTH), at(30, 30, SOUTH) })
		local sim = newSim()
		sim.pendingPickup = SWORD
		simStep(sim, NORTH, 0.2)
		sim.hand.held = SWORD
		script.run(sim)
		local a = rig.pilots[1]
		for seq, tick in sim.ticks do
			a.override[seq] = tick
		end
		a.pitch = 0.2
		a.limit = #sim.ticks
		run(rig, math.ceil(#sim.ticks / 2) + 4)
		local f = fighter(rig, 1)
		T.check(f.nextSeq - 1 == #sim.ticks, script.name .. ": every record stepped (" .. (f.nextSeq - 1) .. "/" .. #sim.ticks .. ")")
		T.check(
			sim.hand.held == f.hand.held and sim.hand.mode == f.hand.mode,
			script.name .. ": hand " .. sim.hand.mode .. " vs " .. f.hand.mode
		)
		T.check(
			sim.cut.phase == f.swing.phase and sim.cut.kind == f.swing.kind,
			script.name .. ": cut " .. sim.cut.phase .. " vs " .. f.swing.phase
		)
		T.check(sim.cut.swings == f.swing.swings and sim.cut.cancels == f.swing.cancels, script.name .. ": counts agree")
		T.check(sim.cut.locked == f.swing.locked and sim.cut.feints == f.swing.feints, script.name .. ": lock and feints agree")
		local ca, cw = sim.cut:angleAndWeight()
		local sa, sw = f.swing:angleAndWeight()
		T.check(math.abs(ca - sa) < 1e-6 and math.abs(cw - sw) < 1e-6, script.name .. ": angle and weight agree")
		T.check(
			rig.session.items.thrown == #sim.throws,
			script.name .. ": throws " .. rig.session.items.thrown .. " vs predicted " .. #sim.throws
		)
	end
end)

-- Phase 7: a crafted or late cancel bit never ends a committed cut, and a feint is the same on the server and the client.
T.test("duelcombat: the cancel bit is ignored in Active and Recovery; a feint does not touch contact or damage", function()
	for _, bit in { 36, 40, 44, 52, 60, 70 } do
		local rig = faceToFace(3.5)
		local a = rig.pilots[1]
		a.pitch = 0.2
		tap(a, 20)
		plan(a, bit, { swingCancel = true })
		plan(a, bit + 1, { swingCancel = true }) -- and again: duplicated
		run(rig, 70)
		local f = fighter(rig, 1)
		T.check(
			#cutsOf(rig, 1) == 1 and f.swing.swings == 1 and f.swing.cancels == 0,
			"bit at record " .. bit .. ": the cut lands once, no cancel"
		)
	end
	-- A feint while Held, a replayed packet and a late release: no contact, no extra swing, and nothing more afterwards.
	local rig = faceToFace(3.5)
	local a = rig.pilots[1]
	a.pitch = 0.2
	plan(a, 20, { throw = true })
	plan(a, 30, { swingCancel = true })
	plan(a, 31, { primaryUp = true }) -- the release after the feint does nothing
	plan(a, 90, { throw = true })
	plan(a, 91, { primaryUp = true }) -- a fresh tap after the recovery
	run(rig, 100)
	local f = fighter(rig, 1)
	T.check(f.swing.feints == 1 and f.swing.cancels == 1 and f.swing.swings == 1, "one feint, then one real cut")
	T.check(#cutsOf(rig, 1) == 1 and cutsOf(rig, 1)[1].swing == 1, "only the second gesture cut")
	-- A press right after the feint (inside its recovery) is dropped, not buffered.
	local rig2 = faceToFace(3.5)
	local b = rig2.pilots[1]
	b.pitch = 0.2
	plan(b, 20, { throw = true })
	plan(b, 24, { swingCancel = true })
	plan(b, 30, { throw = true }) -- 6 records into the 26-record feint recovery
	plan(b, 31, { primaryUp = true })
	run(rig2, 60)
	T.check(fighter(rig2, 1).swing.swings == 0 and #rig2.session.hits == 0, "a press inside the feint's recovery is dropped")
end)

-- Restoring the server's swing at the snapshot's lastSeq and replaying the client's later records reproduces it.
T.test("duelcombat: a swing snapshot restored at lastSeq and replayed matches the server's swing", function()
	local checked = 0
	for _, holdFor in { 1, 50 } do
		for _, frames in { 11, 13, 16, 18, 20, 24, 40 } do
			local rig = newRig({ at(-6.5, -3.5, NORTH), at(30, 30, SOUTH) })
			local a = rig.pilots[1]
			a.pitch = 0.2
			hold(a, 20, holdFor)
			run(rig, frames)
			-- The snapshot as a client gets it: through the pose codec.
			local pose =
				DuelNet.decodePose(DuelNet.encodePose(rig.session.time, rig.session:poseSources(), rig.session:poseItems())) :: DuelNet.Pose
			local mine = pose.fighters[1]
			local cut = Swing.new(nil)
			Swing.restore(cut, mine.swing)
			local handCopy = DuelItems.copyHand(mine.hand)
			run(rig, 4) -- the server moves on; the client has already sent these records
			local f = fighter(rig, 1)
			for seq = mine.lastSeq + 1, f.nextSeq - 1 do
				DuelEdges.stepFighter(handCopy, cut, { tick = a.log[seq], dt = STEP, onFeet = true, waist = WAIST })
			end
			local ca, cw = cut:angleAndWeight()
			local sa, sw = f.swing:angleAndWeight()
			T.check(
				cut.phase == f.swing.phase and cut.kind == f.swing.kind,
				string.format("hold %d at frame %d: %s vs %s", holdFor, frames, cut.phase, f.swing.phase)
			)
			T.check(
				math.abs(ca - sa) < 1e-4 and math.abs(cw - sw) < 1e-4,
				string.format("hold %d at frame %d: angle %.5f vs %.5f", holdFor, frames, ca, sa)
			)
			T.check(handCopy.held == f.hand.held and handCopy.mode == f.hand.mode, "hand agrees")
			checked += 1
		end
	end
	T.note("duelcombat: " .. checked .. " snapshot restores (idle, held, windup, active, recovery) replayed to the server's swing")
end)

T.test("duelcombat: the pose codec carries the swing and the last hit", function()
	local rig = faceToFace(3.5)
	local a = rig.pilots[1]
	a.pitch = 0.2
	tap(a, 20)
	run(rig, 18) -- mid-swing
	local mid = DuelNet.decodePose(DuelNet.encodePose(1, rig.session:poseSources(), rig.session:poseItems())) :: DuelNet.Pose
	local f = fighter(rig, 1)
	local want = f.swing:capture()
	local got = mid.fighters[1].swing
	T.check(
		want.phase ~= "Idle" and got.phase == want.phase and got.kind == want.kind and got.locked == want.locked,
		"phase, kind and lock survive: " .. got.phase
	)
	for _, key in
		{ "pressTime", "engaged", "time", "drawFrom", "drawTo", "drawDuration", "drawElapsed", "activeFrom", "recoverFrom", "pitch" }
	do
		T.near((got :: any)[key], (want :: any)[key], 1e-4, key)
	end
	T.check(
		math.abs(got.yaw - want.yaw) < 1e-4 and got.item == want.item and got.side == want.side and got.swings == want.swings,
		"yaw, item, side, count"
	)
	T.check(mid.fighters[1].lastHit == nil or mid.fighters[1].lastHit.serial >= 1, "lastHit is nil or a real cue")
	run(rig, 40)
	local pose = DuelNet.decodePose(DuelNet.encodePose(2, rig.session:poseSources(), rig.session:poseItems())) :: DuelNet.Pose
	local cue = pose.fighters[1].lastHit :: DuelNet.HitCue
	local truth = f.lastHit :: DuelNet.HitCue
	T.check(cue ~= nil and truth ~= nil, "the hit cue travels")
	T.check(
		cue.serial == truth.serial and cue.swing == truth.swing and cue.target == 2 and cue.target == truth.target,
		"serial, swing, target"
	)
	T.check(
		cue.region == truth.region and cue.part == truth.part and cue.result == truth.result and cue.cut == truth.cut,
		"region, part, result, cut"
	)
	T.check((cue.point - truth.point).Magnitude < 1e-4, "point")
	T.check(pose.fighters[2].lastHit == nil, "B, who has not cut, carries no cue")
	-- Both clients get the same snapshot: each sees A's cue with the same serial (they show it once per serial).
	T.check(pose.fighters[1].swing.phase == f.swing.phase, "the swing is back at " .. f.swing.phase)
	-- An arena stop travels too (region nil, part the box).
	local crate = newRig({ at(1.0, 2.6, NORTH), at(1.2, -1.5, SOUTH) })
	crate.pilots[1].pitch = -1.3
	tap(crate.pilots[1], 20)
	run(crate, 50)
	local cratePose = DuelNet.decodePose(DuelNet.encodePose(3, crate.session:poseSources(), crate.session:poseItems())) :: DuelNet.Pose
	local stop = cratePose.fighters[1].lastHit :: DuelNet.HitCue
	T.check(
		stop ~= nil and stop.region == nil and stop.part == "Crate" and stop.target == 0,
		"a crate stop: " .. tostring(stop and stop.part)
	)
end)

T.test("duelcombat: smoke: a clean committed torso cut deals 3 and destroys; the break is replicated and restored", function()
	local rig = faceToFace(2.75)
	local a = rig.pilots[1]
	a.pitch = 0.2
	hold(a, 20, 40)
	run(rig, 80)
	local hit = rig.session.hits[1]
	T.check(
		hit ~= nil and hit.region == "Torso" and hit.cut == "Committed" and hit.result == "clean",
		"a clean committed torso cut: " .. describe(hit)
	)
	local damage = (hit :: DuelSession.HitEvent).damage
	T.check(damage ~= nil and damage.dealt == 3 and damage.after == 3 and damage.broke and damage.down, "it deals 3 and destroys")
	-- The fixture must meet B along the blade, not at the hilt (a hilt contact deals nothing): report the margin.
	local contact: any = fighter(rig, 1).swing.hit
	local along: number = if contact then contact.along else -1
	T.check(along >= Tuning.Strike.HiltReach, string.format("blade contact: along %.2f >= HiltReach %.2f", along, Tuning.Strike.HiltReach))
	T.note(
		string.format(
			"duelcombat smoke torso: along %.2f (HiltReach %.2f, margin %.2f)",
			along,
			Tuning.Strike.HiltReach,
			along - Tuning.Strike.HiltReach
		)
	)
	local victim = fighter(rig, 2)
	T.check(victim.injury:destroyed() and victim.controller:getState().destroyed ~= nil, "B is destroyed")
	T.check(#rig.session.hits == 1 and fighter(rig, 1).damagedSerial == 1, "one contact, one application")
	local sources = rig.session:poseSources()
	local decoded = DuelNet.decodePose(DuelNet.encodePose(1, sources, rig.session:poseItems())) :: DuelNet.Pose
	T.check(decoded.fighters[2].damage[2] == 3 and decoded.fighters[2].destroyed, "the pose carries the damage")
	T.check(DuelInjury.fromDamage(decoded.fighters[2].damage):destroyed(), "a client rebuilds the injury")
	rig.session.time += Tuning.Duel.DisabledResetTime
	run(rig, 2)
	T.check(not victim.injury:destroyed() and victim.controller:getState().destroyed == nil, "restored after the disabled time")
end)
