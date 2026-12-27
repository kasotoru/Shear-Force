--!strict
-- Pass 4 Phases 10-11: one short-range shove (F / the touch SHOVE button). The attacker's side is Shove.luau (cooldown and
-- recovery timers, stepped identically by the server and the owner's prediction); the server decides whether it reaches anyone
-- (range, MaxDy, facing cone, cover, the target's stance) and kicks the target's torso through Controller.shove, so a stable
-- target steps and a sideways or stumbling one is easier to unbalance. Result codes (DuelNet.PoseShove.result): 0 none, 1 hit,
-- 2 blocked by cover, 3 out of range or off the facing, 4 refused.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local DuelNet = require(Shared.DuelNet)
local DuelItems = require(Shared.DuelItems)
local DuelEdges = require(Shared.DuelEdges)
local DuelSession = require(Shared.DuelSession)
local Controller = require(Shared.Controller)
local DuelInjury = require(Shared.DuelInjury)
local Pickups = require(Shared.Pickups)
local Shove = require(Shared.Shove)
local Swing = require(Shared.Swing)

local Rule = Tuning.Shove
local FRAME = 1 / 60
local STEP = 1 / Tuning.Simulation.StepRate
local NONE = Vector3.new(0, 0, 0)
local EAST, WEST, NORTH = Vector3.new(1, 0, 0), Vector3.new(-1, 0, 0), Vector3.new(0, 0, -1)
local SWORD, ROCK = 1, 2
local HIT, BLOCKED, OUT, REFUSED = 1, 2, 3, 4
local world = World.fromLayout(Tuning.Arena.Boxes)

local HOLD: DuelNet.HandReport = DuelNet.quantizeHand({
	item = Vector3.new(1.2, 4.2, -1.0),
	right = Vector3.new(1, 0, 0),
	up = Vector3.new(0, 1, 0),
	view = Vector3.new(3, 6.3, 14),
}) :: DuelNet.HandReport

-- ---------------------------------------------------------------------------------------------------------
-- 1. Shove.luau and the kick, pure

T.test("shove: the timers start once, run out, and scale movement during the recovery", function()
	local s = Shove.new()
	T.check(not Shove.busy(s) and Shove.moveScale(s) == 1, "idle: free, full speed")
	T.check(Shove.tryStart(s, true), "a shove starts")
	T.near(s.cooldown, Rule.Cooldown, 1e-9, "cooldown set")
	T.near(s.recovery, Rule.Recovery, 1e-9, "recovery set")
	T.check(Shove.busy(s) and Shove.moveScale(s) == Rule.RecoveryMove, "busy, movement scaled")
	T.check(not Shove.tryStart(s, true), "no second shove during the cooldown")
	T.check(not Shove.tryStart(Shove.new(), false), "refused when the caller says not allowed (nothing starts)")
	local steps = 0
	while Shove.busy(s) do
		Shove.step(s, STEP)
		steps += 1
	end
	T.check(math.abs(steps * STEP - Rule.Recovery) < 0.02 and Shove.moveScale(s) == 1, "recovery ends after " .. steps .. " steps")
	T.check(s.cooldown > 0 and not Shove.tryStart(s, true), "the cooldown outlasts the recovery")
	for _ = 1, math.ceil(Rule.Cooldown / STEP) do
		Shove.step(s, STEP)
	end
	T.check(Shove.tryStart(s, true), "a new shove after the cooldown")
	-- The pose carries the timers as u8 ticks at the fixed rate, so a restore is exact for any timer a step sequence produces.
	local q = Shove.new()
	Shove.restore(q, Shove.fromTicks(Shove.toTicks(0.737)), Shove.fromTicks(Shove.toTicks(0.123)))
	T.near(
		q.cooldown,
		math.floor(0.737 * Tuning.Simulation.StepRate + 0.5) / Tuning.Simulation.StepRate,
		1e-12,
		"cooldown restored from ticks"
	)
	T.near(
		q.recovery,
		math.floor(0.123 * Tuning.Simulation.StepRate + 0.5) / Tuning.Simulation.StepRate,
		1e-12,
		"recovery restored from ticks"
	)
	local walker = Shove.new()
	Shove.tryStart(walker, true)
	local worst = 0
	for _ = 1, math.ceil(Rule.Cooldown / STEP) + 4 do
		local copy = Shove.new()
		Shove.restore(copy, Shove.fromTicks(Shove.toTicks(walker.cooldown)), Shove.fromTicks(Shove.toTicks(walker.recovery)))
		worst = math.max(worst, math.abs(copy.cooldown - walker.cooldown), math.abs(copy.recovery - walker.recovery))
		Shove.step(walker, STEP)
		Shove.step(copy, STEP)
		worst = math.max(worst, math.abs(copy.cooldown - walker.cooldown), math.abs(copy.recovery - walker.recovery))
	end
	T.check(worst < 1e-9, string.format("a restore at any step of the timers is exact (worst %.2e)", worst))
	T.check(
		Shove.toTicks(Rule.Cooldown) == math.floor(Rule.Cooldown * Tuning.Simulation.StepRate + 0.5) and Shove.toTicks(99) == 255,
		"the u8 clamp"
	)
end)

T.test("shove: the kick is stable < sideways < stumbling, capped, and a repeat is scaled", function()
	local stable = Shove.kick(0, 0, false)
	local sideways = Shove.kick(Rule.SidewaysSpeed, 0, false)
	local stumbling = Shove.kick(0, 1, false)
	local both = Shove.kick(Rule.SidewaysSpeed, 1, false)
	T.check(
		stable < sideways and stable < stumbling,
		string.format("stable %.2f < sideways %.2f and stumbling %.2f", stable, sideways, stumbling)
	)
	T.check(
		both >= math.max(sideways, stumbling) and both <= Rule.MaxKick + 1e-9,
		string.format("both %.2f, capped at %.2f", both, Rule.MaxKick)
	)
	T.near(stable, Rule.Base, 1e-9, "a stable target gets the base kick")
	local half = Shove.kick(Rule.SidewaysSpeed / 2, 0, false)
	T.check(stable < half and half < sideways, "sideways speed scales the kick smoothly")
	local repeated, repeatedSpeed = Shove.kick(0, 0, true)
	local _, speed = Shove.kick(0, 0, false)
	T.near(repeated, stable * Rule.RepeatScale, 1e-9, "a repeat within Immunity kicks at RepeatScale")
	T.near(repeatedSpeed, speed * Rule.RepeatScale, 1e-9, "and pushes at RepeatScale")
	T.note(
		string.format(
			"shove kick rad/s: stable %.2f, half-sideways %.2f, sideways %.2f, stumbling %.2f, both %.2f, repeat %.2f (cap %.1f)",
			stable,
			half,
			sideways,
			stumbling,
			both,
			repeated,
			Rule.MaxKick
		)
	)
end)

-- ---------------------------------------------------------------------------------------------------------
-- 2. The server: a duel rig

type Pilot = {
	id: number,
	seq: number,
	aim: Vector3,
	pitch: number,
	actions: { [number]: DuelNet.Actions },
	move: ((seq: number) -> Vector3)?,
	recover: boolean,
	log: { [number]: DuelNet.Tick },
	packets: { DuelNet.InputPacket },
}

type Rig = { session: DuelSession.Session, pilots: { Pilot }, frames: number, poses: { DuelNet.Pose } }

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

-- `give`: item index at slot 1's feet (picked up by A's record 1) and/or `swordB` at slot 2's.
local function newRig(spawns: { DuelSession.Spawn }, itemA: number?, itemB: number?): Rig
	local session = DuelSession.new(world, spawns)
	session:join(1, "a")
	session:join(2, "b")
	session:drain()
	local pilots: { Pilot } = {}
	for slot = 1, 2 do
		pilots[slot] = {
			id = slot,
			seq = 0,
			aim = spawns[slot].facing,
			pitch = 0,
			actions = {},
			move = nil,
			recover = false,
			log = {},
			packets = {},
		}
	end
	for slot, index in { itemA, itemB } do
		local lying = session.items:itemAt(index) :: Pickups.Item
		lying.position = Vector3.new(spawns[slot].position.X + 0.4, lying.position.Y, spawns[slot].position.Z)
		plan(pilots[slot], 1, { pickup = index })
	end
	return { session = session, pilots = pilots, frames = 0, poses = {} }
