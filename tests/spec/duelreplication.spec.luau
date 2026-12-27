--!strict
-- Pass 4 Task 1 Phase 3: injury and equipment state as every client sees it. One server broadcast per frame goes
-- through the real codec (DuelNet.encodePose) to several observers, each with its own PoseBuffer and the client's
-- first-sighting cue rule (Duel.luau showCue). Reconnects are DuelSession:leave then :join.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local DuelNet = require(Shared.DuelNet)
local DuelEdges = require(Shared.DuelEdges)
local DuelSession = require(Shared.DuelSession)
local Pickups = require(Shared.Pickups)
local PoseBuffer = require(Shared.PoseBuffer)
local PracticeTarget = require(Shared.PracticeTarget)
local DuelInjury = require(Shared.DuelInjury)

local FRAME = 1 / 60
local NONE = Vector3.new(0, 0, 0)
local NORTH, SOUTH = Vector3.new(0, 0, -1), Vector3.new(0, 0, 1)
local world = World.fromLayout(Tuning.Arena.Boxes)
local SWORD = 1
local HEAD, TORSO, RIGHT_ARM, LEFT_LEG, RIGHT_LEG = 1, 2, 4, 5, 6

local HOLD: DuelNet.HandReport = DuelNet.quantizeHand({
	item = Vector3.new(1.2, 4.2, -1.0),
	right = Vector3.new(1, 0, 0),
	up = Vector3.new(0, 1, 0),
	view = Vector3.new(3, 6.3, 14),
}) :: DuelNet.HandReport

-- ---------------------------------------------------------------------------------------------------------
-- Rig (copied from duelinjury.spec.luau / duelcombat.spec.luau)

type Pilot = {
	id: number,
	seq: number,
	aim: Vector3,
	pitch: number,
	actions: { [number]: DuelNet.Actions },
	move: ((seq: number) -> Vector3)?,
	paused: boolean,
}

type Observer = {
	buffer: PoseBuffer.PoseBuffer,
	cueSeen: { [number]: number }, -- Duel.luau's cueSeen: per slot, the newest serial already shown
	cues: { [number]: number }, -- per slot: how many cues this observer would have shown
	polls: number,
}

type Rig = { session: DuelSession.Session, pilots: { Pilot }, frames: number, observers: { Observer } }

local function at(x: number, z: number, facing: Vector3): DuelSession.Spawn
	return { position = Vector3.new(x, 0, z), facing = facing }
end

local function newPilot(id: number, facing: Vector3): Pilot
	return { id = id, seq = 0, aim = facing, pitch = 0, actions = {}, move = nil, paused = false }
end

-- Two fighters; the sword lies at the `armSlot` fighter's feet and is picked up with its record 1.
local function newRig(spawns: { DuelSession.Spawn }, armSlot: number): Rig
	local session = DuelSession.new(world, spawns)
	session:join(1, "a")
	session:join(2, "b")
	session:drain()
	local sword = session.items:itemAt(SWORD) :: Pickups.Item
	sword.position = Vector3.new(spawns[armSlot].position.X + 0.4, sword.position.Y, spawns[armSlot].position.Z)
	local pilots = { newPilot(1, spawns[1].facing), newPilot(2, spawns[2].facing) }
	pilots[armSlot].actions[1] = { pickup = SWORD }
	return { session = session, pilots = pilots, frames = 0, observers = {} }
end

local function newObserver(): Observer
	return { buffer = PoseBuffer.new(), cueSeen = {}, cues = {}, polls = 0 }
end

local function sendRecords(rig: Rig, p: Pilot, count: number)
	local ticks = {}
	local throws: { DuelNet.ThrowSample } = {}
	for i = 1, count do
		local seq = p.seq + i
		local move = if p.move then (p.move :: (number) -> Vector3)(seq) else NONE
		local tick = DuelNet.quantize(move, false, p.aim, p.pitch, false, p.actions[seq])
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
	rig.session:receive(p.id, DuelNet.decodeInput(DuelNet.encodeInput(packet)) :: DuelNet.InputPacket)
	p.seq += count
end

-- The client's showCue rule: a fighter's first snapshot only records the serial; a later change is one new cue.
local function takeCue(o: Observer, fighter: DuelNet.PoseFighter)
	local slot = fighter.slot
	local cue = fighter.lastHit
	local seen = o.cueSeen[slot]
	if seen == nil then
		o.cueSeen[slot] = if cue then cue.serial else 0
		return
	end
	if cue == nil or cue.serial == seen then
		return
	end
	o.cueSeen[slot] = cue.serial
	o.cues[slot] = (o.cues[slot] or 0) + 1
