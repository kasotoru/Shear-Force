--!strict
-- Pass 4 Task 2 Phase 4 smoke: a flying rock strikes a standing fighter once and bounces back.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local Controller = require(Shared.Controller)
local FighterBody = require(Shared.FighterBody)
local DuelItems = require(Shared.DuelItems)
local DuelNet = require(Shared.DuelNet)

T.test("duel item impact: a rock thrown at a standing fighter strikes it once and bounces back", function()
	local world = World.fromLayout(Tuning.Arena.Boxes)
	local pool = DuelItems.new(world)
	local victim = Controller.new(world, Vector3.new(6.3, 0, -1.8), Vector3.new(-1, 0, 0))
	local rock = pool:itemAt(2) :: DuelItems.Item
	rock.status = "Held"
	pool.holders[rock.id] = 1
	local hand = DuelItems.newHand()
	hand.held = rock.order
	pool:drop(hand, { position = Vector3.new(2, 0, -1.8), facing = Vector3.new(1, 0, 0), velocity = Vector3.new(30, 0, 0) }, nil, 1)
	rock.position = Vector3.new(3.8, 5.5, -1.8)
	rock.velocity = Vector3.new(30, 0, 0)
	rock.spin = Vector3.zero
	local count, bounced, target = 0, false, 0
	for _ = 1, 120 do
		local events = pool:step(1 / 120, function(_slot: number)
			return FighterBody.boxes(victim:getState())
		end, { 2 })
		for _, event in events do
			count += 1
			target = event.target
			T.check(
				event.region ~= nil,
				"a region is named: target " .. event.target .. " speed " .. event.speed .. " at " .. tostring(event.point)
			)
		end
		if rock.velocity.X < 0 then
			bounced = true
		end
	end
	T.check(count == 1, "exactly one impact, got " .. tostring(count))
	T.check(target == 2, "target is slot 2")
	T.check(bounced, "the rock bounced back")
	local posed = pool:poseItems()[2]
	T.check(posed.impact ~= nil and (posed.impact :: DuelNet.ItemImpact).serial == 1, "pose carries serial 1")
end)