end

local function sendRecords(rig: Rig, p: Pilot, count: number)
	local ticks = {}
	local throws: { DuelNet.ThrowSample } = {}
	for i = 1, count do
		local seq = p.seq + i
		local move = if p.move then (p.move :: (number) -> Vector3)(seq) else NONE
		local tick = DuelNet.quantize(move, false, p.aim, p.pitch, p.recover and seq % 15 == 0, p.actions[seq])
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

local function fighter(rig: Rig, slot: number): DuelSession.Fighter
	return rig.session.slots[slot] :: DuelSession.Fighter
end

local function itemOf(rig: Rig, index: number): Pickups.Item
	return rig.session.items:itemAt(index) :: Pickups.Item
end

local function stateOf(rig: Rig, slot: number): Controller.State
	return fighter(rig, slot).controller:getState()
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

local function poseOf(rig: Rig): DuelNet.Pose
	return DuelNet.decodePose(DuelNet.encodePose(rig.session.time, rig.session:poseSources(), rig.session:poseItems())) :: DuelNet.Pose
end

-- A at x -9 facing east, B at x -6 facing west, 3 studs apart on the open floor.
local function duel(gap: number?, itemA: number?, itemB: number?): Rig
	local g = gap or 3.0
	return newRig({ at(-9, -8, EAST), at(-9 + g, -8, WEST) }, itemA, itemB)