end

-- The one packet the server broadcasts (DuelServer's FireAllClients): every observer decodes its own copy.
local function broadcast(rig: Rig)
	local data = DuelNet.encodePose(rig.session.time, rig.session:poseSources(), rig.session:poseItems())
	for _, o in rig.observers do
		local pose = DuelNet.decodePose(data) :: DuelNet.Pose
		-- A fighter who is new to the observer (a new assignment, or a slot never seen) starts its cue record afresh.
		for _, fighter in pose.fighters do
			local last = o.buffer:latest(fighter.slot)
			if last == nil or last.assignment ~= fighter.assignment or last.userId ~= fighter.userId then
				o.cueSeen[fighter.slot] = nil
			end
		end
		o.buffer:push(pose)
		for _, fighter in pose.fighters do
			takeCue(o, fighter)
		end
		o.polls += 1
	end
end

local function frame(rig: Rig)
	for _, p in rig.pilots do
		if not p.paused then
			sendRecords(rig, p, 2)
		end
	end
	rig.session:step(FRAME)
	rig.session:drain()
	broadcast(rig)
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

local function tap(p: Pilot, seq: number)
	plan(p, seq, { throw = true })
	plan(p, seq + 1, { primaryUp = true })
end

local function itemOf(rig: Rig, index: number): Pickups.Item
	return rig.session.items:itemAt(index) :: Pickups.Item
end

local function nearBreak(rig: Rig, slot: number, region: number)
	local state = fighter(rig, slot).injury.damage.regions[PracticeTarget.REGIONS[region]]
	state.damage = state.threshold - 1
end

local function line(values: { number }): string
	return table.concat(values, ",")
end

local function v3(v: Vector3): string
	return string.format("%.5f/%.5f/%.5f", v.X, v.Y, v.Z)
end

-- Everything an observer reads about a fighter that replication must carry, as one string.
local function fighterSig(f: DuelNet.PoseFighter): string
	local cue = f.lastHit
	local cueText = "nocue"
	if cue then
		cueText = string.format(
			"%d|%d|%d|%s|%s|%s|%s|%s",
			cue.serial,
			cue.swing,
			cue.target,
			tostring(cue.region),
			cue.part,
			cue.result,
			cue.cut,
			v3(cue.point)
		)
	end
	return string.format(
		"slot %d as %d uid %d mode %s dmg %s legs %s/%s destroyed %s hand %d/%s cue %s",
		f.slot,
		f.assignment,
		f.userId,
		f.mode,
		line(f.damage),
		tostring(f.legMissing[1]),
		tostring(f.legMissing[2]),
		tostring(f.destroyed),
		f.hand.held,
		f.hand.mode,
		cueText
	)
end

local function itemsSig(items: { [number]: DuelNet.PoseItem }): string
	local parts = {}
	for index = 1, #Tuning.Pickups.Items do
		local item = items[index]
		if item then
			table.insert(parts, string.format("%d:%s:%d:%s", item.index, item.status, item.holder, v3(item.position)))
		end
	end
	return table.concat(parts, " ")
end

local function observed(o: Observer, slot: number): DuelNet.PoseFighter
	return o.buffer:latest(slot) :: DuelNet.PoseFighter
end

local function observedItems(o: Observer): { [number]: DuelNet.PoseItem }
	return o.buffer:latestItems() :: { [number]: DuelNet.PoseItem }
end

-- Two observers of the same broadcast agree on every slot and every item.
local function agree(a: Observer, b: Observer, slots: { number }, what: string)
	for _, slot in slots do
		local sa, sb = fighterSig(observed(a, slot)), fighterSig(observed(b, slot))
		T.check(sa == sb, what .. ": slot " .. slot .. " differs: [" .. sa .. "] vs [" .. sb .. "]")
	end
	local ia, ib = itemsSig(observedItems(a)), itemsSig(observedItems(b))
	T.check(ia == ib, what .. ": items differ: [" .. ia .. "] vs [" .. ib .. "]")
end

-- The server's truth for a slot, as the same signature (cue text from the server's lastHit, quantized as the wire does).
local function truthMatches(o: Observer, rig: Rig, slot: number, what: string)
	local f = fighter(rig, slot)
	local seen = observed(o, slot)
	T.check(line(seen.damage) == line(f.injury:values()), what .. ": damage " .. line(seen.damage) .. " vs " .. line(f.injury:values()))
	local state = f.controller:getState()
	T.check(
		seen.legMissing[1] == state.legMissing[1] and seen.legMissing[2] == state.legMissing[2],
		what .. ": legMissing matches the server"
	)
	T.check(seen.destroyed == (state.destroyed ~= nil), what .. ": destroyed matches the server")
	T.check(seen.hand.held == f.hand.held and seen.hand.mode == f.hand.mode, what .. ": hand matches the server")
	local items = observedItems(o)
	for _, item in rig.session:poseItems() do
		local got = items[item.index]
		T.check(
			got ~= nil and got.status == item.status and got.holder == item.holder and (got.position - item.position).Magnitude < 0.05,
			what .. ": item " .. item.index .. " matches the server"
		)
	end
	local cue = seen.lastHit
	local serverCue = f.lastHit
	T.check((cue == nil) == (serverCue == nil), what .. ": lastHit presence matches")
	if cue and serverCue then
		T.check(
			cue.serial == serverCue.serial and cue.region == serverCue.region and cue.result == serverCue.result,
			what .. ": lastHit serial, region and result match"
		)
		T.check((cue.point - serverCue.point).Magnitude < 0.05, what .. ": lastHit point matches")
	end