-- ---------------------------------------------------------------------------------------------------------
-- Rig: DuelSession with real packets, one pose broadcast per frame to every observer (the client's impactStep rule)

local PoseBuffer = require(Shared.PoseBuffer)
local DuelEdges = require(Shared.DuelEdges)
local DuelSession = require(Shared.DuelSession)
local Pickups = require(Shared.Pickups)
local Swing = require(Shared.Swing)

local FRAME = 1 / 60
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

type Pilot = {
	id: number,
	seq: number,
	aim: Vector3,
	pitch: number,
	actions: { [number]: DuelNet.Actions },
	move: ((seq: number) -> Vector3)?,
}

type Observer = {
	buffer: PoseBuffer.PoseBuffer,
	seen: { [number]: number }, -- Duel.luau's impactSeen: per item index, the newest serial already shown
	shown: { DuelEdges.ImpactInfo }, -- every cue this observer would have drawn
	lossy: boolean, -- drops some broadcasts and duplicates others
	count: number,
}

type Rig = { session: DuelSession.Session, pilots: { Pilot }, frames: number, observers: { Observer } }

local function at(x: number, z: number, facing: Vector3): DuelSession.Spawn
	return { position = Vector3.new(x, 0, z), facing = facing }
end

local function newObserver(lossy: boolean?): Observer
	return { buffer = PoseBuffer.new(), seen = {}, shown = {}, lossy = lossy == true, count = 0 }
end

-- Two fighters; `item` lies at slot 1's feet (slot 1 picks it up with its record 1).
local function newRig(spawns: { DuelSession.Spawn }, item: number?): Rig
	local session = DuelSession.new(world, spawns)
	session:join(1, "a")
	session:join(2, "b")
	session:drain()
	local pilots: { Pilot } = {}
	for slot = 1, 2 do
		pilots[slot] = { id = slot, seq = 0, aim = spawns[slot].facing, pitch = 0, actions = {}, move = nil }
	end
	if item ~= nil then
		local lying = session.items:itemAt(item) :: Pickups.Item
		lying.position = Vector3.new(spawns[1].position.X + 0.4, lying.position.Y, spawns[1].position.Z)
		pilots[1].actions[1] = { pickup = item }
	end
	return { session = session, pilots = pilots, frames = 0, observers = {} }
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

local function observe(o: Observer, pose: DuelNet.Pose)
	o.buffer:push(pose)
	for _, item in pose.items do
		local seen, fresh = DuelEdges.impactStep(o.seen[item.index], item.impact)
		if seen ~= nil then
			o.seen[item.index] = seen
		end
		if fresh ~= nil then
			table.insert(o.shown, fresh)
		end
	end
end

local function broadcast(rig: Rig)
	local data = DuelNet.encodePose(rig.session.time, rig.session:poseSources(), rig.session:poseItems())
	for _, o in rig.observers do
		o.count += 1
		if o.lossy and o.count % 3 == 0 then
			continue -- lost
		end
		observe(o, DuelNet.decodePose(data) :: DuelNet.Pose)
		if o.lossy and o.count % 4 == 0 then
			observe(o, DuelNet.decodePose(data) :: DuelNet.Pose) -- duplicated
		end
	end
end

local function frame(rig: Rig)
	for _, p in rig.pilots do
		sendRecords(rig, p, 2)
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

local function itemOf(rig: Rig, index: number): Pickups.Item
	return rig.session.items:itemAt(index) :: Pickups.Item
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

-- The thrower presses power at record `seq`, lets go 30 records later and throws 4 after that.
local function throwAt(p: Pilot, seq: number)
	plan(p, seq, { powerDown = true })
	plan(p, seq + 30, { powerUp = true })
	plan(p, seq + 34, { throw = true })
end

local function impactsOn(rig: Rig, target: number): { DuelSession.ImpactLogEvent }
	local out = {}
	for _, impact in rig.session.impacts do
		if impact.target == target then
			table.insert(out, impact)
		end
	end
	return out
end

-- A at x -12 facing east, B at x -6 facing west, both on the open floor.
local function duel(item: number?): Rig
	local rig = newRig({ at(-12, -8, EAST), at(-6, -8, WEST) }, item)
	rig.observers = { newObserver(), newObserver() }
	return rig
end

local function sum(values: { number }): number
	local total = 0
	for _, v in values do
		total += v
	end
	return total
end

-- No damage and no hit record anywhere: rock impacts carry no damage or interruption yet (Task 3).
local function untouched(rig: Rig, what: string)
	for slot = 1, 2 do
		local f = fighter(rig, slot)
		T.check(sum(f.injury:values()) == 0, what .. ": slot " .. slot .. " has no damage")
		T.check(f.lastHit == nil, what .. ": slot " .. slot .. " has no sword hit cue")
		T.check(DuelItems.onFeet(f.controller:getState().mode), what .. ": slot " .. slot .. " stays on its feet")
	end
	T.check(#rig.session.hits == 0, what .. ": no sword hit event")
end

-- Run until the rock has been thrown; returns the server time of the release.
local function runToThrow(rig: Rig): number
	for _ = 1, 400 do
		frame(rig)
		if rig.session.items.thrown > 0 then
			return rig.session.time
		end
	end
	T.check(false, "the rock was thrown")
	return 0
end

-- Throw from A at B and run on; records the rock's X each frame.
local function throwAtB(rig: Rig, frames: number): { number }
	rig.pilots[1].pitch = -0.2
	throwAt(rig.pilots[1], 8)
	local xs = {}
	for _ = 1, frames do
		frame(rig)
		table.insert(xs, itemOf(rig, ROCK).position.X)
	end
	return xs
end

-- ---------------------------------------------------------------------------------------------------------
-- 1. A rock at a fighter

T.test("duel item impact: a thrown rock strikes a standing B once, bounces off, and deals no damage", function()
	local rig = duel(ROCK)
	local xs = throwAtB(rig, 200)
	local onB = impactsOn(rig, 2)
	T.check(#onB == 1, "exactly one impact on B, got " .. #onB)
	T.check(onB[1] ~= nil and onB[1].region ~= nil, "the impact names a region")
	T.check(onB[1] ~= nil and onB[1].item == "Rock" and onB[1].speed > 20, "a hard rock impact")
	local bx = fighter(rig, 2).controller:getState().position.X
	local peak, peakAt = -math.huge, 0
	for i, x in xs do
		if x > peak then
			peak, peakAt = x, i
		end
	end
	T.check(peak < bx, "the rock never passes B: peak X " .. peak .. " vs B " .. bx)
	T.check(xs[#xs] < peak - 1 and peakAt < #xs, "it bounces back from the impact: ended at " .. xs[#xs])
	T.check(#impactsOn(rig, 0) == 0, "B was hit first: no arena cue for the flight")
	untouched(rig, "standing B")
	T.check(rig.session.items.thrown == 1 and itemOf(rig, ROCK).throws == 1, "one throw")
end)

T.test("duel item impact: a rock thrown at a walking B strikes it once", function()
	local rig = duel(ROCK)
	rig.pilots[2].move = function(_: number): Vector3
		return WEST
	end
	throwAtB(rig, 200)
	local onB = impactsOn(rig, 2)
	T.check(#onB == 1 and onB[1].region ~= nil, "exactly one impact on the walking B, got " .. #onB)
	T.check(#rig.session.hits == 0 and sum(fighter(rig, 2).injury:values()) == 0, "no damage")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 2. One authoritative outcome per physical impact

T.test("duel item impact: every observer shows each impact once, lossy and duplicated packets included", function()
	local rig = duel(ROCK)
	rig.observers = { newObserver(), newObserver(true) }
	throwAtB(rig, 160)
	local server = #rig.session.impacts
	T.check(server == 1, "one server impact so far, got " .. server)
	for n, o in rig.observers do
		T.check(#o.shown == 1, "observer " .. n .. " shows the cue once, got " .. #o.shown)
		local cue = o.shown[1]
		T.check(cue ~= nil and cue.serial == 1 and cue.target == 2 and cue.region ~= nil, "observer " .. n .. " shows B's region")
		T.check(cue ~= nil and cue.speed > 20, "observer " .. n .. " has the impact speed")
	end
	-- A fresh observer joining afterwards only records the serial.
	local late = newObserver()
	table.insert(rig.observers, late)
	run(rig, 30)
	T.check(#late.shown == 0 and late.seen[ROCK] == 1, "a late observer records serial 1 and shows nothing")
	T.check(#rig.observers[1].shown == 1 and #rig.observers[2].shown == 1, "no observer repeats a cue meanwhile")

	-- A later throw is a new physical impact: the serial rises and everyone shows it once more.
	local rock = itemOf(rig, ROCK)
	local reach = fighter(rig, 1).controller:getState().position
	rock.status, rock.velocity = "Grounded", Vector3.zero
	rock.position = Vector3.new(reach.X + 0.4, rock.position.Y, reach.Z)
	local a = rig.pilots[1]
	plan(a, a.seq + 2, { pickup = ROCK })
	throwAt(a, a.seq + 8)
	run(rig, 200)
	T.check(rig.session.items.thrown == 2, "the second throw happened")
	T.check(#impactsOn(rig, 2) == 2, "two impacts on B in all, got " .. #impactsOn(rig, 2))
	for n, o in rig.observers do
		T.check(#o.shown == (if o == late then 1 else 2), "observer " .. n .. " shows " .. #o.shown .. " cues in all")
		local last = o.shown[#o.shown]
		T.check(last ~= nil and last.serial == rig.session.items.serials.Rock, "observer " .. n .. " ends on the newest serial")
	end
	T.check(rig.observers[1].shown[2] ~= nil and rig.observers[1].shown[2].serial == 2, "the serial rose to 2")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 3. Exclusions

local function earliestOn(rig: Rig, target: number): number?
	local first: number? = nil
	for _, impact in impactsOn(rig, target) do
		if first == nil or impact.time < first then
			first = impact.time
		end
	end
	return first
end

T.test("duel item impact: the thrower is not struck at release, point blank or moving forward", function()
	for _, forward in { false, true } do
		local rig = newRig({ at(-8, -8, EAST), at(-5.8, -8, WEST) }, ROCK)
		rig.observers = { newObserver() }
		local label = if forward then "walking forward" else "standing"
		if forward then
			rig.pilots[1].move = function(_: number): Vector3
				return EAST
			end
		end
		rig.pilots[1].pitch = -0.2
		throwAt(rig.pilots[1], 8)
		local released = runToThrow(rig)
		run(rig, 120)
		local own = earliestOn(rig, 1)
		T.check(own == nil or own - released >= Tuning.Duel.ItemSelfIgnore - 0.05, label .. ": the thrower is not struck at release")
		T.check(#impactsOn(rig, 2) <= 1, label .. ": B struck at most once")
		T.check(sum(fighter(rig, 1).injury:values()) == 0, label .. ": the thrower is not damaged")
	end
end)

local function boxesOf(controller: Controller.Controller): () -> { any }
	return function()
		return FighterBody.boxes(controller:getState())
	end
end

T.test("duel item impact: one flight strikes a fighter once however long the rock rests against or overlaps it", function()
	for _, overlap in { false, true } do
		local pool = DuelItems.new(world)
		local victim = Controller.new(world, Vector3.new(6.3, 0, -1.8), Vector3.new(-1, 0, 0))
		local boxes = boxesOf(victim)
		local rock = pool:itemAt(ROCK) :: DuelItems.Item
		rock.status = "Held"
		pool.holders[rock.id] = 1
		local hand = DuelItems.newHand()
		hand.held = rock.order
		pool:drop(hand, { position = Vector3.new(2, 0, -1.8), facing = EAST, velocity = Vector3.zero }, nil, 1)
		local state = victim:getState()
		rock.position = Vector3.new(state.position.X - (if overlap then 0.2 else 1.6), 3.5, state.position.Z)
		rock.velocity = Vector3.new(20, 0, 0)
		local count = 0
		for _ = 1, 600 do
			-- Keep pressing the rock into B so it rests against or inside the body every tick.
			if rock.status == "InFlight" and rock.velocity.X < 0 then
				rock.velocity = Vector3.new(6, rock.velocity.Y, 0)
			end
			for _, event in pool:step(1 / 120, boxes :: any, { 2 }) do
				if event.target == 2 then
					count += 1
				end
			end
		end
		T.check(count <= 1, (if overlap then "overlapping" else "resting against") .. " B: at most one strike, got " .. count)
		if not overlap then
			T.check(count == 1, "pressed against B from outside: exactly one strike, got " .. count)
		end
	end
end)

T.test("duel item impact: a rock dropped by an arm loss does not strike the dropper", function()
	local rig = duel(ROCK)
	run(rig, 6)
	local a = fighter(rig, 1)
	T.check(a.hand.held == ROCK, "A holds the rock")
	local before = rig.session.items.dropped
	rig.session.items:drop(a.hand, a.controller:getState() :: any, a.hold, a.slot)
	T.check(rig.session.items.dropped == before + 1, "dropped once")
	local dropped = rig.session.time
	run(rig, 90)
	local own = earliestOn(rig, 1)
	T.check(own == nil or own - dropped >= Tuning.Duel.ItemSelfIgnore - 0.05, "the dropper is not struck by its own drop")
	T.check(#impactsOn(rig, 1) <= 1 and #impactsOn(rig, 2) <= 1, "no repeat strikes")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 4. Arena rule

local function itemOf2(pool: DuelItems.Pool): DuelItems.Item
	return pool:itemAt(ROCK) :: DuelItems.Item
end

local function dropped(height: number, velocity: Vector3): (DuelItems.Pool, { DuelItems.ImpactEvent })
	local pool = DuelItems.new(world)
	local rock = pool:itemAt(ROCK) :: DuelItems.Item
	rock.status = "Held"
	pool.holders[rock.id] = 1
	local hand = DuelItems.newHand()
	hand.held = rock.order
	pool:drop(hand, { position = Vector3.new(-20, 0, -20), facing = EAST, velocity = Vector3.zero }, nil, 1)
	rock.position = Vector3.new(-20, height, -20)
	rock.velocity = velocity
	rock.spin = Vector3.zero
	local events = {}
	for _ = 1, 720 do
		for _, event in
			pool:step(1 / 120, function(_slot: number)
				return {}
			end, { 2 })
		do
			table.insert(events, event)
		end
	end
	return pool, events
end

T.test("duel item impact: one arena cue for the first hard impact, none for later bounces", function()
	local pool, events = dropped(6, Vector3.new(12, 0, 0))
	T.check(#events == 1, "exactly one arena cue, got " .. #events)
	T.check(events[1] ~= nil and events[1].target == 0 and events[1].region == nil, "an arena cue has target 0 and no region")
	T.check(events[1] ~= nil and events[1].speed >= Tuning.Duel.ArenaImpactCueSpeed, "and it is a hard one")
	local rock = itemOf2(pool)
	T.check(rock.status == "Grounded", "the bouncing rock settled")
	T.check(pool.serials.Rock == 1, "one serial in all")
end)

T.test("duel item impact: a gentle drop below the arena cue speed makes no cue", function()
	local pool, events = dropped(0.45, Vector3.zero)
	T.check(#events == 0, "no cue for a gentle drop, got " .. #events .. (if events[1] then " at speed " .. events[1].speed else ""))
	T.check(itemOf2(pool).status == "Grounded" and pool.serials.Rock == nil, "settled with no serial")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 5. Ownership and pickup are unchanged

T.test("duel item impact: after a bounce off B the rock settles and either fighter can pick it up", function()
	local rig = duel(ROCK)
	throwAtB(rig, 400)
	local rock = itemOf(rig, ROCK)
	T.check(rock.status == "Grounded", "the rock settled: " .. rock.status)
	T.check(#impactsOn(rig, 2) == 1, "after one impact on B")
	T.check(rig.session.items.thrown == 1 and rock.throws == 1, "throw counts unchanged")
	local pool = rig.session.items
	for slot = 1, 2 do
		local hand = DuelItems.newHand()
		local ok, why = pool:pickUp(slot, hand, ROCK, rock.position)
		T.check(ok, "slot " .. slot .. " picks the settled rock up: " .. why)
		T.check(pool.holders.Rock == slot and rock.status == "Held" and hand.held == rock.order, "slot " .. slot .. " owns it")
		rock.status, pool.holders.Rock = "Grounded", nil
	end
	T.check(rock.throws == 1, "picking up does not count a throw")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 6. Cut-phase cues from real swing timings

local DT = 1 / 120

type Trace = {
	phases: { string }, -- the cue phase changes in order (Held folded into Windup)
	words: { [string]: string }, -- the HUD word per phase
	colors: { [string]: string }, -- the colour per phase
	widths: { [string]: number },
	ready: { number }, -- the step numbers on which cueReady fired
	idleStep: number, -- the step on which the swing first returned to Idle after the cut
	free: { number }, -- steps on which Swing.begin would be accepted after the step
	kinds: { [string]: string? },
}

local function newTrace(): Trace
	return { phases = {}, words = {}, colors = {}, widths = {}, ready = {}, idleStep = 0, free = {}, kinds = {} }
end

local function foldPhase(phase: string): string
	return if phase == "Held" then "Windup" else phase
end

-- Feed one cue (from any SwingState) to a trace; `before` is the previous raw phase.
local function note(trace: Trace, state: Swing.SwingState, before: string, step: number)
	local cue = DuelEdges.swingCue(state :: any)
	local style = DuelEdges.cueStyle(cue)
	local phase = foldPhase(cue.phase)
	if trace.phases[#trace.phases] ~= phase and (phase ~= "Idle" or #trace.phases > 0) then
		table.insert(trace.phases, phase)
	end
	if cue.phase ~= "Idle" then
		trace.words[phase] = style.word
		trace.colors[phase] = table.concat(style.color, ",")
		trace.widths[phase] = style.width
		trace.kinds[phase] = cue.kind
	end
	if DuelEdges.cueReady(before, cue.phase) then
		table.insert(trace.ready, step)
	end
end

local function drive(holdSeconds: number): Trace
	local sword = Pickups.new(world).byId.Sword :: Pickups.Item
	local swing = Swing.new(nil)
	local trace = newTrace()
	T.check(swing:begin(sword), "the press starts a draw")
	local step, before = 0, swing.phase
	local released = false
	local settled = 0
	while settled < 20 and step < 600 do
		step += 1
		if not released and swing.pressTime >= holdSeconds - 1e-9 then
			swing:release()
			released = true
		end
		swing:stepHeld(DT, "Sword", true, nil)
		note(trace, swing:capture(), before, step)
		before = swing.phase
		-- A new press is accepted exactly when the swing is Idle again.
		local probe = Swing.new(nil)
		Swing.restore(probe, swing:capture())
		if probe:begin(sword) then
			table.insert(trace.free, step)
		end
		if swing.phase == "Idle" then
			if trace.idleStep == 0 then
				trace.idleStep = step
			end
			settled += 1
		end
	end
	return trace
end

local function checkTrace(trace: Trace, label: string)
	T.check(
		table.concat(trace.phases, ">") == "Windup>Active>Recovery>Idle",
		label .. ": phases in order, got " .. table.concat(trace.phases, ">")
	)
	T.check(
		trace.words.Windup == "WINDUP" and trace.words.Active == "CUTTING" and trace.words.Recovery == "RECOVERING",
		label .. ": the HUD words"
	)
	T.check(#trace.ready == 1, label .. ": cueReady fires exactly once, got " .. #trace.ready)
	T.check(trace.ready[1] == trace.idleStep, label .. ": cueReady fires on the step the swing returns to Idle")
	T.check(trace.free[1] == trace.idleStep and #trace.free >= 1, label .. ": Swing accepts a new press on exactly that step")
	T.check(trace.free[1] == trace.ready[1], label .. ": ready matches the first accepted press")
end

T.test("duel item impact: a quick cut reads Windup, Active, Recovery, then ready exactly when Swing is free again", function()
	local quick = drive(0.03)
	checkTrace(quick, "quick")
	T.check(quick.kinds.Active == "Quick", "a tap is the quick cut")
end)

T.test("duel item impact: a committed cut reads the same phases and looks different from a quick one", function()
	local quick = drive(0.03)
	local committed = drive(Tuning.Swing.HoldThreshold + 0.1)
	checkTrace(committed, "committed")
	T.check(committed.kinds.Active == "Committed", "a hold is the committed cut")
	for _, phase in { "Windup", "Active" } do
		T.check(
			committed.colors[phase] ~= quick.colors[phase] and committed.widths[phase] ~= quick.widths[phase],
			phase .. ": committed and quick differ in colour and width (" .. committed.colors[phase] .. " vs " .. quick.colors[phase] .. ")"
		)
	end
	T.check(committed.idleStep > quick.idleStep, "a committed cut keeps the attacker busy longer")
end)

-- The opponent's cue: the same cut through the real pose codec and Swing.restore, one broadcast per frame.
local function replicated(holdFrames: number): (Trace, Trace)
	local rig = duel(SWORD)
	local a = rig.pilots[1]
	plan(a, 20, { throw = true })
	plan(a, 20 + holdFrames * 2, { primaryUp = true })
	local seen, local_ = newTrace(), newTrace()
	local before, serverBefore, restoredBefore = "Idle", "Idle", "Idle"
	local observerSwing = Swing.new(nil)
	local serverBusy = false
	for step = 1, 200 do
		frame(rig)
		local server = fighter(rig, 1).swing
		note(local_, server:capture(), serverBefore, step)
		serverBefore = server.phase
		-- What an observer sees: decode the broadcast, restore the swing, read the cue from the restored state.
		local pose = rig.observers[1].buffer:latest(1) :: DuelNet.PoseFighter
		Swing.restore(observerSwing, pose.swing)
		note(seen, observerSwing:capture(), restoredBefore, step)
		restoredBefore = observerSwing.phase
		T.check(observerSwing.phase == server.phase, "step " .. step .. ": the observer's phase equals the server's")
		if before ~= "Idle" and not server:busy() then
			serverBusy = true
		end
		before = server.phase
	end
	T.check(serverBusy, "the server swing finished")
	return seen, local_
end

T.test("duel item impact: the opponent's replicated swing reads the same cue order and ready edge", function()
	for _, case in { { "quick", 2 }, { "committed", 40 } } do
		local seen, server = replicated(case[2] :: number)
		local label = case[1] :: string
		T.check(
			table.concat(seen.phases, ">") == "Windup>Active>Recovery>Idle",
			label .. ": the replicated phases in order, got " .. table.concat(seen.phases, ">")
		)
		T.check(#seen.ready == 1, label .. ": the replicated ready flash fires once, got " .. #seen.ready)
		T.check(#server.ready == 1 and seen.ready[1] == server.ready[1], label .. ": on the same frame as the server's swing frees")
		T.check(
			seen.words.Active == "CUTTING" and seen.kinds.Active == (if label == "quick" then "Quick" else "Committed"),
			label .. ": kind survives the codec"
		)
	end
	local _, quick = replicated(2)
	local _, committed = replicated(40)
	T.check(quick.colors.Active ~= committed.colors.Active, "replicated quick and committed cuts look different")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 7. Consecutive impacts survive between pose broadcasts (PoseItem.impacts, DuelEdges.impactSteps)
-- Level: DuelItems + DuelNet codecs + DuelEdges (no DuelSession); the observer is a seen-serial table fed decoded poses.

local History = Tuning.Duel.ImpactHistory

type Viewer = { seen: number?, shown: { DuelEdges.ImpactInfo } }

local function newViewer(): Viewer
	return { seen = nil, shown = {} }
end

local function encoded(pool: DuelItems.Pool): buffer
	return DuelNet.encodePose(0, {}, pool:poseItems())
end

local function rockOf(pose: DuelNet.Pose): DuelNet.PoseItem
	for _, item in pose.items do
		if item.index == ROCK then
			return item
		end
	end
	error("no rock in the pose")
end

-- What Duel.luau does with one decoded broadcast.
local function view(v: Viewer, pose: DuelNet.Pose)
	local item = rockOf(pose)
	local seen, draw = DuelEdges.impactSteps(v.seen, item.impacts)
	v.seen = seen
	for _, impact in draw do
		table.insert(v.shown, impact)
	end
end

local function serialsOf(v: Viewer): string
	local out = {}
	for _, impact in v.shown do
		table.insert(out, impact.serial)
	end
	return table.concat(out, ",")
end

local function flyingRock(position: Vector3, velocity: Vector3): DuelItems.Pool
	local pool = DuelItems.new(world)
	local rock = pool:itemAt(ROCK) :: DuelItems.Item
	rock.status = "Held"
	pool.holders[rock.id] = 1
	local hand = DuelItems.newHand()
	hand.held = rock.order
	pool:drop(hand, { position = Vector3.new(-20, 0, -20), facing = EAST, velocity = Vector3.zero }, nil, 1)
	rock.position = position
	rock.velocity = velocity
	rock.spin = Vector3.zero
	return pool
end

local function footBox(center: Vector3): DuelItems.Box
	return {
		name = "TestFoot",
		region = "LeftLeg",
		center = center,
		right = Vector3.new(1, 0, 0),
		up = Vector3.new(0, 1, 0),
		back = Vector3.new(0, 0, 1),
		half = Vector3.new(0.1, 0.45, 0.25),
		radius = 0.6,
	}
end

-- Rock at (0,0.42,12), velocity (42,-20,0): floor first, then slot 2's foot box, all within four 120 Hz steps.
local function floorThenFoot(): (DuelItems.Pool, { DuelItems.ImpactEvent })
	local pool = flyingRock(Vector3.new(0, 0.42, 12), Vector3.new(42, -20, 0))
	local boxes = { footBox(Vector3.new(0.72, 0.5, 12)) }
	local events = {}
	for _ = 1, 4 do
		for _, event in
			pool:step(1 / 120, function(slot: number)
				return if slot == 2 then boxes else {}
			end, { 2 })
		do
			table.insert(events, event)
		end
	end
	return pool, events
end

T.test("duel item impact: floor then fighter between two broadcasts: both cues reach an observer, in order, once", function()
	local pool = flyingRock(Vector3.new(0, 0.42, 12), Vector3.new(42, -20, 0))
	local viewer = newViewer()
	view(viewer, DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose) -- seeded before impact: seen = 0
	T.check(viewer.seen == 0, "the observer has seen the rock with no impact")
	local boxes = { footBox(Vector3.new(0.72, 0.5, 12)) }
	local events = {}
	for _ = 1, 4 do
		for _, event in
			pool:step(1 / 120, function(slot: number)
				return if slot == 2 then boxes else {}
			end, { 2 })
		do
			table.insert(events, event)
		end
	end
	T.check(#events == 2, "the server published two events, got " .. #events)
	T.check(events[1] ~= nil and events[1].target == 0 and events[1].serial == 1, "first: the arena, serial 1")
	T.check(events[2] ~= nil and events[2].target == 2 and events[2].serial == 2, "second: fighter slot 2, serial 2")
	local latest = (pool:poseItems()[ROCK] :: DuelNet.PoseItem).impact :: DuelNet.ItemImpact
	T.check(latest.serial == 2, "impact stays the newest event")
	local pose = DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose
	local item = rockOf(pose)
	T.check(item.impacts ~= nil and #item.impacts == 2, "the pose carries both recent impacts")
	T.check(item.impact ~= nil and item.impact.serial == 2, "decoded impact is the newest")
	local _, legacy = DuelEdges.impactStep(0, item.impact) -- the pre-fix single-impact path: only serial 2 would be drawn
	T.check(legacy ~= nil and legacy.serial == 2, "regression: a newest-only observer would have drawn only serial 2")
	view(viewer, pose)
	T.check(serialsOf(viewer) == "1,2", "the observer draws both in order, got " .. serialsOf(viewer))
	T.check(viewer.shown[1].target == 0 and viewer.shown[1].region == nil, "the dust cue is the arena one")
	T.check(viewer.shown[2].target == 2 and viewer.shown[2].region == "LeftLeg", "then the fighter cue with its region")
	view(viewer, pose)
	view(viewer, DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose)
	T.check(serialsOf(viewer) == "1,2", "nothing repeats on later broadcasts, got " .. serialsOf(viewer))
end)

T.test("duel item impact: duplicate and reordered snapshots draw nothing and never lower the seen serial", function()
	local pool = flyingRock(Vector3.new(0, 0.42, 12), Vector3.new(42, -20, 0))
	local viewer = newViewer()
	view(viewer, DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose)
	local older = DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose
	local boxes = { footBox(Vector3.new(0.72, 0.5, 12)) }
	for _ = 1, 4 do
		pool:step(1 / 120, function(slot: number)
			return if slot == 2 then boxes else {}
		end, { 2 })
	end
	local newer = DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose
	view(viewer, newer)
	T.check(serialsOf(viewer) == "1,2" and viewer.seen == 2, "both drawn")
	view(viewer, newer)
	T.check(serialsOf(viewer) == "1,2" and viewer.seen == 2, "the same snapshot again draws nothing")
	view(viewer, older) -- reordered: an older snapshot arrives late
	T.check(
		serialsOf(viewer) == "1,2" and viewer.seen == 2,
		"an older snapshot draws nothing and seen stays 2, got " .. tostring(viewer.seen)
	)
	view(viewer, newer)
	T.check(serialsOf(viewer) == "1,2", "and the newer one still draws nothing after it")
end)

T.test("duel item impact: a skipped snapshot between two impacts still draws both from the next one", function()
	local pool = flyingRock(Vector3.new(0, 0.42, 12), Vector3.new(42, -20, 0))
	local viewer = newViewer()
	view(viewer, DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose)
	local boxes = { footBox(Vector3.new(0.72, 0.5, 12)) }
	local lost: { DuelNet.Pose } = {}
	for _ = 1, 4 do
		pool:step(1 / 120, function(slot: number)
			return if slot == 2 then boxes else {}
		end, { 2 })
		table.insert(lost, DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose) -- one broadcast per step, all but the last lost
	end
	local firstAt = 0
	for i, pose in lost do
		local impacts = rockOf(pose).impacts
		if impacts ~= nil and firstAt == 0 then
			firstAt = i
		end
	end
	T.check(firstAt > 0, "the first impact appears in some broadcast")
	view(viewer, lost[#lost])
	T.check(serialsOf(viewer) == "1,2", "the observer that only got the last snapshot draws both in order, got " .. serialsOf(viewer))
	-- An observer that saw the snapshot after impact 1 only draws serial 2 from the later one.
	local partial = newViewer()
	view(partial, DuelNet.decodePose(encoded(flyingRock(Vector3.new(0, 0.42, 12), Vector3.new(42, -20, 0)))) :: DuelNet.Pose)
	for _, pose in lost do
		local impacts = rockOf(pose).impacts
		if impacts ~= nil and #impacts == 1 then
			view(partial, pose)
			break
		end
	end
	view(partial, lost[#lost])
	T.check(partial.seen == 2, "ends on serial 2")
	local seenSerials = {}
	for _, impact in partial.shown do
		T.check(seenSerials[impact.serial] == nil, "serial " .. impact.serial .. " drawn once")
		seenSerials[impact.serial] = true
	end
	T.check(seenSerials[1] and seenSerials[2], "an observer that saw the intermediate snapshot also draws each exactly once")
end)

T.test("duel item impact: a late joiner draws no history, then draws the next new impact", function()
	local pool, events = floorThenFoot()
	T.check(#events == 2, "two impacts happened before the observer joined")
	local late = newViewer()
	view(late, DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose) -- first sighting already contains both
	T.check(#late.shown == 0 and late.seen == 2, "late join: no historical effects, seen jumps to 2")
	view(late, DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose)
	T.check(#late.shown == 0, "still nothing on a repeat")
	-- A new impact: bring the rock back onto the floor.
	local rock = pool:itemAt(ROCK) :: DuelItems.Item
	rock.position = Vector3.new(4, 0.42, 12)
	rock.velocity = Vector3.new(0, -30, 0)
	rock.status = "InFlight"
	for _ = 1, 8 do
		pool:step(1 / 120, function(_: number)
			return {}
		end, { 2 })
	end
	view(late, DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose)
	T.check(#late.shown <= 1 and late.seen == (pool.serials.Rock or 0), "the joiner follows later impacts; seen " .. tostring(late.seen))
	for _, impact in late.shown do
		T.check(impact.serial > 2, "only impacts after the join are drawn")
	end
end)

-- A fresh flight: the rock is picked up again and dropped hard onto the floor, a new physical impact (serial 3).
local function dropAgain(pool: DuelItems.Pool)
	local rock = pool:itemAt(ROCK) :: DuelItems.Item
	rock.status = "Held"
	pool.holders[rock.id] = 1
	local hand = DuelItems.newHand()
	hand.held = rock.order
	pool:drop(hand, { position = Vector3.new(-20, 0, -20), facing = EAST, velocity = Vector3.zero }, nil, 1)
	rock.position = Vector3.new(4, 3, 12)
	rock.velocity = Vector3.new(0, -10, 0)
	rock.spin = Vector3.zero
	for _ = 1, 120 do
		pool:step(1 / 120, function(_: number)
			return {}
		end, { 2 })
	end
end

-- Phase 2 (Pass 4 follow-up): fighter reassignment keeps the per-item impact cursor.
-- Duel.luau no longer clears impactSeen on the local assignment message (~361) or on an opponent slot change (~852): the
-- cursor is per item and survives reassignment within a duel session. A genuinely new observer still starts with an empty
-- table (seen nil) and skips history on its first snapshot. Phase 1 (before the fix) the reset observer drew [] and
-- recorded seen=2; now it draws "1,2" exactly like the continuous observer.
local function reassignmentRun(label: string)
	local pool = flyingRock(Vector3.new(0, 0.42, 12), Vector3.new(42, -20, 0))
	local seedPose = DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose
	local continuous, reassigned = newViewer(), newViewer()
	view(continuous, seedPose) -- both observers are active, seeded before either impact (seen = 0)
	view(reassigned, seedPose)
	T.check(continuous.seen == 0 and reassigned.seen == 0, label .. ": both seeded with seen 0")
	local boxes = { footBox(Vector3.new(0.72, 0.5, 12)) }
	for _ = 1, 4 do
		pool:step(1 / 120, function(slot: number)
			return if slot == 2 then boxes else {}
		end, { 2 })
	end
	-- The reassignment lands here, between the seed and the pose that carries serials 1 and 2. Nothing touches the cursor.
	local pose = DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose
	T.check(rockOf(pose).impacts ~= nil and #rockOf(pose).impacts == 2, label .. ": the pose carries serials 1 and 2")
	view(continuous, pose)
	view(reassigned, pose)
	T.note(label .. " continuous: drew [" .. serialsOf(continuous) .. "] seen=" .. tostring(continuous.seen))
	T.note(
		label
			.. " reassigned: drew ["
			.. serialsOf(reassigned)
			.. "] seen="
			.. tostring(reassigned.seen)
			.. " (Phase 1 before: drew [] seen=2)"
	)
	T.check(serialsOf(continuous) == "1,2" and continuous.seen == 2, label .. ": continuous observer draws 1,2")
	T.check(serialsOf(reassigned) == "1,2" and reassigned.seen == 2, label .. ": reassigned observer draws 1,2 in order")
	T.check(reassigned.shown[1].target == 0 and reassigned.shown[2].target == 2, label .. ": dust first, then the fighter cue")
	-- Exactly once: the same and every later snapshot draw nothing more.
	view(reassigned, pose)
	view(reassigned, DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose)
	view(reassigned, seedPose) -- an older snapshot arriving after the reassignment
	T.check(serialsOf(reassigned) == "1,2" and reassigned.seen == 2, label .. ": nothing repeats, got " .. serialsOf(reassigned))
	return pool, pose
end

T.test("duel item impact: local reassignment (Duel.luau ~361) keeps the impact cursor: floor-then-foot cues draw 1,2 once", function()
	reassignmentRun("local assign")
end)

T.test("duel item impact: opponent slot change (Duel.luau ~852) keeps the impact cursor: floor-then-foot cues draw 1,2 once", function()
	reassignmentRun("opponent slot change")
end)

T.test("duel item impact: older cues stay suppressed across reassignment", function()
	local pool = flyingRock(Vector3.new(0, 0.42, 12), Vector3.new(42, -20, 0))
	local seedPose = DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose
	local boxes = { footBox(Vector3.new(0.72, 0.5, 12)) }
	local lost: { DuelNet.Pose } = {}
	for _ = 1, 4 do
		pool:step(1 / 120, function(slot: number)
			return if slot == 2 then boxes else {}
		end, { 2 })
		table.insert(lost, DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose)
	end
	local viewer = newViewer()
	view(viewer, seedPose)
	view(viewer, lost[#lost])
	T.check(serialsOf(viewer) == "1,2" and viewer.seen == 2, "the observer already drew serials 1,2")
	-- Reassignment happens (no cursor change); then snapshots still carrying 1,2, and older ones, arrive.
	view(viewer, lost[#lost])
	for _, pose in lost do
		view(viewer, pose)
	end
	view(viewer, seedPose)
	T.check(serialsOf(viewer) == "1,2" and viewer.seen == 2, "no old cue replays after reassignment, got " .. serialsOf(viewer))
	-- Only a genuinely newer impact draws.
	dropAgain(pool)
	view(viewer, DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose)
	T.check(#viewer.shown == 3 and viewer.shown[3].serial == 3, "the next fresh impact draws once, got " .. serialsOf(viewer))
end)

T.test("duel item impact: a new observer (empty cursor) skips history on its first snapshot, then draws the next impact", function()
	local pool, events = floorThenFoot()
	T.check(#events == 2, "two impacts happened before the observer arrived")
	local fresh = newViewer()
	T.check(fresh.seen == nil, "a new observer has no cursor")
	view(fresh, DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose)
	T.check(#fresh.shown == 0 and fresh.seen == 2, "first snapshot holds 1,2: drawn none, cursor jumps to 2")
	dropAgain(pool)
	view(fresh, DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose)
	T.check(#fresh.shown == 1 and fresh.shown[1].serial == 3, "then the next new impact draws, got " .. serialsOf(fresh))
end)

-- Attribution: impacts carry the struck fighter's assignment id (0 for the arena) so a delayed cue never flashes a replacement.
local ASSIGN_A, ASSIGN_B = 0x1234, 0x1235

T.test("duel item impact: the wire carries the struck fighter's assignment (0 for the arena)", function()
	local pool = flyingRock(Vector3.new(0, 3, 12), Vector3.zero)
	local items = pool:poseItems()
	local posed = items[ROCK]
	local list: { DuelNet.ItemImpact } = {
		{ serial = 1, target = 0, assignment = 0, region = nil, point = Vector3.new(1, 0, 2), speed = 10 },
		{ serial = 2, target = 2, assignment = ASSIGN_A, region = "LeftLeg", point = Vector3.new(1, 0.5, 2), speed = 30 },
	}
	posed.impacts, posed.impact = list, list[2]
	local round = rockOf(DuelNet.decodePose(DuelNet.encodePose(0, {}, items)) :: DuelNet.Pose)
	T.check(round.impacts ~= nil and #round.impacts == 2, "both impacts round trip")
	local arena, foot = (round.impacts :: any)[1], (round.impacts :: any)[2]
	T.check(arena.assignment == 0 and arena.target == 0, "the arena impact has assignment 0")
	T.check(foot.assignment == ASSIGN_A and foot.target == 2, "the fighter impact keeps assignment 0x1234")
	T.check(round.impact ~= nil and round.impact.assignment == ASSIGN_A, "the newest impact carries it too")
	T.check(DuelNet.VERSION == 7, "wire version 7")
end)

T.test("duel item impact: the real step records the slot's assignment on the fighter impact and 0 on the arena one", function()
	local pool = flyingRock(Vector3.new(0, 0.42, 12), Vector3.new(42, -20, 0))
	local boxes = { footBox(Vector3.new(0.72, 0.5, 12)) }
	local events = {}
	for _ = 1, 4 do
		for _, event in
			pool:step(1 / 120, function(slot: number)
				return if slot == 2 then boxes else {}
			end, { 2 }, function(slot: number)
				return if slot == 2 then ASSIGN_A else 0
			end)
		do
			table.insert(events, event)
		end
	end
	T.check(#events == 2, "two impacts, got " .. #events)
	T.check(events[1].target == 0 and events[2].target == 2, "arena first, then slot 2")
	local pose = DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose
	local impacts = rockOf(pose).impacts :: { DuelNet.ItemImpact }
	T.check(impacts[1].target == 0 and impacts[1].assignment == 0, "the arena impact records assignment 0")
	T.check(impacts[2].target == 2 and impacts[2].assignment == ASSIGN_A, "the fighter impact records slot 2's assignment")
	T.check(DuelEdges.impactAttributed(impacts[2], ASSIGN_A), "attributed to the original assignment")
	T.check(not DuelEdges.impactAttributed(impacts[2], ASSIGN_B), "not to the replacement in the same slot")
end)

T.test("duel item impact: a flash needs the same assignment; a delayed impact never flashes a replacement", function()
	local pool = flyingRock(Vector3.new(0, 0.42, 12), Vector3.new(42, -20, 0))
	local boxes = { footBox(Vector3.new(0.72, 0.5, 12)) }
	for _ = 1, 4 do
		pool:step(1 / 120, function(slot: number)
			return if slot == 2 then boxes else {}
		end, { 2 })
	end
	local pose = DuelNet.decodePose(encoded(pool)) :: DuelNet.Pose
	local impacts = rockOf(pose).impacts :: { DuelNet.ItemImpact }
	local viewer = newViewer()
	view(viewer, DuelNet.decodePose(encoded(flyingRock(Vector3.new(0, 0.42, 12), Vector3.new(42, -20, 0)))) :: DuelNet.Pose)
	-- Build the impact the server would have recorded for assignment A on slot 2.
	local onA = table.clone(impacts[2])
	onA.assignment = ASSIGN_A
	T.check(DuelEdges.impactAttributed(onA, ASSIGN_A), "the same assignment is attributed")
	T.check(not DuelEdges.impactAttributed(onA, ASSIGN_B), "a replacement in the same slot is not")
	T.check(not DuelEdges.impactAttributed(onA, nil), "an empty slot is not")
	local arena = table.clone(impacts[1])
	T.check(arena.target == 0 and arena.assignment == 0, "the arena impact is unattributed on the wire")
	T.check(not DuelEdges.impactAttributed(arena, ASSIGN_A) and not DuelEdges.impactAttributed(arena, 0), "never flashes a fighter")
	local unknown = table.clone(onA)
	unknown.assignment = 0
	T.check(
		not DuelEdges.impactAttributed(unknown, 0) and not DuelEdges.impactAttributed(unknown, ASSIGN_A),
		"assignment 0 never attributes"
	)
	-- The cue is still drawn (the world effect is kept) even when the flash is not.
	local seen, draw = DuelEdges.impactSteps(0, { onA })
	T.check(seen == onA.serial and #draw == 1 and draw[1].point == onA.point, "the world effect still draws at the recorded point")
end)

T.test("duel item impact: impact history and item size stay bounded", function()
	local pool = flyingRock(Vector3.new(0, 3, 12), Vector3.zero)
	local none = encoded(pool)
	local base = buffer.len(none)
	local rock = pool:itemAt(ROCK) :: DuelItems.Item
	-- Build k-impact items by hand, over and above the bound.
	local function item(count: number): DuelNet.PoseItem
		local posed = pool:poseItems()[ROCK]
		local list: { DuelNet.ItemImpact } = {}
		for i = 1, count do
			table.insert(list, { serial = 100 + i, target = 0, assignment = 0, region = nil, point = Vector3.new(1, 0, 2), speed = 10 })
		end
		posed.impacts = if count > 0 then list else nil
		posed.impact = list[#list]
		return posed
	end
	for k = 1, History do
		local items = pool:poseItems()
		items[ROCK] = item(k)
		local size = buffer.len(DuelNet.encodePose(0, {}, items))
		T.check(size - base == 1 + 24 * k, "k=" .. k .. ": item grows by 1 + 24k bytes, got " .. (size - base))
		local round = rockOf(DuelNet.decodePose(DuelNet.encodePose(0, {}, items)) :: DuelNet.Pose)
		T.check(round.impacts ~= nil and #round.impacts == k, "k=" .. k .. ": round trip keeps " .. k)
		T.check(round.impacts ~= nil and round.impacts[k].serial == 100 + k, "newest last")
	end
	-- Many real impacts: the published history never exceeds the bound and is consecutive, oldest first.
	for n = 1, History * 3 do
		rock.position = Vector3.new(-20, 0.42, -20)
		rock.velocity = Vector3.new(0, -30, 0)
		rock.status = "InFlight"
		for _ = 1, 60 do
			pool:step(1 / 120, function(_: number)
				return {}
			end, { 2 })
		end
		local impacts = (pool:poseItems()[ROCK] :: DuelNet.PoseItem).impacts
		T.check(impacts == nil or #impacts <= History, "after drop " .. n .. ": at most " .. History .. " kept")
		if impacts ~= nil then
			for i = 2, #impacts do
				T.check(impacts[i].serial == impacts[i - 1].serial + 1, "consecutive serials, oldest first")
			end
		end
	end
	T.check(History == 4, "ImpactHistory is 4 (max item 42 + 96 = 138 bytes)")
end)