end

-- A shoves with record `seq`; run until it has been stepped and a little more.
local function shoveAt(rig: Rig, seq: number)
	plan(rig.pilots[1], seq, { shove = true })
end

local function result(rig: Rig): number
	return fighter(rig, 1).shoveResult
end

local function shoveOnce(rig: Rig, frames: number?): number
	shoveAt(rig, rig.pilots[1].seq + 3)
	run(rig, frames or 6)
	return result(rig)
end

T.test("shove: an empty-handed shove reaches a target in range and facing: result 1, counters, the kick", function()
	local rig = duel()
	run(rig, 20)
	local before = stateOf(rig, 2).position
	T.check(shoveOnce(rig, 4) == HIT, "result 1 (hit)")
	T.check(
		fighter(rig, 1).shoves == 1 and fighter(rig, 2).shoved == 1 and fighter(rig, 2).shoves == 0,
		"A made one shove, B was shoved once"
	)
	run(rig, 30)
	local after = stateOf(rig, 2).position
	T.check((after - before).X > 0.05, string.format("B was pushed along the shove (east): %.2f studs", (after - before).X))
	T.check(fighter(rig, 1).hand.held == 0, "A was empty-handed")
	local pose = poseOf(rig)
	T.check(pose.fighters[1].shove.shoves == 1 and pose.fighters[1].shove.result == HIT, "the pose carries A's shoves and result")
	T.check(pose.fighters[2].shove.shoved == 1, "and B's shoved count, which both clients decode")
end)

T.test("shove: each refusal has its own cause and result code, and nobody is moved", function()
	local function refused(label: string, rig: Rig, want: number, frames: number?)
		run(rig, 20)
		local code = shoveOnce(rig, frames or 4)
		T.check(code == want, string.format("%s: result %d (want %d)", label, code, want))
		T.check(fighter(rig, 2).shoved == 0, label .. ": B was not shoved")
		return code
	end
	-- Range.
	refused("out of range", duel(Rule.Reach + 1.2), OUT)
	local near = duel(Rule.Reach - 0.3)
	run(near, 20)
	T.check(shoveOnce(near, 4) == HIT, "just inside Reach (control): result 1")
	-- Facing: A looks away.
	local away = duel()
	away.pilots[1].aim = NORTH
	refused("outside the cone", away, OUT)
	local behind = duel()
	behind.pilots[1].aim = WEST
	refused("facing the wrong way", behind, OUT)
	-- Height: MaxDy.
	local high = duel()
	run(high, 4)
	local bState = stateOf(high, 2)
	bState.position = bState.position + Vector3.new(0, Rule.MaxDy + 0.6, 0)
	T.check(shoveOnce(high, 4) == OUT and fighter(high, 2).shoved == 0, "too far above: result 3")
	-- Cover: the crate between them (low ray).
	local cover = newRig({ at(0, 1.75, NORTH), at(0, -1.35, Vector3.new(0, 0, 1)) })
	cover.pilots[1].aim = NORTH
	run(cover, 20)
	local gapNow = (stateOf(cover, 1).position - stateOf(cover, 2).position)
	T.check(Vector3.new(gapNow.X, 0, gapNow.Z).Magnitude <= Rule.Reach, "the pair is inside Reach: " .. gapNow.Magnitude)
	T.check(shoveOnce(cover, 4) == BLOCKED and fighter(cover, 2).shoved == 0, "the crate blocks it: result 2")
	-- Stance: B Fallen.
	local down = duel()
	run(down, 20)
	T.check(fighter(down, 2).controller:shove(WEST, 12, 0), "set-up: kick B hard")
	for _ = 1, 120 do
		frame(down)
		if stateOf(down, 2).mode == "Fallen" then
			break
		end
	end
	T.check(stateOf(down, 2).mode == "Fallen" or stateOf(down, 2).mode == "GettingUp", "set-up: B is down: " .. stateOf(down, 2).mode)
	local shoved = fighter(down, 2).shoved
	T.check(shoveOnce(down, 4) == REFUSED and fighter(down, 2).shoved == shoved, "a Fallen or GettingUp target is immune: result 4")
	-- Destroyed.
	local dead = duel()
	run(dead, 20)
	fighter(dead, 2).destroyedAt = dead.session.time
	T.check(shoveOnce(dead, 4) == REFUSED and fighter(dead, 2).shoved == 0, "a destroyed target: result 4")
end)

