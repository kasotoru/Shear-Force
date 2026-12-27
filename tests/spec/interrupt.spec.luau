--!strict
-- Pass 4 Phase 9: a rock that strikes a fighter breaks a sword preparation still Held, once, on the server. Swing.interrupt
-- is the state rule (only Held; a lowering Recovery of Tuning.Interrupt.Recovery, unlocked, no cut counted); DuelSession's
-- applyInterrupt is the authority (speed, region, key, immunity); the pose carries `interrupts` and `interrupted`.
-- The rig puts the rock in flight by hand (like duelitemimpact's smoke) so a cut's phase and the impact line up exactly,
-- and one test throws a real rock through scripted records.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local DuelNet = require(Shared.DuelNet)
local DuelItems = require(Shared.DuelItems)
local DuelEdges = require(Shared.DuelEdges)
local DuelSession = require(Shared.DuelSession)
local Pickups = require(Shared.Pickups)
local Swing = require(Shared.Swing)

local Rule = Tuning.Interrupt
local FRAME = 1 / 60
local STEP = 1 / Tuning.Simulation.StepRate
local DT = 1 / 120
local NONE = Vector3.new(0, 0, 0)
local EAST, WEST = Vector3.new(1, 0, 0), Vector3.new(-1, 0, 0)
local SWORD, ROCK = 1, 2
local world = World.fromLayout(Tuning.Arena.Boxes)

local HOLD: DuelNet.HandReport = DuelNet.quantizeHand({
	item = Vector3.new(1.2, 4.2, -1.0),
	right = Vector3.new(1, 0, 0),
	up = Vector3.new(0, 1, 0),
	view = Vector3.new(3, 6.3, 14),
}) :: DuelNet.HandReport

-- ---------------------------------------------------------------------------------------------------------
-- 1. Swing.interrupt, alone

local function heldSwing(): (Swing.Swing, Pickups.Pickups)
	local pickups = Pickups.new(world)
	assert(pickups:pickUp("Sword"))
	local swing = Swing.new()
	swing:setAim(Vector3.new(0, 0, -1), 0.1)
	assert(Swing.begin(swing, pickups:heldItem()))
	return swing, pickups
end

local WAIST = Swing.waist(Vector3.new(0, 0, 20), 0, 0)

local function advance(swing: Swing.Swing, pickups: Pickups.Pickups, seconds: number)
	for _ = 1, math.floor(seconds / DT + 0.5) do
		pickups:step(DT)
		swing:step(DT, pickups, true, WAIST)
	end
end

T.test("interrupt: a Held preparation breaks into a 0.45 s unlocked lowering with no cut counted", function()
	T.check(Rule.Recovery == 0.45 and Rule.MinSpeed == 38 and Rule.Immunity == 0.8, "the rule numbers: 38 studs/s, 0.45 s, 0.8 s")
	local swing, pickups = heldSwing()
	advance(swing, pickups, 0.05)
	T.check(swing.phase == "Held", "Held after the press")
	T.check(swing:interrupt() == true, "a Held swing can be interrupted")
	T.check(swing.phase == "Recovery" and swing.locked == false and swing.interrupted == true, "an unlocked Recovery marked interrupted")
	T.check(
		swing.outcome == "interrupted" and swing.interrupts == 1 and swing.swings == 0 and swing.hit == nil,
		"counted as an interruption, no cut"
	)
	T.near(swing:recoveryTime(), Rule.Recovery, 1e-9, "the lowering is Tuning.Interrupt.Recovery long")
	T.near(Swing.recoveryLength("Quick", false, true), Rule.Recovery, 1e-9, "recoveryLength agrees")
	local seconds = 0
	while swing.phase ~= "Idle" and seconds < 2 do
		advance(swing, pickups, DT)
		seconds += DT
	end
	T.check(
		math.abs(seconds - Rule.Recovery) < 0.03,
		string.format("Idle %.3f s after the interruption (want %.2f)", seconds, Rule.Recovery)
	)
	T.check(swing:capture().interrupted == false and swing.swings == 0, "back to Idle, the snapshot flag cleared, still no cut")
	-- Free afterwards: the next press starts a normal preparation and a normal cut.
	T.check(Swing.begin(swing, pickups:heldItem()), "a new press begins")
	swing:release()
	advance(swing, pickups, 1.5)
	T.check(swing.swings == 1 and swing.phase == "Idle", "and the cut that follows is a normal one")
	T.note(string.format("interrupt: Recovery %.2f s, Idle after %.3f s", Rule.Recovery, seconds))
end)

T.test("interrupt: Windup, Active and Recovery are never interrupted; a committed swing follows through", function()
	for _, hold in { 0.0, 0.3 } do
		local swing, pickups = heldSwing()
		advance(swing, pickups, hold)
		swing:release()
		local seen: { [string]: boolean } = {}
		for _ = 1, math.floor(2.5 / DT) do
			local phase = swing.phase
			if phase == "Windup" or phase == "Active" or phase == "Recovery" then
				T.check(swing:interrupt() == false, string.format("hold %.1f: %s refuses an interruption", hold, phase))
				seen[phase] = true
			end
			advance(swing, pickups, DT)
		end
		T.check(seen.Windup and seen.Active and seen.Recovery, string.format("hold %.1f: all three phases were offered", hold))
		T.check(
			swing.swings == 1 and swing.interrupts == 0 and swing.phase == "Idle",
			string.format("hold %.1f: the cut followed through", hold)
		)
	end
	local idle = Swing.new()
	T.check(idle:interrupt() == false and idle.interrupts == 0, "an Idle swing is not interrupted either")
end)

T.test("interrupt: an injury or a grip change while Held ends in Idle, not Recovery", function()
	local swing, pickups = heldSwing()
	advance(swing, pickups, 0.05)
	swing:setLimits(-1, false, true) -- the grip arm broke: the other hand
	T.check(
		swing.phase == "Idle" and swing:capture().interrupted == false and swing.interrupts == 0,
		"grip change: Idle, no interruption recorded"
	)
	local second, pickups2 = heldSwing()
	advance(second, pickups2, 0.05)
	second:setLimits(1, true, false) -- disabled
	T.check(second.phase == "Idle" and second.interrupts == 0, "an injury that stops swinging: Idle")
	local third, pickups3 = heldSwing()
	advance(third, pickups3, 0.05)
	T.check(third:interrupt(), "interrupted")
	third:setLimits(-1, false, true) -- the grip changes during the lowering
	T.check(
		third.phase == "Idle" and third:capture().interrupted == false and third.interrupts == 1,
		"a grip change in the lowering ends it in Idle"
	)
end)

T.test("interrupt: capture and restore keep the interruption exactly", function()
	local swing, pickups = heldSwing()
	advance(swing, pickups, 0.05)
	swing:interrupt()
	advance(swing, pickups, 0.1)
	local state = swing:capture()
	T.check(state.phase == "Recovery" and state.interrupted and state.interrupts == 1 and not state.locked, "the snapshot says so")
	local copy = Swing.new()
	Swing.restore(copy, state)
	local ca, cw = copy:angleAndWeight()
	local sa, sw = swing:angleAndWeight()
	T.check(copy.phase == "Recovery" and copy.interrupted and copy.interrupts == 1 and copy.locked == false, "the restored swing agrees")
	T.check(math.abs(ca - sa) < 1e-9 and math.abs(cw - sw) < 1e-9, "same angle and weight")
	T.near(copy:recoveryTime(), Rule.Recovery, 1e-9, "same lowering length")
	advance(swing, pickups, 0.5)
	advance(copy, pickups, 0.5)
	T.check(swing.phase == "Idle" and copy.phase == "Idle" and copy.interrupts == 1, "both finish together")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 2. The server: a duel rig

type Pilot = {
	id: number,
	seq: number,
	aim: Vector3,
	pitch: number,
	actions: { [number]: DuelNet.Actions },
	log: { [number]: DuelNet.Tick },
	packets: { DuelNet.InputPacket },
}

type Rig = { session: DuelSession.Session, pilots: { Pilot }, frames: number }

local function at(x: number, z: number, facing: Vector3): DuelSession.Spawn
	return { position = Vector3.new(x, 0, z), facing = facing }
end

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

-- B (slot 2) holds the sword from its record 1. A (slot 1) has the rock at its feet when `rockForA`.
local function newRig(spawns: { DuelSession.Spawn }, rockForA: boolean?): Rig
	local session = DuelSession.new(world, spawns)
	session:join(1, "a")
	session:join(2, "b")
	session:drain()
	local pilots: { Pilot } = {}
	for slot = 1, 2 do
		pilots[slot] = { id = slot, seq = 0, aim = spawns[slot].facing, pitch = 0, actions = {}, log = {}, packets = {} }
	end
	local sword = session.items:itemAt(SWORD) :: Pickups.Item
	sword.position = Vector3.new(spawns[2].position.X + 0.4, sword.position.Y, spawns[2].position.Z)
	plan(pilots[2], 1, { pickup = SWORD })
	if rockForA then
		local rock = session.items:itemAt(ROCK) :: Pickups.Item
		rock.position = Vector3.new(spawns[1].position.X + 0.4, rock.position.Y, spawns[1].position.Z)
		plan(pilots[1], 1, { pickup = ROCK })
	end
	return { session = session, pilots = pilots, frames = 0 }
end

local function sendRecords(rig: Rig, p: Pilot, count: number)
	local ticks = {}
	local throws: { DuelNet.ThrowSample } = {}
	for i = 1, count do
		local seq = p.seq + i
		local tick = DuelNet.quantize(NONE, false, p.aim, p.pitch, false, p.actions[seq])
		p.log[seq] = tick
		table.insert(ticks, tick)
		if DuelNet.throws(tick) and #throws < DuelNet.MaxThrowSamples then
			table.insert(throws, { seq = seq, hand = HOLD })
		end
	end
	local packet: DuelNet.InputPacket = {
		first = p.seq + 1,
		ticks = ticks,
		ack = 0,
		hand = HOLD,
		throws = if #throws > 0 then throws else nil,
	}
	table.insert(p.packets, packet)
	rig.session:receive(p.id, DuelNet.decodeInput(DuelNet.encodeInput(packet)) :: DuelNet.InputPacket)
	p.seq += count
end

local function frame(rig: Rig)
	for _, p in rig.pilots do
		sendRecords(rig, p, 2)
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

local function itemOf(rig: Rig, index: number): Pickups.Item
	return rig.session.items:itemAt(index) :: Pickups.Item
end

-- A duel on the open floor: A at x -12 facing east, B at x -6 facing west, B with the sword.
local function duel(rockForA: boolean?): Rig
	return newRig({ at(-12, -8, EAST), at(-6, -8, WEST) }, rockForA)
end

-- B presses Attack (record `seq`) and keeps holding: its preparation is Held from then on.
local function pressB(rig: Rig, seq: number?)
	plan(rig.pilots[2], seq or (rig.pilots[2].seq + 3), { throw = true })
end

local function releaseB(rig: Rig)
	plan(rig.pilots[2], rig.pilots[2].seq + 1, { primaryUp = true })
end

local function untilPhase(rig: Rig, slot: number, phase: string, limit: number?): boolean
	for _ = 1, limit or 200 do
		if fighter(rig, slot).swing.phase == phase then
			return true
		end
		frame(rig)
	end
	return fighter(rig, slot).swing.phase == phase
end

-- Put the rock in flight toward B's `region` box from the west at `speed` (the rock's own flight does the rest). Returns the
-- last impact on B afterwards, if any, after running `frames`.
local function fling(rig: Rig, region: string, speed: number, frames: number?): DuelSession.ImpactLogEvent?
	local rock = itemOf(rig, ROCK)
	local target: Vector3? = nil
	for _, box in rig.session:bodyBoxes(2) do
		if box.region == region then
			target = box.center
			break
		end
	end
	local center = target :: Vector3
	local from = center - EAST * 3
	rock.status = "Held"
	rig.session.items.holders[rock.id] = 1
	local hand = DuelItems.newHand()
	hand.held = rock.order
	rig.session.items:drop(hand, { position = from - Vector3.new(0, from.Y, 0), facing = EAST, velocity = EAST * speed }, nil, 1)
	rock.position = from
	rock.velocity = EAST * speed
	rock.spin = Vector3.zero
	local before = #rig.session.impacts
	run(rig, frames or 6)
	local last: DuelSession.ImpactLogEvent? = nil
	for index = before + 1, #rig.session.impacts do
		if rig.session.impacts[index].target == 2 then
			last = rig.session.impacts[index]
		end
	end
	return last
end

local function heldB(rig: Rig)
	pressB(rig, 20)
	T.check(untilPhase(rig, 2, "Held", 80), "B's sword preparation is Held")
	run(rig, 3)
end

T.test("interrupt: a fast rock on the head, torso or an arm breaks the Held preparation once", function()
	for _, region in { "Head", "Torso", "LeftArm", "RightArm" } do
		local rig = duel()
		heldB(rig)
		local impact = fling(rig, region, 60)
		local swing = fighter(rig, 2).swing
		T.check(impact ~= nil and impact.speed >= Rule.MinSpeed, region .. ": a hard impact, speed " .. tostring(impact and impact.speed))
		T.check(
			impact ~= nil and table.find(Rule.Regions, impact.region :: string) ~= nil,
			region .. ": the region it met is an interrupting one: " .. tostring(impact and impact.region)
		)
		T.check(
			swing.interrupts == 1 and swing.interrupted and swing.phase == "Recovery" and swing.swings == 0,
			region .. ": interrupted once, phase " .. swing.phase
		)
		T.note(
			string.format(
				"interrupt %s: impact %s at %.1f studs/s",
				region,
				tostring(impact and impact.region),
				impact and impact.speed or 0
			)
		)
	end
end)

T.test("interrupt: a slow rock or a leg hit does not interrupt", function()
	local slow = duel()
	heldB(slow)
	local impact = fling(slow, "Torso", Rule.MinSpeed - 8)
	T.check(impact ~= nil and impact.speed < Rule.MinSpeed, "a quick toss's speed " .. tostring(impact and impact.speed))
	T.check(fighter(slow, 2).swing.interrupts == 0 and fighter(slow, 2).swing.phase == "Held", "a toss below the threshold: still Held")
	for _, region in { "LeftLeg", "RightLeg" } do
		local rig = duel()
		heldB(rig)
		local legs = fling(rig, region, 70)
		T.check(legs ~= nil and legs.speed >= Rule.MinSpeed, region .. ": a hard hit")
		T.check(
			fighter(rig, 2).swing.interrupts == 0 and fighter(rig, 2).swing.phase == "Held",
			region .. ": a leg hit leaves the preparation (" .. tostring(legs and legs.region) .. ")"
		)
	end
end)

T.test("interrupt: Windup, Active and Recovery follow through under a hard rock", function()
	for _, phase in { "Windup", "Active", "Recovery" } do
		local rig = duel()
		heldB(rig)
		run(rig, 15) -- long enough to be the committed cut
		releaseB(rig)
		T.check(untilPhase(rig, 2, phase, 120), "reached " .. phase)
		local swing = fighter(rig, 2).swing
		local impact = fling(rig, "Torso", 70, 2)
		T.check(impact ~= nil, phase .. ": the rock struck B")
		T.check(swing.interrupts == 0, phase .. ": no interruption")
		run(rig, 90)
		T.check(swing.swings == 1 and swing.interrupts == 0 and swing.phase == "Idle", phase .. ": the cut followed through")
	end
end)

T.test("interrupt: a crate-blocked rock does not interrupt", function()
	local rig = newRig({ at(-12, -8, EAST), at(0, -3.2, Vector3.new(0, 0, 1)) })
	pressB(rig, 20)
	T.check(untilPhase(rig, 2, "Held", 80), "B is Held behind the crate")
	run(rig, 3)
	local rock = itemOf(rig, ROCK)
	rock.status = "Held"
	rig.session.items.holders[rock.id] = 1
	local hand = DuelItems.newHand()
	hand.held = rock.order
	local from = Vector3.new(0, 0.5, 4.0)
	rig.session.items:drop(
		hand,
		{ position = Vector3.new(0, 0, 4.0), facing = Vector3.new(0, 0, -1), velocity = Vector3.new(0, 0, -60) },
		nil,
		1
	)
	rock.position = from
	rock.velocity = Vector3.new(0, 0, -60)
	rock.spin = Vector3.zero
	run(rig, 20)
	local arena, onB = 0, 0
	for _, impact in rig.session.impacts do
		if impact.target == 0 then
			arena += 1
		elseif impact.target == 2 then
			onB += 1
		end
	end
	T.check(arena >= 1 and onB == 0, "the crate took it: " .. arena .. " arena impacts, " .. onB .. " on B")
	T.check(fighter(rig, 2).swing.interrupts == 0 and fighter(rig, 2).swing.phase == "Held", "B's preparation stands")
end)

T.test("interrupt: delivery repeated or replayed cannot interrupt twice; Immunity 0.8 s, then it can happen again", function()
	local rig = duel()
	heldB(rig)
	local swing = fighter(rig, 2).swing
	local first = fling(rig, "Torso", 70)
	T.check(first ~= nil and swing.interrupts == 1, "the first rock interrupts")
	local until0 = fighter(rig, 2).interruptUntil
	T.near(until0 - rig.session.time, Rule.Immunity, 0.2, "the immunity runs from the interruption")
	-- Every packet B and A ever sent arrives again (duplicate delivery): no second effect.
	for _, p in rig.pilots do
		for _, packet in p.packets do
			rig.session:receive(p.id, DuelNet.decodeInput(DuelNet.encodeInput(packet)) :: DuelNet.InputPacket)
		end
	end
	run(rig, 4)
	T.check(swing.interrupts == 1, "replayed packets do not interrupt again")
	-- B recovers, releases and prepares again; a rock inside the immunity does nothing.
	T.check(untilPhase(rig, 2, "Idle", 80), "the lowering ends in Idle (the held Attack does not restart a cut)")
	T.check(swing.swings == 0, "no cut started from the still-held Attack")
	releaseB(rig)
	run(rig, 3)
	pressB(rig)
	T.check(untilPhase(rig, 2, "Held", 40), "a fresh press prepares again")
	T.check(rig.session.time < fighter(rig, 2).interruptUntil, "still inside the immunity")
	fling(rig, "Torso", 70)
	T.check(swing.interrupts == 1 and swing.phase == "Held", "a second hard rock inside 0.8 s does not interrupt")
	-- Past the immunity it can.
	while rig.session.time < fighter(rig, 2).interruptUntil + 0.05 do
		frame(rig)
	end
	T.check(swing.phase == "Held", "still preparing")
	fling(rig, "Torso", 70)
	T.check(swing.interrupts == 2 and swing.phase == "Recovery", "past the immunity the next hard rock interrupts again")
	T.note(
		string.format(
			"interrupt immunity: interruptUntil %.2f s after the first, interrupts 2 after the third rock",
			until0 - (rig.session.time - 0)
		)
	)
end)

T.test("interrupt: repeated rock throws are limited to one interruption per immunity window", function()
	local rig = duel()
	heldB(rig)
	local swing = fighter(rig, 2).swing
	local start = rig.session.time
	local flung = 0
	-- Press again whenever the swing is idle; throw a rock every 0.2 s for 3 s.
	for n = 1, 15 do
		if swing.phase == "Idle" then
			pressB(rig)
		end
		run(rig, 6)
		if swing.phase == "Held" then
			fling(rig, "Torso", 70, 6)
			flung += 1
		else
			run(rig, 6)
		end
		local _ = n
	end
	local elapsed = rig.session.time - start
	local ceiling = math.ceil(elapsed / Rule.Immunity)
	T.check(
		swing.interrupts >= 2 and swing.interrupts <= ceiling,
		string.format("%d interruptions in %.1f s (limit %d)", swing.interrupts, elapsed, ceiling)
	)
	T.check(swing.swings == 0, "and no cut ever started")
	T.note(
		string.format(
			"interrupt repeats: %d rocks in %.1f s gave %d interruptions (one per %.1f s at most)",
			flung,
			elapsed,
			swing.interrupts,
			Rule.Immunity
		)
	)
end)

T.test("interrupt: the pose carries it, and the owner's snapshot plus replay reaches the server's swing", function()
	local checked = 0
	for _, wait in { 1, 3, 6, 12, 24, 40 } do
		local rig = duel()
		heldB(rig)
		fling(rig, "Torso", 70, 2)
		run(rig, wait)
		local pose =
			DuelNet.decodePose(DuelNet.encodePose(rig.session.time, rig.session:poseSources(), rig.session:poseItems())) :: DuelNet.Pose
		local mine = pose.fighters[2]
		local f = fighter(rig, 2)
		local want = f.swing:capture()
		T.check(
			mine.swing.interrupts == want.interrupts and mine.swing.interrupted == want.interrupted,
			"wait " .. wait .. ": the pose carries interrupts and the flag"
		)
		T.check(mine.swing.interrupts == 1, "wait " .. wait .. ": serial 1")
		local cut = Swing.new(nil)
		Swing.restore(cut, mine.swing)
		local hand = DuelItems.copyHand(mine.hand)
		run(rig, 5) -- the server moves on; the client has already sent these records
		for seq = mine.lastSeq + 1, f.nextSeq - 1 do
			local state = f.controller:getState()
			DuelEdges.stepFighter(hand, cut, {
				tick = rig.pilots[2].log[seq],
				dt = STEP,
				onFeet = true,
				waist = Swing.waist(state.position, state.crouch, state.stumbleBlend),
			})
		end
		local ca, cw = cut:angleAndWeight()
		local sa, sw = f.swing:angleAndWeight()
		T.check(
			cut.phase == f.swing.phase and cut.interrupts == f.swing.interrupts,
			string.format("wait %d: %s vs %s", wait, cut.phase, f.swing.phase)
		)
		T.check(math.abs(ca - sa) < 1e-4 and math.abs(cw - sw) < 1e-4, string.format("wait %d: angle %.5f vs %.5f", wait, ca, sa))
		T.check(hand.held == f.hand.held and hand.mode == f.hand.mode, "wait " .. wait .. ": the hand agrees")
		checked += 1
	end
	T.note("interrupt: " .. checked .. " owner snapshots (Recovery to Idle) restored and replayed to the server's swing")
end)

T.test("interrupt: a real thrown rock interrupts, and throws, pickups and a new cut still work afterwards", function()
	local rig = duel(true)
	pressB(rig, 20)
	local a = rig.pilots[1]
	a.pitch = -0.2
	plan(a, 8, { powerDown = true })
	plan(a, 70, { powerUp = true }) -- a full charge
	plan(a, 74, { throw = true })
	for _ = 1, 300 do
		frame(rig)
		if fighter(rig, 2).swing.interrupts > 0 then
			break
		end
	end
	local swing = fighter(rig, 2).swing
	local onB: DuelSession.ImpactLogEvent? = nil
	for _, impact in rig.session.impacts do
		if impact.target == 2 then
			onB = impact
		end
	end
	T.check(
		swing.interrupts == 1 and onB ~= nil and onB.speed >= Rule.MinSpeed,
		"the thrown rock broke it: " .. tostring(onB and onB.speed)
	)
	T.check(rig.session.items.thrown == 1 and itemOf(rig, ROCK).throws == 1, "one throw")
	T.check(fighter(rig, 2).hand.held == SWORD, "B still holds the sword")
	T.check(untilPhase(rig, 2, "Idle", 80) and swing.swings == 0, "B's lowering ends and no cut began")
	-- The rock lies where it bounced: A picks it up and throws again (a slow toss), B is not interrupted a second time, and the
	-- thrower's own throw state is intact.
	run(rig, 120)
	local rock = itemOf(rig, ROCK)
	T.check(rock.status == "Grounded", "the rock settled: " .. rock.status)
	local reach = fighter(rig, 1).controller:getState().position
	rock.position = Vector3.new(reach.X + 0.4, rock.position.Y, reach.Z)
	plan(a, a.seq + 2, { pickup = ROCK })
	run(rig, 6)
	T.check(fighter(rig, 1).hand.held == ROCK, "A picks the rock up again")
	plan(a, a.seq + 2, { powerDown = true })
	plan(a, a.seq + 8, { powerUp = true })
	plan(a, a.seq + 12, { throw = true })
	run(rig, 80)
	T.check(rig.session.items.thrown == 2, "and throws it again")
	-- B releases the held Attack and starts a normal cut afterwards.
	releaseB(rig)
	run(rig, 3)
	pressB(rig)
	run(rig, 10)
	releaseB(rig)
	run(rig, 90)
	T.check(swing.swings == 1 and swing.interrupts == 1, "B's new cut is a normal one, one swing counted")
end)

-- Only a Rock interrupts (Tuning.Interrupt.Item). The sword is the only other item, and B holds it, so a thrown sword cannot be
-- put in the way of a Held cut here; the rule is the item comparison itself, which is checked by naming another item.
T.test("interrupt: the item named in Tuning.Interrupt decides; a rock with another item named interrupts nothing", function()
	T.check(Rule.Item == "Rock", "only a thrown rock interrupts")
	local original = Rule.Item
	local rig = duel()
	heldB(rig);
	(Rule :: any).Item = "Sword"
	local impact = fling(rig, "Torso", 60);
	(Rule :: any).Item = original
	local swing = fighter(rig, 2).swing
	T.check(impact ~= nil and impact.speed >= Rule.MinSpeed and impact.item == "Rock", "a hard rock hit the torso")
	T.check(swing.interrupts == 0 and swing.phase == "Held", "with the sword named, a rock does not interrupt")
	local again = duel()
	heldB(again)
	fling(again, "Torso", 60)
	T.check(fighter(again, 2).swing.interrupts == 1, "with the Rock named it does")
end)

-- The release record against the rock's impact, one server step at a time. A release strictly before the impact has
-- committed the cut (Windup): it follows through; from the impact's step on the preparation is still Held and breaks. The
-- boundary is monotone, and exactly one of the two outcomes happens.
T.test("interrupt: the release record against the impact step: committed before it, interrupted from it, one outcome", function()
	local probe = duel()
	heldB(probe)
	local before = #probe.session.impacts
	fling(probe, "Torso", 60, 1)
	local impactSeq = 0
	for _ = 1, 20 do
		if #probe.session.impacts > before then
			impactSeq = fighter(probe, 2).nextSeq - 1
			break
		end
		frame(probe)
	end
	T.check(impactSeq > 0, "set-up: the impact step is found: record " .. impactSeq)
	local outcomes = {}
	local firstInterrupted: number? = nil
	for k = -8, 8 do
		local rig = duel()
		plan(rig.pilots[2], impactSeq + k, { primaryUp = true })
		heldB(rig)
		fling(rig, "Torso", 60, 12)
		local swing = fighter(rig, 2).swing
		local committed = swing.swings
		local broken = swing.interrupts
		T.check(committed + broken == 1, string.format("release %+d: exactly one outcome (swings %d, interrupts %d)", k, committed, broken))
		outcomes[k] = broken == 1
		if broken == 1 and firstInterrupted == nil then
			firstInterrupted = k
		end
	end
	local monotone = true
	for k = -8, 8 do
		if firstInterrupted ~= nil and (outcomes[k] == true) ~= (k >= firstInterrupted) then
			monotone = false
		end
	end
	T.check(firstInterrupted ~= nil and monotone, "committed before a boundary and interrupted from it, with no flip-flop")
	T.note(
		string.format(
			"interrupt ordering: impact seen at B record %d; a release at record %+d or later is interrupted, earlier ones follow through",
			impactSeq,
			firstInterrupted or 99
		)
	)
end)
