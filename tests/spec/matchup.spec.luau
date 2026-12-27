--!strict
-- Pass 4 Phase 12: the sword / rock / empty-handed matchup through real DuelSession runs. The first half asserts the rules
-- each matchup rests on (feint and release order, hilt, crate cover, limb damage and drops, throwing, rock interruption,
-- shove recovery, rematch/reset and reconnect). The second half probes for dominant loops (bait, rush, harass, shove-lock,
-- scavenge, counter) and reports timings and margins as T.notes; those never fail a build, only the rules above do.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local DuelNet = require(Shared.DuelNet)
local DuelInjury = require(Shared.DuelInjury)
local DuelSession = require(Shared.DuelSession)
local Pickups = require(Shared.Pickups)

local Duel = Tuning.Duel
local Rule = Tuning.Shove
local Cut = Tuning.Interrupt
local FRAME = 1 / 60
local NONE = Vector3.new(0, 0, 0)
local EAST, WEST = Vector3.new(1, 0, 0), Vector3.new(-1, 0, 0)
local NORTH, SOUTH = Vector3.new(0, 0, -1), Vector3.new(0, 0, 1)
local SWORD, ROCK = 1, 2
local world = World.fromLayout(Tuning.Arena.Boxes)

local HOLD: DuelNet.HandReport = DuelNet.quantizeHand({
	item = Vector3.new(1.2, 4.2, -1.0),
	right = Vector3.new(1, 0, 0),
	up = Vector3.new(0, 1, 0),
	view = Vector3.new(3, 6.3, 14),
}) :: DuelNet.HandReport

-- ---------------------------------------------------------------------------------------------------------
-- The rig: two pilots send two records per 1/60 s frame; `move` and `sprint` are per-pilot scripts, `onFrame` a bot hook.

type Pilot = {
	id: number,
	seq: number,
	aim: Vector3,
	pitch: number,
	actions: { [number]: DuelNet.Actions },
	move: ((seq: number) -> Vector3)?,
	sprint: boolean,
	recover: boolean,
	ack: number,
}

type Rig = {
	session: DuelSession.Session,
	pilots: { Pilot },
	frames: number,
	messages: { any },
	onFrame: ((Rig) -> ())?,
}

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

-- `itemA` / `itemB`: an item index lying at that slot's feet, picked up by its record 1.
local function newRig(spawns: { DuelSession.Spawn }, itemA: number?, itemB: number?): Rig
	local session = DuelSession.new(world, spawns)
	session:join(1, "a")
	session:join(2, "b")
	session:drain()
	local pilots: { Pilot } = {}
	for slot = 1, 2 do
		pilots[slot] =
			{ id = slot, seq = 0, aim = spawns[slot].facing, pitch = 0, actions = {}, move = nil, sprint = false, recover = false, ack = 0 }
	end
	for slot, index in { itemA, itemB } do
		local lying = session.items:itemAt(index) :: Pickups.Item
		lying.position = Vector3.new(spawns[slot].position.X + 0.4, lying.position.Y, spawns[slot].position.Z)
		plan(pilots[slot], 1, { pickup = index })
	end
	return { session = session, pilots = pilots, frames = 0, messages = {}, onFrame = nil }
end

local function sendRecords(rig: Rig, p: Pilot, count: number)
	local ticks = {}
	local throws: { DuelNet.ThrowSample } = {}
	for i = 1, count do
		local seq = p.seq + i
		local move = if p.move then (p.move :: (number) -> Vector3)(seq) else NONE
		local tick = DuelNet.quantize(move, p.sprint, p.aim, p.pitch, p.recover and seq % 15 == 0, p.actions[seq])
		table.insert(ticks, tick)
		if DuelNet.throws(tick) and #throws < DuelNet.MaxThrowSamples then
			table.insert(throws, { seq = seq, hand = HOLD })
		end
	end
	local packet: DuelNet.InputPacket = {
		first = p.seq + 1,
		ticks = ticks,
		ack = p.ack,
		hand = HOLD,
		throws = if #throws > 0 then throws else nil,
	}
	rig.session:receive(p.id, DuelNet.decodeInput(DuelNet.encodeInput(packet)) :: DuelNet.InputPacket)
	p.seq += count