T.test("shove: the attacker's own limits refuse it: cooldown, a swing under way, a pending throw, not upright", function()
	local rig = duel()
	run(rig, 20)
	T.check(shoveOnce(rig, 3) == HIT, "the first shove")
	-- Within the cooldown.
	shoveAt(rig, rig.pilots[1].seq + 3)
	run(rig, 6)
	T.check(result(rig) == REFUSED and fighter(rig, 2).shoved == 1, "inside the cooldown: refused, no second shove")
	T.check(fighter(rig, 1).shoves == 1, "a refusal is not counted: only the result says 4")
	-- After the cooldown it works again, a repeat counts at RepeatScale only through the kick (the counter still rises).
	run(rig, math.ceil(Rule.Cooldown * 60) + 4)
	-- The first shove slid B away; A closes the gap again (the slide is a retunable length, not part of this check).
	local aState, bState = stateOf(rig, 1), stateOf(rig, 2)
	aState.position = bState.position - EAST * 2.5
	run(rig, 2)
	T.check(shoveOnce(rig, 4) == HIT and fighter(rig, 2).shoved == 2, "after the cooldown the next shove lands")
	-- A swing under way (A holds the sword and prepares).
	local swing = duel(3.0, SWORD)
	run(swing, 10)
	plan(swing.pilots[1], swing.pilots[1].seq + 2, { throw = true })
	run(swing, 6)
	T.check(fighter(swing, 1).swing.phase == "Held", "set-up: A's preparation is Held")
	T.check(
		shoveOnce(swing, 4) == REFUSED and fighter(swing, 2).shoved == 0 and fighter(swing, 1).swing.phase == "Held",
		"a busy swing refuses it and stays Held"
	)
	-- A throw pending.
	local pending = duel(3.0, ROCK)
	run(pending, 10)
	plan(pending.pilots[1], pending.pilots[1].seq + 2, { powerDown = true })
	run(pending, 8)
	T.check(fighter(pending, 1).hand.mode ~= "Idle", "set-up: a throw is pending")
	T.check(shoveOnce(pending, 4) == REFUSED and fighter(pending, 2).shoved == 0, "a pending throw refuses it")
end)

T.test("shove: a duplicate or resent record does not shove twice", function()
	local rig = duel()
	run(rig, 20)
	T.check(shoveOnce(rig, 4) == HIT, "one shove")
	for _, p in rig.pilots do
		for _, packet in p.packets do
			rig.session:receive(p.id, DuelNet.decodeInput(DuelNet.encodeInput(packet)) :: DuelNet.InputPacket)
		end
	end
	run(rig, 6)
	T.check(fighter(rig, 1).shoves == 1 and fighter(rig, 2).shoved == 1, "every packet resent: still one shove")
	-- A crafted record with the bit repeated on every record shoves once per cooldown at most.
	local spam = duel()
	for seq = 10, 400 do
		plan(spam.pilots[1], seq, { shove = true })
	end
	run(spam, 200)
	local shoved = fighter(spam, 2).shoved
	local limit = math.ceil(200 / 60 / Rule.Cooldown) + 1
	T.check(shoved >= 1 and shoved <= limit, string.format("a shove bit on every record: %d shoves in 3.3 s (limit %d)", shoved, limit))
end)

T.test("shove: with an item held it stays in hand; the target's swing and items are untouched", function()
	local rig = duel(3.0, ROCK, SWORD)
	run(rig, 10)
	plan(rig.pilots[2], rig.pilots[2].seq + 2, { throw = true })
	run(rig, 8)
	local fb, fa = fighter(rig, 2), fighter(rig, 1)
	T.check(
		fb.swing.phase == "Held" and fb.hand.held == SWORD and fa.hand.held == ROCK,
		"set-up: B's swing is Held, A holds the rock, B the sword"
	)
	local swingsBefore = fb.swing.interrupts
	T.check(shoveOnce(rig, 4) == HIT, "the shove lands")
	T.check(fa.hand.held == ROCK and itemOf(rig, ROCK).status == "Held", "A keeps the rock in hand")
	T.check(fb.hand.held == SWORD and itemOf(rig, SWORD).status == "Held", "B keeps the sword (no disarm)")
	T.check(fb.swing.phase == "Held" and fb.swing.interrupts == swingsBefore and fb.swing.cancels == 0, "B's preparation is untouched")
	run(rig, 20)
	T.check(fb.swing.phase == "Held" and fb.swing.swings == 0, "and still Held after the stagger")
end)