end

-- ---------------------------------------------------------------------------------------------------------
-- The scripted duel. A (slot 1) has a stand-in sword in hand (a real duel has one sword; only A's swing reads the item);
-- B (slot 2) holds the real one. A stands behind-left of B and cuts its right arm.

local function armRig(): Rig
	local rig = newRig({ at(-10.74, -10.45, Vector3.new(0.5, 0, 0.866).Unit), at(-6.5, -7.0, SOUTH) }, 2)
	fighter(rig, 1).hand.held = SWORD
	rig.observers = { newObserver(), newObserver() }
	return rig
end

local function hits(rig: Rig): number
	return #rig.session.hits
end

-- Cut once with the given pitch and wait for the contact to resolve; returns the new HitEvent if there is one.
local function cut(rig: Rig, pitch: number): DuelSession.HitEvent?
	local a = rig.pilots[1]
	local before = hits(rig)
	a.pitch = pitch
	tap(a, a.seq + 6)
	run(rig, 50)
	return if hits(rig) > before then rig.session.hits[hits(rig)] else nil
end

-- A walks to the loose sword and picks it up (copied from duelinjury.spec.luau, section 5).
local function fetchSword(rig: Rig)
	local fa = fighter(rig, 1)
	local a = rig.pilots[1]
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
	a.move = nil
end

-- A backs away from B until `distance` studs apart (a cut from closer meets B at the hilt, which deals no damage).
local function standOff(rig: Rig, distance: number)
	local fa, fb = fighter(rig, 1), fighter(rig, 2)
	local a = rig.pilots[1]
	local function away(): Vector3
		local d = (fa.controller:getState().position - fb.controller:getState().position) * Vector3.new(1, 0, 1)
		return d
	end
	a.move = function(_: number): Vector3
		local d = away()
		return if d.Magnitude >= distance or d.Magnitude < 1e-3 then NONE else d.Unit
	end
	for _ = 1, 300 do
		frame(rig)
	end
	a.move = nil
end

-- Aim A at B and try cuts until one of `regions` of B breaks (B stands still). A cut that lands on one of them without
-- breaking it is repeated with that region one hit short. Returns the contact that broke it.
local function breakRegion(rig: Rig, regions: { number }, pitches: { number }): DuelSession.HitEvent?
	local fa, fb = fighter(rig, 1), fighter(rig, 2)
	local a = rig.pilots[1]
	local toB = (fb.controller:getState().position - fa.controller:getState().position) * Vector3.new(1, 0, 1)
	a.aim = toB.Unit
	local function broke(hit: DuelSession.HitEvent?): boolean
		return hit ~= nil and hit.damage ~= nil and (hit.damage :: DuelSession.HitDamage).broke
	end
	for _, pitch in pitches do
		local hit = cut(rig, pitch)
		for _, region in regions do
			if hit and hit.region == PracticeTarget.REGIONS[region] then
				if broke(hit) then
					return hit
				end
				nearBreak(rig, 2, region)
				hit = cut(rig, pitch)
				if broke(hit) then
					return hit
				end
			end
		end
	end
	return nil
end

T.test("duelreplication: two observers of one broadcast agree through a cut, a drop, a pickup, a leg break and a restore", function()
	local rig = armRig()
	local o1, o2 = rig.observers[1], rig.observers[2]
	local fb = fighter(rig, 2)
	run(rig, 20)
	agree(o1, o2, { 1, 2 }, "start")
	T.check(observed(o1, 2).hand.held == SWORD and observedItems(o1)[SWORD].holder == 2, "B holds the sword at the start")

	-- 1. A clean cut on B's right arm.
	local first = cut(rig, -0.3)
	T.check(first ~= nil and first.region == "RightArm" and first.result == "clean", "a clean arm cut")
	agree(o1, o2, { 1, 2 }, "clean cut")
	truthMatches(o1, rig, 2, "clean cut")
	T.check(observed(o1, 2).damage[RIGHT_ARM] == 2 and observed(o1, 1).lastHit ~= nil, "2 of 3 on the arm, the impact on A's pose")
	T.check(observed(o1, 1).lastHit.region == "RightArm" and observed(o1, 1).lastHit.result == "clean", "the impact's region and result")
	T.check(o1.cues[1] == 1 and o2.cues[1] == 1, "each observer showed that one cue once")
	T.check(observed(o1, 2).hand.held == SWORD, "B still holds the sword")

	-- 2. The grip arm breaks and drops the sword.
	local second = cut(rig, -0.3)
	T.check(second ~= nil and second.region == "RightArm", "the second cut lands on the arm")
	agree(o1, o2, { 1, 2 }, "grip break")
	truthMatches(o1, rig, 2, "grip break")
	T.check(observed(o1, 2).damage[RIGHT_ARM] >= 3 and observed(o1, 2).hand.held == 0, "arm broken, hand empty")
	T.check(observedItems(o1)[SWORD].status ~= "Held" and observedItems(o1)[SWORD].holder == 0, "the sword is unowned")
	T.check(rig.session.items.dropped == 1, "dropped once")
	T.check(o1.cues[1] == 2 and o2.cues[1] == 2, "two cues in all")

	-- 3. A picks the sword up.
	fetchSword(rig)
	agree(o1, o2, { 1, 2 }, "pickup")
	truthMatches(o2, rig, 1, "pickup")
	T.check(observed(o1, 1).hand.held == SWORD and observedItems(o1)[SWORD].holder == 1, "A holds the sword")
	T.check(observed(o1, 2).hand.held == 0, "B holds nothing")

	-- 4. A leg break.
	standOff(rig, 4.0) -- the blade reaches about a stud farther now: from 1.5 studs a leg cut is a hilt contact
	local legHit = breakRegion(rig, { LEFT_LEG, RIGHT_LEG }, { -1.2, -1.0, -1.4, -0.8, -1.6 })
	T.check(legHit ~= nil, "a leg break was reached: " .. line(fb.injury:values()))
	agree(o1, o2, { 1, 2 }, "leg break")
	truthMatches(o1, rig, 2, "leg break")
	T.check(
		observed(o2, 2).legMissing[1] ~= observed(o2, 2).legMissing[2],
		"one leg gone in the pose: " .. fighterSig(observed(o2, 2)) .. " hit " .. tostring((legHit :: DuelSession.HitEvent).region)
	)

	-- 5. A terminal hit, then the restore.
	standOff(rig, 4.5)
	local fatal = breakRegion(rig, { TORSO, HEAD }, { 0.0, 0.2, -0.3, 0.4, -0.1, 0.6 })
	T.check(fatal ~= nil and fb.injury:destroyed(), "B is destroyed: " .. line(fb.injury:values()))
	agree(o1, o2, { 1, 2 }, "terminal hit")
	truthMatches(o1, rig, 2, "terminal hit")
	T.check(observed(o1, 2).destroyed and observed(o2, 2).destroyed, "both observers see destroyed")
	local serial = (observed(o1, 1).lastHit :: DuelNet.HitCue).serial
	run(rig, 330)
	agree(o1, o2, { 1, 2 }, "restore")
	truthMatches(o1, rig, 2, "restore")
	T.check(not observed(o1, 2).destroyed and line(observed(o1, 2).damage) == "0,0,0,0,0,0", "B is whole again")
	T.check(not observed(o1, 2).legMissing[1] and not observed(o1, 2).legMissing[2], "both legs back")
	T.check((observed(o1, 1).lastHit :: DuelNet.HitCue).serial == serial, "A's impact is unchanged by the restore")
	T.check(o1.cues[1] == o2.cues[1], "both observers showed the same number of cues")
	T.note("duelreplication sequence: A's cues " .. tostring(o1.cues[1]) .. ", frames " .. rig.frames)
end)

-- ---------------------------------------------------------------------------------------------------------
-- 2. Movement consequences in the pose

local function legRig(): Rig
	local rig = newRig({ at(-10.24, -2.26, NORTH), at(-6.5, -6.0, SOUTH) }, 1)
	rig.pilots[1].aim = Vector3.new(2.5, 0, -2.5).Unit
	rig.observers = { newObserver() }
	return rig
end

local function poseSpeed(o: Observer, slot: number): number
	local v = observed(o, slot).velocity
	return math.sqrt(v.X * v.X + v.Z * v.Z)
end

T.test("duelreplication: the pose carries the consequences: hop after one leg, crawl after two, destroyed Fallen", function()
	-- One leg.
	local rig = legRig()
	local a, b = rig.pilots[1], rig.pilots[2]
	local o = rig.observers[1]
	nearBreak(rig, 2, RIGHT_LEG)
	a.pitch = -1.2
	tap(a, 20)
	b.move = function(seq: number): Vector3
		return if seq >= 100 then Vector3.new(-1, 0, 0) else NONE
	end
	local hop = 0
	for _ = 1, 200 do
		frame(rig)
		hop = math.max(hop, if rig.frames > 60 then poseSpeed(o, 2) else 0)
	end
	local pose = observed(o, 2)
	T.check(pose.legMissing[2] == true and pose.legMissing[1] == false and pose.damage[RIGHT_LEG] == 4, "one leg lost in the pose")
	T.check(hop <= Tuning.Injury.HopSpeed + 0.5 and hop > 1.5, string.format("hop speed in the pose: %.2f", hop))

	-- Both legs.
	local rig2 = legRig()
	local a2, b2 = rig2.pilots[1], rig2.pilots[2]
	local o2 = rig2.observers[1]
	nearBreak(rig2, 2, RIGHT_LEG)
	nearBreak(rig2, 2, LEFT_LEG)
	tap(a2, 20)
	tap(a2, 100)
	b2.move = function(seq: number): Vector3
		return if seq >= 160 then Vector3.new(-1, 0, 0) else NONE
	end
	for _ = 1, 100 do
		a2.pitch = if rig2.frames < 50 then -1.2 else -1.0
		frame(rig2)
	end
	local crawl = 0
	for _ = 1, 160 do
		frame(rig2)
		crawl = math.max(crawl, poseSpeed(o2, 2))
	end
	local pose2 = observed(o2, 2)
	T.check(pose2.legMissing[1] and pose2.legMissing[2], "both legs lost in the pose")
	T.check(crawl <= Tuning.Injury.CrawlSpeed + 0.5 and crawl > 0.5, string.format("crawl speed in the pose: %.2f", crawl))
	T.check(crawl < hop, string.format("crawl %.2f is slower than hop %.2f", crawl, hop))

	-- Destroyed (a head break from the front, as duelinjury.spec does).
	local rig3 = newRig({ at(-6.5, -3.5, NORTH), at(-6.5, -7.5, SOUTH) }, 1)
	rig3.observers = { newObserver() }
	local o3 = rig3.observers[1]
	nearBreak(rig3, 2, HEAD)
	rig3.pilots[1].pitch = 0.5
	tap(rig3.pilots[1], 20)
	run(rig3, 70)
	local down = observed(o3, 2)
	T.check(down.destroyed and down.damage[HEAD] == 2, "destroyed in the pose: " .. fighterSig(down))
	T.check(down.mode == "Fallen", "a destroyed fighter shows mode Fallen, got " .. down.mode)
	truthMatches(o3, rig3, 2, "destroyed")
	T.note(string.format("duelreplication movement: hop peak %.2f, crawl peak %.2f, destroyed mode %s", hop, crawl, down.mode))
end)

-- ---------------------------------------------------------------------------------------------------------
-- 3. A mid-duel observer

-- The sequence up to a leg break: a clean cut, the grip arm breaking, A taking the sword, B losing a leg.
local function injuredRig(): Rig
	local rig = armRig()
	cut(rig, -0.3)
	cut(rig, -0.3)
	fetchSword(rig)
	standOff(rig, 4.0)
	breakRegion(rig, { LEFT_LEG, RIGHT_LEG }, { -1.2, -1.0, -1.4, -0.8, -1.6 })
	run(rig, 30)
	return rig
end

T.test("duelreplication: an observer joining mid-duel sees the injuries and items, and shows no old cue", function()
	local rig = injuredRig()
	local fb, fa = fighter(rig, 2), fighter(rig, 1)
	T.check(fb.injury:legs() == 1 and fb.injury:isBroken("RightArm") and fa.hand.held == SWORD, "setup: injuries and a drop happened")
	local serial = (fa.lastHit :: DuelNet.HitCue).serial
	T.check(serial >= 3, "setup: A has several hits behind it: serial " .. serial)
	local late = newObserver()
	table.insert(rig.observers, late)
	broadcast(rig) -- the late observer's first pose
	local early = rig.observers[1]
	agree(early, late, { 1, 2 }, "first pose")
	truthMatches(late, rig, 2, "first pose")
	truthMatches(late, rig, 1, "first pose")
	local seen = observed(late, 2)
	local injury = DuelInjury.fromDamage(seen.damage)
	T.check(
		injury:gripSide() == fb.injury:gripSide() and injury:legs() == 1 and injury:canCommit() == fb.injury:canCommit(),
		"the grip side, legs and quick-cut-only rules read from the pose match the server"
	)
	T.check(seen.legMissing[1] ~= seen.legMissing[2], "the missing leg is shown")
	local items = observedItems(late)
	T.check(items[SWORD].holder == 1 and items[SWORD].status == "Held", "the sword's holder is A")
	T.check(late.cues[1] == nil and late.cues[2] == nil, "the existing lastHit is not a new cue")
	T.check(late.cueSeen[1] == serial, "it only recorded the serial")
	run(rig, 40)
	T.check(late.cues[1] == nil, "still no cue while A does not cut")
	-- A new cut is a cue, on the late observer as on the early one.
	local before = early.cues[1] or 0
	cut(rig, 0.0)
	T.check((early.cues[1] or 0) == before + 1 and late.cues[1] == 1, "a new cut is one cue for both")
	agree(early, late, { 1, 2 }, "after a new cut")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 4. Reconnects

-- B holds the sword and has lost a leg; A is slightly hurt (setup).
local function holdingRig(): Rig
	local rig = newRig({ at(-10.24, -2.26, NORTH), at(-6.5, -6.0, SOUTH) }, 2)
	fighter(rig, 1).hand.held = SWORD -- A's stand-in
	rig.pilots[1].aim = Vector3.new(2.5, 0, -2.5).Unit
	rig.observers = { newObserver(), newObserver() }
	fighter(rig, 1).injury = DuelInjury.fromDamage({ 0, 0, 2, 0, 0, 0 })
	run(rig, 20)
	return rig
end

T.test("duelreplication: B leaves holding the sword and rejoins: one drop, a fresh body, A unchanged", function()
	local rig = holdingRig()
	local a = rig.pilots[1]
	local fa = fighter(rig, 1)
	a.pitch = -1.2
	local hit = cut(rig, -1.2)
	local fb = fighter(rig, 2)
	T.check(fb.hand.held == SWORD, "B holds the sword")
	if hit == nil or not fb.injury:isBroken("RightLeg") then
		nearBreak(rig, 2, RIGHT_LEG)
		cut(rig, -1.2)
	end
	T.check(fb.injury:legs() < 2 and line(fb.injury:values()) ~= "0,0,0,0,0,0", "B is injured: " .. line(fb.injury:values()))
	T.check(fb.hand.held == SWORD, "and still holds the sword")
	local o = rig.observers[1]
	local aBefore = line(fa.injury:values())
	local oldAssignment = fb.assignment
	local serialBefore = (fa.lastHit :: DuelNet.HitCue).serial
	local dropped = rig.session.items.dropped
	rig.session:leave(2)
	local queued = rig.session.items.dropped
	T.check(queued == dropped + 1, "the sword dropped exactly once on leave: " .. dropped .. " -> " .. queued)
	T.check(itemOf(rig, SWORD).status ~= "Held" and rig.session.items.holders["Sword"] == nil, "and is unowned")
	frame(rig)
	T.check(o.buffer:latest(2) == nil, "the observer sees slot 2 empty")
	T.check(observedItems(o)[SWORD].holder == 0 and observedItems(o)[SWORD].status ~= "Held", "the pose's item list shows it unowned")
	T.check(rig.session:join(2, "b again") == 2, "B takes slot 2 again")
	rig.pilots[2] = newPilot(2, SOUTH)
	run(rig, 60)
	local nb = fighter(rig, 2)
	T.check(nb.assignment ~= oldAssignment and nb ~= fb, "a new assignment")
	T.check(line(nb.injury:values()) == "0,0,0,0,0,0" and not nb.injury:destroyed(), "fresh damage")
	local pose = observed(o, 2)
	T.check(pose.assignment == nb.assignment, "the observer sees the new assignment")
	T.check(
		line(pose.damage) == "0,0,0,0,0,0" and not pose.legMissing[1] and not pose.legMissing[2],
		"all damage zero, both legs, in the pose"
	)
	T.check(pose.hand.held == 0 and not pose.destroyed, "and an empty hand")
	T.check(rig.session.items.dropped == dropped + 1, "still exactly one drop in all: " .. rig.session.items.dropped)
	T.check(line(fa.injury:values()) == aBefore and line(observed(o, 1).damage) == aBefore, "A's injuries are unchanged: " .. aBefore)
	T.check((fa.lastHit :: DuelNet.HitCue).serial == serialBefore, "A's impact record is unchanged")
	agree(rig.observers[1], rig.observers[2], { 1, 2 }, "after the rejoin")
end)

T.test("duelreplication: a sweep aimed at the old B never damages the new B", function()
	local rig = newRig({ at(-6.5, -3.5, NORTH), at(-2.5, -7.0, SOUTH) }, 1)
	rig.observers = { newObserver() }
	rig.pilots[1].pitch = 0.2
	rig.pilots[2].move = function(seq: number): Vector3
		return if seq >= 5 then Vector3.new(-1, 0, 0) else NONE
	end
	tap(rig.pilots[1], 40)
	-- B's records stop at frame 24, so A's sweep is left waiting for its verdict.
	local waiting = false
	for f = 1, 90 do
		if f == 24 then
			rig.pilots[2].paused = true
		end
		frame(rig)
		if not waiting and (DuelSession :: any).pendingCount(rig.session, 1) > 0 then
			waiting = true
			break
		end
	end
	T.check(waiting, "A's sweep is waiting for B's records")
	T.check(#rig.session.hits == 0 and line(fighter(rig, 2).injury:values()) == "0,0,0,0,0,0", "nothing has landed yet")
	-- A's swing ends here (setup), so only the sweeps already waiting could reach anyone: the new body stands where the old
	-- one began, which A's own swing would otherwise still reach.
	fighter(rig, 1).swing:cancel("test setup")
	rig.session:leave(2)
	rig.session:join(2, "new b")
	rig.pilots[2] = newPilot(2, SOUTH)
	T.check((DuelSession :: any).pendingCount(rig.session, 1) == 0, "the sweep was resolved at the leave")
	run(rig, 200)
	local nb = fighter(rig, 2)
	T.check(line(nb.injury:values()) == "0,0,0,0,0,0", "the new B is unhurt: " .. line(nb.injury:values()))
	for _, hit in rig.session.hits do
		T.check(hit.target ~= 2 or hit.region == nil, "no body contact was published on slot 2: " .. tostring(hit.region))
	end
	T.check(#rig.session.hits == 0, "A's cancelled swing made no contact at all: " .. #rig.session.hits)
	T.check(line(observed(rig.observers[1], 2).damage) == "0,0,0,0,0,0", "the pose agrees")
end)

T.test("duelreplication: A reconnects while B is injured: B's damage persists in the pose", function()
	local rig = injuredRig()
	local o = rig.observers[1]
	local fb = fighter(rig, 2)
	local damage = line(fb.injury:values())
	local legs = { fb.controller:getState().legMissing[1], fb.controller:getState().legMissing[2] }
	T.check(damage ~= "0,0,0,0,0,0", "setup: B is injured " .. damage)
	local dropped = rig.session.items.dropped
	rig.session:leave(1) -- A held the sword
	T.check(rig.session.items.dropped == dropped + 1 and itemOf(rig, SWORD).status ~= "Held", "A's sword dropped once")
	run(rig, 5)
	T.check(o.buffer:latest(1) == nil and line(observed(o, 2).damage) == damage, "B's damage persists with A away")
	rig.session:join(1, "a again")
	rig.pilots[1] = newPilot(1, NORTH)
	run(rig, 60)
	local pose = observed(o, 2)
	T.check(line(pose.damage) == damage, "B's damage persists after A is back: " .. line(pose.damage))
	T.check(pose.legMissing[1] == legs[1] and pose.legMissing[2] == legs[2], "and its legs")
	T.check(line(observed(o, 1).damage) == "0,0,0,0,0,0", "A is fresh")
	T.check(fb == fighter(rig, 2) and fb.injury:isBroken("RightArm"), "B is the same fighter object, still injured")
	agree(rig.observers[1], rig.observers[2], { 1, 2 }, "after A's reconnect")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 5. The client's pure helpers

T.test("duelreplication: DuelEdges.cueDamage", function()
	T.check(DuelEdges.cueDamage(nil, { 0, 2, 0, 0, 0, 0 }, "Torso") == nil, "a first snapshot gives nothing")
	T.check(DuelEdges.cueDamage({ 0, 0, 0, 0, 0, 0 }, { 0, 2, 0, 0, 0, 0 }, nil) == nil, "an arena contact gives nothing")
	T.check(DuelEdges.cueDamage({ 0, 0, 0, 0, 0, 0 }, { 0, 2, 0, 0, 0, 0 }, "Elbow") == nil, "an unknown region gives nothing")
	local plus = DuelEdges.cueDamage({ 0, 0, 0, 0, 0, 0 }, { 0, 2, 0, 0, 0, 0 }, "Torso") :: any
	T.check(plus ~= nil and plus.region == "Torso" and plus.dealt == 2 and plus.before == 0 and plus.after == 2, "+2")
	T.check(plus.threshold == 3 and not plus.broke and not plus.down, "2 of 3: not broken, not down")
	local broke = DuelEdges.cueDamage({ 0, 0, 0, 2, 0, 0 }, { 0, 0, 0, 3, 0, 0 }, "RightArm") :: any
	T.check(broke ~= nil and broke.broke and not broke.down and broke.dealt == 1 and broke.after == 3, "an arm break is not a down")
	local down = DuelEdges.cueDamage({ 1, 0, 0, 0, 0, 0 }, { 2, 0, 0, 0, 0, 0 }, "Head") :: any
	T.check(down ~= nil and down.broke and down.down and down.threshold == 2, "a head break is a down")
	T.check(DuelEdges.cueDamage({ 0, 2, 0, 0, 0, 0 }, { 0, 2, 0, 0, 0, 0 }, "Torso") == nil, "a zero delta gives nothing")
	T.check(DuelEdges.cueDamage({ 0, 2, 0, 0, 0, 0 }, { 0, 0, 0, 0, 0, 0 }, "Torso") == nil, "a restore (a decrease) gives nothing")
end)

T.test("duelreplication: DuelEdges.injuryNotice", function()
	T.check(DuelEdges.injuryNotice({ 0, 0, 0, 0, 0, 0 }) == "", "intact is empty")
	T.check(DuelEdges.injuryNotice({ 0, 2, 2, 0, 0, 0 }) == "", "damage without a break is empty")
	local hands = DuelEdges.injuryNotice({ 0, 0, 3, 3, 0, 0 })
	T.check(hands == "LOST: left arm, right arm  \u{b7}  no hands", "no arms: " .. hands)
	local arm = DuelEdges.injuryNotice({ 0, 0, 0, 3, 0, 0 })
	T.check(arm == "LOST: right arm  \u{b7}  quick cuts only", "one arm: " .. arm)
	local leg = DuelEdges.injuryNotice({ 0, 0, 0, 0, 4, 0 })
	T.check(leg == "LOST: left leg  \u{b7}  hopping, quick cuts only", "one leg: " .. leg)
	local legs = DuelEdges.injuryNotice({ 0, 0, 0, 0, 4, 4 })
	T.check(legs == "LOST: left leg, right leg  \u{b7}  crawling, light throws only, quick cuts only", "both legs: " .. legs)
	local dead = DuelEdges.injuryNotice({ 2, 0, 0, 0, 0, 0 }, 1.2)
	T.check(
		string.find(dead, "DESTROYED", 1, true) ~= nil and string.find(dead, "restoring in 4 s", 1, true) ~= nil,
		"destroyed counts down: " .. dead
	)
	local late = DuelEdges.injuryNotice({ 0, 3, 0, 0, 0, 0 }, 99)
	T.check(string.find(late, "restoring in 0 s", 1, true) ~= nil, "the countdown stops at zero: " .. late)
end)

T.test("duelreplication: DuelEdges.supersededBy", function()
	local injured = { 0, 0, 0, 3, 4, 0 }
	local whole = { 0, 0, 0, 0, 0, 0 }
	T.check(DuelEdges.supersededBy(whole, injured), "a restore rebase is superseded by an injured pose")
	T.check(not DuelEdges.supersededBy(injured, whole), "the reverse is not")
	T.check(not DuelEdges.supersededBy(injured, injured), "equal losses are not superseded")
	T.check(not DuelEdges.supersededBy(whole, whole), "two whole bodies are not")
end)