end

local function fighter(rig: Rig, slot: number): DuelSession.Fighter
	return rig.session.slots[slot] :: DuelSession.Fighter
end

local function itemOf(rig: Rig, index: number): Pickups.Item
	return rig.session.items:itemAt(index) :: Pickups.Item
end

local function stateOf(rig: Rig, slot: number): any
	return fighter(rig, slot).controller:getState()
end

local function frame(rig: Rig)
	if rig.onFrame then
		(rig.onFrame :: (Rig) -> ())(rig)
	end
	for _, p in rig.pilots do
		sendRecords(rig, p, 2)
	end
	rig.session:step(FRAME)
	for _, message in rig.session:drain() do
		table.insert(rig.messages, message)
	end
	rig.frames += 1
end

local function run(rig: Rig, frames: number)
	for _ = 1, frames do
		frame(rig)
	end
end

local function untilTrue(rig: Rig, limit: number, test: () -> boolean): boolean
	for _ = 1, limit do
		if test() then
			return true
		end
		frame(rig)
	end
	return test()
end

local function total(rig: Rig, slot: number): number
	local sum = 0
	for _, value in fighter(rig, slot).injury:values() :: any do
		sum += value
	end
	return sum
end

local function flat(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

local function distance(rig: Rig): number
	return flat(stateOf(rig, 1).position - stateOf(rig, 2).position).Magnitude
end

-- A at x -9 facing east, B `gap` studs east of it facing west, on the open floor.
local function duel(gap: number, itemA: number?, itemB: number?): Rig
	return newRig({ at(-9, -8, EAST), at(-9 + gap, -8, WEST) }, itemA, itemB)
end

-- A quick tap (press, release one record later) from record `seq`.
local function tap(p: Pilot, seq: number)
	plan(p, seq, { throw = true })
	plan(p, seq + 1, { primaryUp = true })
end

-- ---------------------------------------------------------------------------------------------------------
-- 1. Feint and release order

T.test("matchup: a feint ends the held cut with no contact, and a fresh tap after it cuts normally", function()
	local rig = duel(4.0, SWORD)
	local a = rig.pilots[1]
	a.pitch = 0.1
	plan(a, 20, { throw = true })
	plan(a, 40, { swingCancel = true })
	local swing = fighter(rig, 1).swing
	T.check(
		untilTrue(rig, 120, function()
			return swing.phase == "Held"
		end),
		"set-up: Held"
	)
	local cancelFrame = rig.frames
	T.check(
		untilTrue(rig, 120, function()
			return swing.phase ~= "Held"
		end),
		"the cancel ends Held"
	)
	local cancelTime = (rig.frames - cancelFrame) / 60
	T.check(
		untilTrue(rig, 120, function()
			return swing.phase == "Idle"
		end),
		"the feint's recovery ends in Idle"
	)
	T.check(#rig.session.hits == 0 and total(rig, 2) == 0 and swing.swings == 0, "a feint hits nobody and counts no swing")
	plan(a, a.seq + 2, { primaryUp = true }) -- the button held through the feint is released
	run(rig, 10)
	tap(a, a.seq + 3)
	run(rig, 90)
	T.check(
		#rig.session.hits == 1 and total(rig, 2) > 0,
		"the tap after the feint lands: " .. tostring(rig.session.hits[1] and rig.session.hits[1].result)
	)
	T.note(string.format("matchup feint: Held until the cancel record took %.2f s", cancelTime))
end)

T.test("matchup: a cancel after the release is ignored: the cut is committed", function()
	local late = duel(4.0, SWORD)
	local a = late.pilots[1]
	a.pitch = 0.1
	tap(a, 20)
	plan(a, 23, { swingCancel = true }) -- inside the Windup, after the release
	run(late, 110)
	T.check(#late.session.hits == 1 and total(late, 2) > 0, "a late cancel does not stop the cut")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 2. Hilt range and crate cover

T.test("matchup: a fighter inside the hilt zone takes nothing; at blade distance the same cut hurts", function()
	local close = duel(1.5, SWORD)
	close.pilots[1].pitch = 0.2
	tap(close.pilots[1], 20)
	run(close, 110)
	local h = close.session.hits[1]
	T.check(h ~= nil and h.result == "hilt" and total(close, 2) == 0, "1.5 studs: hilt, no damage: " .. tostring(h and h.result))
	T.check(fighter(close, 1).swing.phase == "Idle", "the cut is spent and the attacker is free again")
	local far = duel(3.0, SWORD)
	far.pilots[1].pitch = 0.2
	tap(far.pilots[1], 20)
	run(far, 110)
	local g = far.session.hits[1]
	T.check(g ~= nil and g.result ~= "hilt" and total(far, 2) > 0, "3.0 studs: the blade hurts: " .. tostring(g and g.result))
	T.note(
		string.format(
			"matchup hilt: 1.5 studs -> %s, 3.0 studs -> %s, %d damage",
			tostring(h and h.result),
			tostring(g and g.result),
			total(far, 2)
		)
	)
end)

T.test("matchup: the crate stops a low cut before the fighter behind it", function()
	local rig = newRig({ at(0, 4.2, NORTH), at(0, -1.8, SOUTH) }, SWORD)
	rig.pilots[1].pitch = -1.4
	tap(rig.pilots[1], 20)
	run(rig, 110)
	local h = rig.session.hits[1]
	T.check(h ~= nil and h.region == nil and h.target == 0, "the cut ends on the arena: " .. tostring(h and h.part))
	T.check(total(rig, 2) == 0, "nothing reached B")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 3. Limb damage, drops, rematch/reset, reconnect

T.test("matchup: a broken torso disables B, drops the rock, then the server restores B after DisabledResetTime", function()
	local rig = duel(4.0, SWORD, ROCK)
	local a = rig.pilots[1]
	a.pitch = 0.1
	run(rig, 10)
	local victim = fighter(rig, 2)
	T.check(victim.hand.held == ROCK, "set-up: B holds the rock")
	victim.injury = DuelInjury.fromDamage({ 0, 2, 0, 0, 0, 0 })
	tap(a, a.seq + 4)
	T.check(
		untilTrue(rig, 120, function()
			return victim.destroyedAt ~= nil
		end),
		"the clean cut breaks the torso and disables B"
	)
	local downAt = victim.destroyedAt :: number
	run(rig, 6) -- the next records of a body that is down drop what it holds
	T.check(victim.hand.held == 0 and itemOf(rig, ROCK).status ~= "Held", "B's rock dropped: " .. itemOf(rig, ROCK).status)
	local generation = victim.generation
	T.check(
		untilTrue(rig, 60 * (Duel.DisabledResetTime + 2), function()
			return victim.destroyedAt == nil
		end),
		"B is restored"
	)
	local sawCorrection = false
	for _, message in rig.messages do
		if message.to == 2 and message.kind == "correction" then
			sawCorrection = true
		end
	end
	local waited = rig.session.time - downAt
	T.check(
		waited >= Duel.DisabledResetTime - 0.05 and waited < Duel.DisabledResetTime + 0.25,
		string.format("restored after %.2f s", waited)
	)
	T.check(
		total(rig, 2) == 0 and victim.hand.held == 0 and victim.generation > generation and sawCorrection,
		"a clean injury, no item, a new generation and a correction message"
	)
	local position = stateOf(rig, 2).position
	T.check(flat(position - Vector3.new(-5, 0, -8)).Magnitude < 1.0, "B is back at its spawn: " .. tostring(position))
	local rock = itemOf(rig, ROCK)
	rock.position = Vector3.new(position.X + 0.4, rock.position.Y, position.Z)
	rig.pilots[2].ack = victim.generation -- the client answers the rebase, as Prediction does
	run(rig, 4)
	plan(rig.pilots[2], rig.pilots[2].seq + 2, { pickup = ROCK })
	run(rig, 10)
	T.check(
		victim.hand.held == ROCK,
		"the restored B picks the rock up: status "
			.. rock.status
			.. " held "
			.. tostring(victim.hand.held)
			.. " at "
			.. tostring(stateOf(rig, 2).position)
			.. " rock "
			.. tostring(rock.position)
	)
	T.note(string.format("matchup reset: disabled for %.2f s (DisabledResetTime %.1f)", waited, Duel.DisabledResetTime))
end)

T.test("matchup: a fighter who leaves frees the item and a rejoin starts clean; the survivor keeps playing", function()
	local rig = duel(4.0, SWORD, ROCK)
	run(rig, 10)
	T.check(fighter(rig, 2).hand.held == ROCK, "set-up: B holds the rock")
	local old = fighter(rig, 2)
	T.check(rig.session:leave(2) == 2, "slot 2 freed")
	T.check(itemOf(rig, ROCK).status ~= "Held", "the leaver's rock is free again: " .. itemOf(rig, ROCK).status)
	run(rig, 5)
	T.check(rig.session:join(2, "b") == 2, "the same player rejoins slot 2")
	local fresh = fighter(rig, 2)
	T.check(fresh ~= old and fresh.hand.held == 0 and total(rig, 2) == 0, "a fresh fighter: no item, no injury")
	local b = rig.pilots[2]
	b.seq = 0
	b.actions = {}
	run(rig, 20)
	T.check(fresh.nextSeq > 1 and fighter(rig, 1).hand.held == SWORD, "the new fighter is stepping; A still holds the sword")
	rig.session:resync(1)
	run(rig, 5)
	T.check(fighter(rig, 1).hand.held == SWORD, "a resync keeps A's sword")
end)

T.test("matchup: a broken grip arm leaves the sword in the other hand or drops it, never loses it", function()
	local rig = duel(3.0, SWORD)
	run(rig, 10)
	local a = fighter(rig, 1)
	T.check(a.hand.held == SWORD, "set-up: A holds the sword")
	a.injury = DuelInjury.fromDamage({ 0, 0, 0, 3, 0, 0 })
	a.swing:setLimits(a.injury:gripSide() or 1, a.injury:canCommit(), a.injury:canSwing())
	run(rig, 20)
	T.check(a.hand.held == SWORD or itemOf(rig, SWORD).status ~= "Held", "the sword is kept in the left hand or dropped")
	T.note("matchup grip: right arm broken -> held=" .. tostring(a.hand.held) .. " canCommit=" .. tostring(a.injury:canCommit()))
end)

-- ---------------------------------------------------------------------------------------------------------
-- 4. Throwing and rock interruption of a Held cut

local function throwRock(p: Pilot, from: number, charge: number)
	plan(p, from, { powerDown = true })
	plan(p, from + charge, { powerUp = true })
	plan(p, from + charge + 4, { throw = true })
end

local function lastImpactOn(rig: Rig, slot: number, since: number): DuelSession.ImpactLogEvent?
	local found: DuelSession.ImpactLogEvent? = nil
	for index = since + 1, #rig.session.impacts do
		if rig.session.impacts[index].target == slot then
			found = rig.session.impacts[index]
		end
	end
	return found
end

T.test("matchup: a charged rock is faster than a light toss, and the thrower's hands are free afterwards", function()
	local speeds = {}
	for index, charge in { 16, 60 } do
		local rig = newRig({ at(-12, -8, EAST), at(-6, -8, WEST) }, ROCK, nil)
		local a = rig.pilots[1]
		a.pitch = -0.2
		throwRock(a, 8, charge)
		local since = #rig.session.impacts
		run(rig, 200)
		local impact = lastImpactOn(rig, 2, since)
		speeds[index] = if impact then impact.speed else 0
		T.check(rig.session.items.thrown == 1 and fighter(rig, 1).hand.held == 0, "one throw, A is empty-handed")
	end
	T.check(speeds[2] > speeds[1] or speeds[1] == 0, string.format("the full charge arrives faster: %.1f vs %.1f", speeds[2], speeds[1]))
	T.check(speeds[2] >= Cut.MinSpeed, "a full charge reaches the interrupt threshold: " .. speeds[2])
	T.note(
		string.format("matchup throw: light %.1f studs/s, full %.1f studs/s at 6 studs (MinSpeed %d)", speeds[1], speeds[2], Cut.MinSpeed)
	)
end)

T.test("matchup: a full rock breaks a Held cut once, B recovers in Recovery seconds and cuts again", function()
	local rig = newRig({ at(-12, -8, EAST), at(-6, -8, WEST) }, ROCK, SWORD)
	local a, b = rig.pilots[1], rig.pilots[2]
	a.pitch = -0.2
	plan(b, 20, { throw = true })
	throwRock(a, 8, 60)
	local swing = fighter(rig, 2).swing
	T.check(
		untilTrue(rig, 300, function()
			return swing.interrupts > 0
		end),
		"the rock interrupts"
	)
	local at0 = rig.frames
	T.check(
		untilTrue(rig, 120, function()
			return swing.phase == "Idle"
		end),
		"the lowering ends"
	)
	local lowering = (rig.frames - at0) / 60
	T.check(math.abs(lowering - Cut.Recovery) < 0.12, string.format("about %.2f s of lowering (%.2f)", Cut.Recovery, lowering))
	T.check(swing.swings == 0 and fighter(rig, 2).hand.held == SWORD, "no cut counted, the sword stays")
	plan(b, b.seq + 3, { primaryUp = true })
	run(rig, 4)
	tap(b, b.seq + 3)
	run(rig, 60)
	T.check(swing.swings == 1, "B's next press cuts")
	T.note(string.format("matchup interrupt: lowering %.2f s, a normal cut counted after", lowering))
end)

-- ---------------------------------------------------------------------------------------------------------
-- 5. Shove: the swordsman keeps his sword; the shover is locked out for the recovery

T.test("matchup: an empty-handed shove pushes a sword user, who keeps the sword, and the shover is locked for Recovery", function()
	local rig = duel(3.0, nil, SWORD)
	local a, b = rig.pilots[1], rig.pilots[2]
	run(rig, 20)
	plan(a, a.seq + 3, { shove = true })
	plan(b, b.seq + 3, { throw = true })
	run(rig, 6)
	T.check(fighter(rig, 1).shoveResult == 1 and fighter(rig, 2).shoved == 1, "the shove lands on the swordsman")
	T.check(fighter(rig, 2).hand.held == SWORD and fighter(rig, 2).swing.phase == "Held", "his preparation and sword are untouched")
	T.check(fighter(rig, 1).shove.recovery > 0, "A is in its recovery")
	local started = rig.frames
	T.check(
		untilTrue(rig, 60, function()
			return fighter(rig, 1).shove.recovery <= 0
		end),
		"the recovery ends"
	)
	local locked = (rig.frames - started) / 60 + 6 / 60
	T.check(math.abs(locked - Rule.Recovery) < 0.12, string.format("recovery about %.2f s (%.2f)", Rule.Recovery, locked))
end)

-- ---------------------------------------------------------------------------------------------------------
-- Probes for dominant loops. T.notes only; nothing below fails on a number.

T.test("matchup probe bait: a feint draws a shove, then the cut punishes the shover's recovery", function()
	local outcomes = {}
	for _, delayRecords in { 1, 4, 8, 14 } do
		local rig = duel(3.0, SWORD, nil)
		local a, b = rig.pilots[1], rig.pilots[2]
		a.pitch = 0.1
		plan(a, 20, { throw = true })
		plan(a, 36, { swingCancel = true })
		plan(b, 36 + delayRecords, { shove = true }) -- B reacts to the feint
		plan(a, 90, { primaryUp = true })
		tap(a, 100)
		run(rig, 130)
		table.insert(
			outcomes,
			string.format(
				"react+%d: shove %d, A hits %d, B damage %d, A damage %d",
				delayRecords,
				fighter(rig, 2).shoveResult,
				#rig.session.hits,
				total(rig, 2),
				total(rig, 1)
			)
		)
	end
	T.note("matchup bait (feint at record 36, B shoves after; A's punish tap at 100): " .. table.concat(outcomes, " | "))
end)

T.test("matchup probe rush: an empty-handed sprint against a waiting committed cut", function()
	local lines = {}
	for _, releaseAt in { 40, 55, 70 } do
		local rig = newRig({ at(-14, -8, EAST), at(-4, -8, WEST) }, nil, SWORD)
		local a, b = rig.pilots[1], rig.pilots[2]
		a.sprint = true
		a.move = function(seq: number): Vector3
			return if seq >= 20 then EAST else NONE
		end
		plan(b, 20, { throw = true })
		plan(b, releaseAt, { primaryUp = true })
		local shoved = false
		rig.onFrame = function(r: Rig)
			if not shoved and distance(r) < Rule.Reach - 0.4 then
				plan(a, a.seq + 3, { shove = true })
				shoved = true
			end
		end
		local reachedAt: number? = nil
		for _ = 1, 200 do
			frame(rig)
			if reachedAt == nil and distance(rig) < Rule.Reach then
				reachedAt = rig.session.time
			end
		end
		table.insert(
			lines,
			string.format(
				"release@%d: A in shove range at %s s, shove %d, B's cut %s (A damage %d), B damage %d",
				releaseAt,
				if reachedAt then string.format("%.2f", reachedAt) else "never",
				fighter(rig, 1).shoveResult,
				tostring(rig.session.hits[1] and rig.session.hits[1].result),
				total(rig, 1),
				total(rig, 2)
			)
		)
	end
	T.note("matchup rush (A sprints 10 studs at B who prepared at record 20): " .. table.concat(lines, " | "))
end)

local function harass(ax: number, pitch: number, holdFor: number): string
	local rig = newRig({ at(ax, -8, EAST), at(-6, -8, WEST) }, ROCK, SWORD)
	local a, b = rig.pilots[1], rig.pilots[2]
	a.pitch = pitch
	a.recover = true
	local swing = fighter(rig, 2).swing
	local rock = itemOf(rig, ROCK)
	local state = "have" -- have | charging | thrown
	local chargeStart = 0
	local throwTimes: { number } = {}
	local interruptTimes: { number } = {}
	local lastInterrupts = 0
	local pressedAt = -1
	local commits = 0
	local lastSwings = 0
	rig.onFrame = function(r: Rig)
		local t = r.session.time
		local fa = fighter(r, 1)
		local toB = flat(stateOf(r, 2).position - stateOf(r, 1).position)
		if toB.Magnitude > 0.1 then
			a.aim = toB.Unit
		end
		if fa.hand.held == ROCK and state == "have" then
			plan(a, a.seq + 2, { powerDown = true })
			chargeStart = t
			state = "charging"
			a.move = nil
		elseif state == "charging" and t - chargeStart >= 0.45 then
			plan(a, a.seq + 2, { powerUp = true })
			plan(a, a.seq + 6, { throw = true })
			table.insert(throwTimes, t + 0.1)
			state = "thrown"
		elseif state == "thrown" and fa.hand.held == 0 and rock.status == "Grounded" then
			local to = flat(rock.position - stateOf(r, 1).position)
			if to.Magnitude > 1.5 then
				a.move = function(_: number): Vector3
					return to.Unit
				end
			else
				a.move = nil
				plan(a, a.seq + 2, { pickup = ROCK })
				state = "have"
			end
		end
		-- B: press, hold 0.5 s of preparation, then commit (release); repeat.
		if swing.phase == "Idle" and t - pressedAt > 0.2 then
			plan(b, b.seq + 2, { throw = true })
			pressedAt = t
		elseif swing.phase == "Held" and t - pressedAt > holdFor then
			plan(b, b.seq + 2, { primaryUp = true })
		end
		if swing.interrupts > lastInterrupts then
			lastInterrupts = swing.interrupts
			table.insert(interruptTimes, t)
		end
		if swing.swings > lastSwings then
			lastSwings = swing.swings
			commits += 1
		end
	end
	run(rig, 60 * 14)
	local hits = 0
	for _, impact in rig.session.impacts do
		if impact.target == 2 then
			hits += 1
		end
	end
	local cycle = if #throwTimes >= 2 then (throwTimes[#throwTimes] - throwTimes[1]) / (#throwTimes - 1) else 0
	local onA = 0
	for _, hit in rig.session.hits do
		if hit.target == 1 then
			onA += 1
		end
	end
	T.check(
		#interruptTimes <= 1 + math.floor(rig.session.time / Cut.Immunity),
		"interruptions never beat the immunity: " .. #interruptTimes
	)
	return string.format(
		"A at %.0f studs, pitch %.2f, B holds %s: %d throws (cycle %.2f s), %d rock impacts on B, %d interruptions, B committed %d cuts, %d of them hit A",
		-6 - ax,
		pitch,
		if holdFor > 100 then "until broken" else string.format("%.1f s", holdFor),
		#throwTimes,
		cycle,
		hits,
		#interruptTimes,
		commits,
		onA
	)
end

T.test("matchup probe harass: a rock thrower against a swordsman who re-prepares and commits", function()
	local lines = {}
	for _, setup in { { -14, -0.2, 0.5 }, { -14, -0.2, 1000 }, { -16, -0.2, 1000 }, { -12, -0.2, 1000 } } do
		table.insert(lines, harass(setup[1], setup[2], setup[3]))
	end
	T.note(
		string.format(
			"matchup harass 14 s each (Immunity %.1f s, Interrupt.Recovery %.2f s; B re-presses after every break): %s",
			Cut.Immunity,
			Cut.Recovery,
			table.concat(lines, " | ")
		)
	)
end)

T.test("matchup probe shove-lock: repeated shoves at the cooldown against a target who tries to act", function()
	local rig = duel(2.8, nil, SWORD)
	local a, b = rig.pilots[1], rig.pilots[2]
	local lastShove = -10
	local peakTilt = 0
	local offBalance = 0
	local firstFall: number? = nil
	local lastPress = -10
	rig.onFrame = function(r: Rig)
		local t = r.session.time
		local toB = flat(stateOf(r, 2).position - stateOf(r, 1).position)
		if toB.Magnitude > 0.1 then
			a.aim = toB.Unit
		end
		a.move = function(_: number): Vector3
			return if toB.Magnitude > 2.4 then toB.Unit else NONE
		end
		if t - lastShove >= Rule.Cooldown + 0.02 and t > 0.5 then
			plan(a, a.seq + 2, { shove = true })
			lastShove = t
		end
		b.move = function(_: number): Vector3
			return SOUTH
		end
		if t - lastPress >= 0.6 and fighter(r, 2).swing.phase == "Idle" then
			plan(b, b.seq + 2, { throw = true })
			plan(b, b.seq + 3, { primaryUp = true })
			lastPress = t
		end
	end
	for _ = 1, 60 * 10 do
		frame(rig)
		local s = stateOf(rig, 2)
		peakTilt = math.max(peakTilt, s.tilt.Magnitude)
		if s.mode ~= "Upright" then
			offBalance += 1
			if firstFall == nil then
				firstFall = rig.session.time
			end
		end
	end
	local landed = fighter(rig, 2).shoved
	local cuts = fighter(rig, 2).swing.swings
	T.check(landed >= 1, "shoves landed")
	rig.onFrame = nil
	a.move = nil
	b.move = nil
	b.recover = true
	T.check(
		untilTrue(rig, 300, function()
			return stateOf(rig, 2).mode == "Upright"
		end),
		"B is upright again once the shoves stop"
	)
	T.note(
		string.format(
			"matchup shove-lock 10 s: %d shoves landed on B; B peak tilt %.2f rad, off-balance %.2f s of 10 (first at %s s), B cuts started %d",
			landed,
			peakTilt,
			offBalance / 60,
			if firstFall then string.format("%.1f", firstFall) else "never",
			cuts
		)
	)
end)

T.test("matchup probe scavenge: a fall drops the rock; the race between the faller and the opponent", function()
	local lines = {}
	for _, gap in { 3.0, 5.0 } do
		local rig = duel(gap, nil, ROCK)
		local a, b = rig.pilots[1], rig.pilots[2]
		b.recover = true
		run(rig, 20)
		fighter(rig, 2).controller:shove(EAST, 12, 0)
		local fellAt: number? = nil
		local rockFreeAt: number? = nil
		local standAt: number? = nil
		local takenBy = 0
		local takenAt: number? = nil
		local rock = itemOf(rig, ROCK)
		rig.onFrame = function(r: Rig)
			local t = r.session.time
			local mode = stateOf(r, 2).mode
			if fellAt == nil and (mode == "Fallen" or mode == "GettingUp") then
				fellAt = t
			end
			if rockFreeAt == nil and rock.status ~= "Held" then
				rockFreeAt = t
			end
			if fellAt and standAt == nil and mode == "Upright" then
				standAt = t
			end
			if takenBy == 0 and rock.status == "Held" and rockFreeAt then
				takenBy = if fighter(r, 1).hand.held == ROCK then 1 elseif fighter(r, 2).hand.held == ROCK then 2 else 0
				takenAt = t
			end
			if rockFreeAt and takenBy == 0 then
				local to = flat(rock.position - stateOf(r, 1).position)
				if to.Magnitude > 1.5 then
					a.move = function(_: number): Vector3
						return to.Unit
					end
				else
					a.move = nil
				end
				plan(a, a.seq + 2, { pickup = ROCK })
				if mode == "Upright" then
					plan(b, b.seq + 2, { pickup = ROCK })
				end
			end
		end
		run(rig, 60 * 6)
		table.insert(
			lines,
			string.format(
				"gap %.0f: fell %s, rock free %s, B upright %s, rock taken by %s at %s",
				gap,
				if fellAt then string.format("%.2f", fellAt) else "never",
				if rockFreeAt then string.format("%.2f", rockFreeAt) else "never",
				if standAt then string.format("%.2f", standAt) else "never",
				if takenBy == 0 then "nobody" else "fighter " .. takenBy,
				if takenAt then string.format("%.2f", takenAt) else "-"
			)
		)
	end
	T.note("matchup scavenge: " .. table.concat(lines, " | "))
end)

T.test("matchup probe counter: the swordsman's tap inside the shover's recovery window", function()
	local lines = {}
	for _, gap in { 2.6, 3.0 } do
		for _, afterShove in { 0, 6, 14, 26 } do
			local rig = duel(gap, nil, SWORD)
			local a, b = rig.pilots[1], rig.pilots[2]
			b.pitch = 0.1
			run(rig, 20)
			local shoveSeq = a.seq + 4
			plan(a, shoveSeq, { shove = true })
			tap(b, shoveSeq + afterShove)
			run(rig, 80)
			table.insert(
				lines,
				string.format(
					"gap %.1f tap+%d records: shove %d, B's cut %s, A damage %d",
					gap,
					afterShove,
					fighter(rig, 1).shoveResult,
					tostring(rig.session.hits[1] and rig.session.hits[1].result),
					total(rig, 1)
				)
			)
		end
	end
	T.note(
		string.format(
			"matchup counter (shove recovery %.2f s = %d records): %s",
			Rule.Recovery,
			math.ceil(Rule.Recovery * 120),
			table.concat(lines, " | ")
		)
	)
end)