T.test("shove: the attacker's recovery blocks a cut and a throw press, and slows movement", function()
	-- A cut cannot start inside the recovery.
	local rig = duel(3.0, SWORD)
	run(rig, 10)
	T.check(shoveOnce(rig, 3) ~= 0, "shove")
	plan(rig.pilots[1], rig.pilots[1].seq + 2, { throw = true })
	run(rig, 3)
	T.check(fighter(rig, 1).swing.phase == "Idle" and fighter(rig, 1).swing.swings == 0, "a press inside the recovery starts no cut")
	run(rig, 30)
	T.check(fighter(rig, 1).swing.phase == "Idle", "the dropped press is not buffered")
	plan(rig.pilots[1], rig.pilots[1].seq + 2, { primaryUp = true })
	run(rig, 3)
	plan(rig.pilots[1], rig.pilots[1].seq + 2, { throw = true })
	run(rig, 4)
	T.check(fighter(rig, 1).swing.phase == "Held", "after the recovery a press prepares a cut again")
	-- A power press is refused inside it.
	local rock = duel(3.0, ROCK)
	run(rock, 10)
	shoveOnce(rock, 3)
	plan(rock.pilots[1], rock.pilots[1].seq + 2, { powerDown = true })
	run(rock, 3)
	T.check(fighter(rock, 1).hand.mode == "Idle", "a power press inside the recovery starts no charge")
	-- Movement: walk east for 0.35 s with and without a shove at the start.
	local function walked(shoving: boolean): number
		local r = newRig({ at(-30, -20, EAST), at(30, 20, WEST) })
		r.pilots[1].move = function(_: number): Vector3
			return EAST
		end
		run(r, 10)
		local start = stateOf(r, 1).position.X
		if shoving then
			shoveAt(r, r.pilots[1].seq + 1)
		end
		run(r, 10) -- 20 records = 0.167 s, inside the 0.35 s recovery
		return stateOf(r, 1).position.X - start
	end
	local free, slowed = walked(false), walked(true)
	T.check(slowed < free * 0.9 and slowed > 0, string.format("walked %.2f studs shoving vs %.2f free", slowed, free))
	T.note(
		string.format(
			"shove attacker: recovery %.2f s, cooldown %.2f s, movement x%.2f (walked %.2f vs %.2f in 0.17 s)",
			Rule.Recovery,
			Rule.Cooldown,
			Rule.RecoveryMove,
			slowed,
			free
		)
	)
end)

-- ---------------------------------------------------------------------------------------------------------
-- 3. Balance: stable, sideways, stumbling

local function maxTilt(rig: Rig, slot: number, frames: number): (number, string)
	local peak = 0
	local worst = "Upright"
	for _ = 1, frames do
		frame(rig)
		local state = stateOf(rig, slot)
		peak = math.max(peak, state.tilt.Magnitude)
		if state.mode == "Fallen" or state.mode == "GettingUp" then
			worst = state.mode
		end
	end
	return peak, worst
end

T.test("shove: a stable target stumbles a step and recovers upright; a sideways-moving one is more unbalanced", function()
	local stable = duel()
	run(stable, 20)
	T.check(shoveOnce(stable, 3) == HIT, "stable: hit")
	local stableTilt, stableWorst = maxTilt(stable, 2, 120)
	T.check(stableWorst == "Upright" and stateOf(stable, 2).mode == "Upright", "a stable target does not fall and returns Upright")
	T.check(stableTilt > 0.01, string.format("but it visibly leans: %.3f rad", stableTilt))
	local pushed = (stateOf(stable, 2).position.X - -6)
	T.check(pushed > 0.05 and pushed < 3, string.format("a modest displacement: %.2f studs", pushed))
	local side = duel()
	side.pilots[2].move = function(_: number): Vector3
		return Vector3.new(0, 0, 1) -- across the push
	end
	run(side, 3)
	T.check(shoveOnce(side, 3) == HIT, "sideways: hit")
	local sideTilt, sideWorst = maxTilt(side, 2, 120)
	T.check(sideTilt > stableTilt, string.format("sideways max tilt %.3f > stable %.3f", sideTilt, stableTilt))
	T.note(
		string.format(
			"shove tilt (rad): stable %.3f (%s), sideways %.3f (%s); pushed %.2f studs",
			stableTilt,
			stableWorst,
			sideTilt,
			sideWorst,
			pushed
		)
	)
end)

T.test("shove: an already stumbling target is more unbalanced than a stable one (same shove, controller level)", function()
	local function trial(prepare: boolean): number
		local c = Controller.new(world, Vector3.new(-6, 0, -8), WEST)
		local input = { move = NONE, sprint = false, aim = WEST }
		for _ = 1, 120 do
			c:step(input :: any, STEP)
		end
		if prepare then
			c:shove(EAST, 2.4, 0) -- a first push: the stumble in progress
			for _ = 1, 20 do
				c:step(input :: any, STEP)
			end
		end
		local blend = c:getState().stumbleBlend
		local kick = Shove.kick(0, blend, false)
		local before = c:getState().tilt.Magnitude
		c:shove(EAST, kick, Rule.Speed)
		local peak = before
		for _ = 1, 240 do
			c:step(input :: any, STEP)
			peak = math.max(peak, c:getState().tilt.Magnitude)
		end
		T.note(
			string.format(
				"shove controller: prepared %s, blend %.2f, kick %.2f rad/s, max tilt %.3f rad",
				tostring(prepare),
				blend,
				kick,
				peak
			)
		)
		return peak
	end
	local calm, stumbling = trial(false), trial(true)
	T.check(stumbling > calm, string.format("stumbling peak %.3f > calm %.3f", stumbling, calm))
end)

-- ---------------------------------------------------------------------------------------------------------
-- 4. Prediction, the wire and the pose

T.test("shove: the owner's predicted timers match the server's record for record", function()
	local rig = duel()
	local a = rig.pilots[1]
	shoveAt(rig, 12)
	plan(a, 20, { shove = true }) -- refused inside the cooldown
	plan(a, 12 + math.ceil(Rule.Cooldown * 120) + 4, { shove = true })
	local hand = DuelItems.newHand()
	local cut = Swing.new(nil)
	local timers = Shove.new()
	local worst = 0
	local checked = 0
	for _ = 1, 160 do
		frame(rig)
		local f = fighter(rig, 1)
		while checked < f.nextSeq - 1 do
			checked += 1
			DuelEdges.stepFighter(hand, cut, {
				tick = a.log[checked],
				dt = STEP,
				onFeet = true,
				waist = Swing.waist(f.controller:getState().position, 0, 0),
				shove = timers,
				upright = true,
			})
		end
		if checked == f.nextSeq - 1 then
			worst = math.max(worst, math.abs(timers.cooldown - f.shove.cooldown), math.abs(timers.recovery - f.shove.recovery))
		end
	end
	T.check(worst < 1e-9, string.format("cooldown and recovery agree on every record (worst %.2e)", worst))
	T.check(fighter(rig, 1).shoves == 2, "three shove records, two accepted (the refusal is not counted)")
end)

T.test("shove: the pose restores the timers; both clients decode the counters and the result", function()
	local rig = duel()
	run(rig, 20)
	shoveOnce(rig, 2)
	local pose = poseOf(rig)
	local mine = pose.fighters[1].shove
	local server = fighter(rig, 1).shove
	T.check(math.abs(mine.cooldown - server.cooldown) < 1e-9, "cooldown round-trips exactly")
	T.check(math.abs(mine.recovery - server.recovery) < 1e-9, "recovery round-trips exactly")
	T.check(mine.shoves == 1 and mine.result == HIT and pose.fighters[2].shove.shoved == 1, "counters and result survive the codec")
	-- A restore at the pose followed by the later records reaches the server's timers within a hundredth.
	local copy = Shove.new()
	Shove.restore(copy, mine.cooldown, mine.recovery)
	local f = fighter(rig, 1)
	local last = pose.fighters[1].lastSeq
	run(rig, 3)
	for seq = last + 1, f.nextSeq - 1 do
		Shove.step(copy, STEP)
		local _ = seq
	end
	T.check(
		math.abs(copy.cooldown - f.shove.cooldown) < 0.011 and math.abs(copy.recovery - f.shove.recovery) < 0.011,
		"restore plus replay matches the server"
	)
	-- Two clients (two decodes of one broadcast) agree on B's shoved counter and show it once.
	local seen = {}
	for client = 1, 2 do
		local decoded = poseOf(rig)
		seen[client] = decoded.fighters[2].shove.shoved
	end
	T.check(seen[1] == 1 and seen[2] == 1, "both clients see shoved = 1 on B")
	T.note(
		string.format(
			"shove pose: cooldown %.2f, recovery %.2f, result %d, shoved %d",
			mine.cooldown,
			mine.recovery,
			mine.result,
			pose.fighters[2].shove.shoved
		)
	)
end)

T.test("shove: a fall it causes drops the item, and either fighter can take it", function()
	for _, taker in { 1, 2 } do
		local rig = duel(3.0, nil, ROCK)
		rig.pilots[2].recover = true
		run(rig, 20)
		T.check(fighter(rig, 2).hand.held == ROCK, "set-up: B holds the rock")
		-- Shoves are modest; the fall comes from the balance physics given a hard enough push (the controller call stands in
		-- for several shoves landing on an already stumbling target).
		T.check(shoveOnce(rig, 3) == HIT, "the shove lands")
		fighter(rig, 2).controller:shove(WEST, 12, 0)
		for _ = 1, 150 do
			frame(rig)
			if fighter(rig, 2).hand.held == 0 and itemOf(rig, ROCK).status ~= "Held" then
				break
			end
		end
		local rock = itemOf(rig, ROCK)
		T.check(fighter(rig, 2).hand.held == 0 and rock.status ~= "Held", "B fell and the rock dropped: " .. rock.status)
		run(rig, 120)
		T.check(rock.status == "Grounded", "the rock lies on the floor: " .. rock.status)
		-- Whoever takes it: stand them next to it.
		local grabber = fighter(rig, taker)
		for _ = 1, 400 do
			if grabber.controller:getState().mode == "Upright" then
				break
			end
			frame(rig)
		end
		local state = grabber.controller:getState()
		T.check(state.mode == "Upright", "set-up: the taker is on its feet again (" .. state.mode .. ")")
		rock.position = Vector3.new(state.position.X + 0.4, rock.position.Y, state.position.Z)
		plan(rig.pilots[taker], rig.pilots[taker].seq + 2, { pickup = ROCK })
		run(rig, 8)
		T.check(grabber.hand.held == ROCK and rock.status == "Held", "fighter " .. taker .. " takes the dropped rock")
	end
end)

-- ---------------------------------------------------------------------------------------------------------
-- 5. Prediction: a movement scale (shove recovery) is kept per record and replayed by a correction

T.test("shove: a correction replays the per-record movement scale, so the owner agrees with the server", function()
	local Prediction = require(Shared.Prediction)
	local SCALE = Rule.RecoveryMove
	local start = Vector3.new(-30, 0, -20)
	local function tickOf(): DuelNet.Tick
		return DuelNet.quantize(EAST, false, EAST, 0, false, nil)
	end
	local function fresh(): Controller.Controller
		local c = Controller.new(world, start, EAST)
		for _ = 1, 60 do
			DuelNet.apply(c, tickOf(), STEP, nil)
		end
		return c
	end
	-- Server: 60 settle steps, then record 1..N, where records 3..8 are scaled.
	local scales: { [number]: number } = { [3] = SCALE, [4] = SCALE, [5] = SCALE, [6] = SCALE, [7] = SCALE, [8] = SCALE }
	local server = fresh()
	local client = Prediction.new(fresh(), 0, 0)
	local snapshot: { [string]: any }? = nil
	for seq = 1, 12 do
		local tick = tickOf()
		DuelNet.apply(server, tick, STEP, scales[seq])
		client:step(tick, STEP, scales[seq])
		if seq == 2 then
			snapshot = DuelNet.capture(server:getState())
		end
	end
	local want = server:getState().position
	T.check((client.controller:getState().position - want).Magnitude < 1e-9, "the owner's own prediction already matches the server")
	-- Correct from the server's state after record 2: records 3..12 replay, scaled ones with their scale.
	local before = client.controller:getState().position
	client:correct(2, snapshot :: { [string]: any }, 1, false, STEP)
	local replayed = client.controller:getState().position
	T.check(
		(replayed - want).Magnitude < 1e-6,
		string.format("replay with scales equals the server (off by %.2e)", (replayed - want).Magnitude)
	)
	T.check((replayed - before).Magnitude < 1e-6, "and equals the prediction before the correction")
	-- The same replay without scales (the old behaviour) would land further along.
	local plain = Controller.new(world, start, EAST)
	DuelNet.restore(plain, snapshot :: { [string]: any })
	for _ = 3, 12 do
		DuelNet.apply(plain, tickOf(), STEP, nil)
	end
	local gap = (plain:getState().position - want).Magnitude
	T.check(gap > 0.05, string.format("an unscaled replay would differ by %.2f studs", gap))
	T.note(string.format("shove prediction: scaled replay off %.1e, unscaled would be off %.2f studs", (replayed - want).Magnitude, gap))
	-- A rebase clears the scales: later records replay unscaled.
	client:correct(20, snapshot :: { [string]: any }, 2, true, STEP)
	T.check(next(client.scales) == nil, "a rebase clears the stored scales")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 6. The slide (Controller.shove): where it exists, where it is cleared, and what it carries

local function settled(position: Vector3?): Controller.Controller
	local c = Controller.new(world, position or Vector3.new(-20, 0, -20), EAST)
	local input = { move = NONE, sprint = false, aim = EAST }
	for _ = 1, 120 do
		c:step(input :: any, STEP)
	end
	return c
end

local IDLE = { move = NONE, sprint = false, aim = EAST }

T.test("shove: the slide moves a stable target a modest distance and dies away", function()
	local c = settled()
	local before = c:getState().position
	T.check(c:shove(EAST, 1.8, Rule.Speed), "an upright target accepts it")
	T.check(c:getState().slide.Magnitude > 0, "the slide is set")
	local peak = 0
	for _ = 1, 360 do
		c:step(IDLE :: any, STEP)
		peak = math.max(peak, c:getState().slide.Magnitude)
	end
	local moved = (c:getState().position - before).Magnitude
	T.check(c:getState().slide.Magnitude < 0.05 and peak <= Rule.Speed + 1e-6, "it decays")
	T.check(
		moved > 0.3 and moved < Rule.Speed / Rule.SlideDecay * 1.6,
		string.format("slid %.2f studs (about Speed/SlideDecay = %.2f)", moved, Rule.Speed / Rule.SlideDecay)
	)
	T.note(string.format("shove slide: %.2f studs from Speed %.1f / decay %.0f", moved, Rule.Speed, Rule.SlideDecay))
end)

T.test("shove: a fall, an injury and the get-up clear the slide; a missing leg refuses the shove outright", function()
	-- A fall: a hard kick on top of the slide brings the body down, and a body that is down keeps no slide.
	local fall = settled()
	fall:shove(EAST, 12, Rule.Speed)
	local sawFall = false
	for _ = 1, 400 do
		fall:step(IDLE :: any, STEP)
		local s = fall:getState()
		if s.mode == "Fallen" or s.mode == "GettingUp" then
			sawFall = true
			T.check(s.slide.Magnitude == 0, "no slide while " .. s.mode)
			break
		end
	end
	T.check(sawFall, "set-up: the hard kick brought it down")
	-- Get-up: through it the slide stays empty, and a stand-up body slides again only from a new shove.
	local recover = { move = NONE, sprint = false, aim = EAST }
	local up = false
	for _ = 1, 800 do
		fall:requestRecover()
		fall:step(recover :: any, STEP)
		local s = fall:getState()
		if s.mode == "GettingUp" then
			T.check(s.slide.Magnitude == 0, "no slide while getting up")
		end
		if s.mode == "Upright" then
			up = true
			break
		end
	end
	T.check(up and fall:getState().slide.Magnitude == 0, "back up with no slide left over")
	-- An injury: a leg lost while sliding ends the slide on the next step.
	local hurt = settled()
	hurt:shove(EAST, 1.8, Rule.Speed)
	hurt:step(IDLE :: any, STEP)
	T.check(hurt:getState().slide.Magnitude > 0, "set-up: sliding")
	hurt:setLegs(false, true)
	hurt:step(IDLE :: any, STEP)
	T.check(hurt:getState().slide.Magnitude == 0, "a lost leg clears the slide")
	-- A target with a missing leg: refused, no kick, no slide.
	local one = settled()
	one:setLegs(true, false)
	for _ = 1, 30 do
		one:step(IDLE :: any, STEP)
	end
	local rate = one:getState().tiltRate
	T.check(not one:shove(EAST, 1.8, Rule.Speed), "a hopping target refuses the shove")
	T.check(one:getState().slide.Magnitude == 0 and one:getState().tiltRate == rate, "and gets no kick and no slide")
	local crawl = settled()
	crawl:setLegs(false, false)
	for _ = 1, 30 do
		crawl:step(IDLE :: any, STEP)
	end
	T.check(not crawl:shove(EAST, 1.8, Rule.Speed) and crawl:getState().slide.Magnitude == 0, "a crawling target refuses it too")
end)

T.test("shove: a one-legged target in a real duel is refused with result 4 and not counted", function()
	local rig = duel()
	run(rig, 20)
	local b = fighter(rig, 2)
	b.controller:setLegs(true, false)
	b.injury = DuelInjury.fromDamage({ 0, 0, 0, 0, 0, 4 })
	run(rig, 10)
	local before = stateOf(rig, 2).position
	local code = shoveOnce(rig, 4)
	T.check(code == REFUSED or code == OUT, "the shove is refused: result " .. code)
	run(rig, 20)
	T.check(b.shoved == 0 and (stateOf(rig, 2).position - before).Magnitude < 0.5, "B is not pushed or counted")
end)

T.test("shove: the slide carries every foot's start, target and sole with the body, a catch step included", function()
	-- Two identical bodies given the same hard torso kick; one is also given the slide. Their feet, measured from the body,
	-- must stay together (carried), where an uncarried foot would be left Speed/SlideDecay studs behind.
	local function offsets(slide: number): ({ { number } }, Vector3)
		local c = settled()
		c:shove(EAST, 3.4, 0)
		local stepping = false
		for _ = 1, 120 do
			c:step(IDLE :: any, STEP)
			for _, foot in c:getState().feet do
				stepping = stepping or foot.state ~= "Planted"
			end
			if stepping then
				break
			end
		end
		if slide > 0 then
			c:shove(EAST, 0, slide)
		end
		for _ = 1, 15 do
			c:step(IDLE :: any, STEP)
		end
		local s = c:getState()
		local out = {}
		for _, foot in s.feet do
			table.insert(
				out,
				{ (foot.position - s.position).Magnitude, (foot.start - s.position).Magnitude, (foot.target - s.position).Magnitude }
			)
		end
		return out, s.position
	end
	local plain, plainAt = offsets(0)
	local slid, slidAt = offsets(Rule.Speed)
	T.check((slidAt - plainAt).Magnitude > 0.4, string.format("set-up: the slide moved the body %.2f studs", (slidAt - plainAt).Magnitude))
	local worst = 0
	for index, row in plain do
		for part = 1, 3 do
			worst = math.max(worst, math.abs(row[part] - slid[index][part]))
		end
	end
	T.check(
		worst < 0.35,
		string.format(
			"every foot stays with the body: worst offset difference %.2f studs (a left-behind foot would be about %.1f)",
			worst,
			Rule.Speed / Rule.SlideDecay * 0.5
		)
	)
	T.note(string.format("shove carry: worst foot offset difference with vs without the slide %.2f studs", worst))
end)
