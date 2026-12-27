--!strict
-- Pass 4 Phase 7: ONE repeatable bait-and-counter scenario drives the commitment tuning (Tuning.Swing.*.Recovery).
--
-- Two fighters, both with a sword, on the real DuelSession (one record per fighter per server step). A stands at
-- SPACING 6.8 studs from B, just outside the blade's reach (a cut from 6.5 still touches B, from 6.7 it does not, for
-- the quick and the committed cut alike): A cuts and MISSES. B reacts REACTION = 0.25 s after the miss and steps in
-- (it walks forward from the reaction, the smallest walk-in that brings its own quick cut to A), then taps a quick cut
-- (press and release in consecutive records). MARGIN = (the time A can act again: its swing back to Idle) minus (the
-- time of B's first contact on A). A positive margin means B's cut lands while A is still recovering: the miss was
-- punished. Targets: a committed miss is punishable (margin >= PUNISH) and a quick miss is not (margin < 0).

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local DuelNet = require(Shared.DuelNet)
local DuelSession = require(Shared.DuelSession)
local Pickups = require(Shared.Pickups)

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

local SPACING = 6.8 -- studs between the fighters' origins: just beyond the blade's reach (about 6.6)
local REACTION = 0.25 -- seconds from the trigger to B's first input
local PUNISH = 0.08 -- the least margin that makes a committed miss punishable
local BEFORE_COMMITTED_RECOVERY = 0.42 -- the Phase 6 value this scenario was tuned from

local function swordRig(d: number): Rig
	local rig = newRig({ at(-6.5, -3.5, NORTH), at(-6.5, -3.5 - d, SOUTH) }, 2)
	fighter(rig, 1).hand.held = SWORD
	return rig
end

-- One record per fighter per server step (the smoothest delivery: the timing is read to the record).
local function stepRecord(rig: Rig)
	for _, p in rig.pilots do
		sendRecords(rig, p, 1)
	end
	rig.session:step(STEP)
	rig.session:drain()
end

type Timeline = { release: number, active: number, recovery: number, idle: number }
type Outcome = { reaction: number, walk: number, contact: number, idle: number, margin: number }

-- A cuts: a tap at record 20, or a hold released at record 75 (past the 0.40 s draw: it goes at once).
local function cutA(rig: Rig, kind: string)
	local a = rig.pilots[1]
	a.pitch = 0.2
	rig.pilots[2].pitch = 0.2
	if kind == "Quick" then
		tap(a, 20)
	else
		hold(a, 20, 55)
	end
end

-- A alone (B stands still): the records at which its cut changes phase.
local function timelineOf(kind: string): Timeline
	local rig = swordRig(SPACING)
	cutA(rig, kind)
	local out: Timeline = { release = 0, active = 0, recovery = 0, idle = 0 }
	local swing = fighter(rig, 1).swing
	for n = 1, 400 do
		stepRecord(rig)
		if (swing.phase == "Windup" or swing.phase == "Active") and out.release == 0 then
			out.release = n
		end
		if swing.phase == "Active" and out.active == 0 then
			out.active = n
		end
		if swing.phase == "Recovery" and out.recovery == 0 then
			out.recovery = n
		end
		if swing.phase == "Idle" and out.recovery ~= 0 and out.idle == 0 then
			out.idle = n
		end
	end
	T.check(#rig.session.hits == 0, kind .. ": A's cut misses at the scenario spacing: " .. describe(rig.session.hits[1]))
	return out
end

-- B reacts `reaction` seconds after `trigger` (a record of A's timeline): the shortest walk-in that lands its tap.
local function counter(kind: string, line: Timeline, trigger: number, reaction: number): Outcome?
	local start = trigger + math.round(reaction / STEP)
	for walk = 0, 60 do
		local rig = swordRig(SPACING)
		cutA(rig, kind)
		local b = rig.pilots[2]
		b.move = function(seq: number): Vector3
			return if seq >= start and seq < start + walk then SOUTH else NONE
		end
		tap(b, start)
		for _ = 1, line.idle + 120 do
			stepRecord(rig)
		end
		local hit = cutsOf(rig, 2)[1]
		if hit then
			T.check(#cutsOf(rig, 2) == 1 and #cutsOf(rig, 1) == 0, kind .. ": one counter hit, A's cut stayed a miss")
			local idle = line.idle * STEP
			return { reaction = reaction, walk = walk, contact = hit.time, idle = idle, margin = idle - hit.time }
		end
	end
	return nil
end

local function row(label: string, o: Outcome?): string
	if o == nil then
		return label .. ": no counter lands"
	end
	return string.format(
		"%-34s walk-in %2d records, B contact t=%.4f, A idle t=%.4f, margin %+.4f s",
		label,
		o.walk,
		o.contact,
		o.idle,
		o.margin
	)
end

-- Run the scenario for both cuts at the current tuning.
local function measure(): { [string]: { Outcome? } }
	local out: { [string]: { Outcome? } } = {}
	for _, kind in { "Quick", "Committed" } do
		local line = timelineOf(kind)
		-- 1: B reacts to the cut's end of Active (the miss is plain); 2: to the release (the cut was committed to).
		out[kind] = {
			counter(kind, line, line.recovery, REACTION),
			counter(kind, line, line.release, REACTION),
			counter(kind, line, line.recovery, REACTION + 0.05),
		}
	end
	return out
end

T.test("baitcounter: a missed committed cut is punishable on reaction, a missed quick cut is not", function()
	local tuning = Tuning.Swing.Committed
	local tuned = tuning.Recovery
	-- Before (the Phase 6 recovery), for the record: the same scenario with the old value, then restored.
	tuning.Recovery = BEFORE_COMMITTED_RECOVERY
	local okBefore, before = pcall(measure)
	tuning.Recovery = tuned
	T.check(okBefore, "baseline measure ran")
	local after = measure()
	local labels = { "reacts 0.25 s after Active ends", "reacts 0.25 s after the release", "reacts 0.30 s after Active ends" }
	for _, kind in { "Quick", "Committed" } do
		for i, label in labels do
			if okBefore then
				T.note("baitcounter BEFORE (recovery 0.42) " .. kind .. " " .. row(label, (before :: any)[kind][i]))
			end
			T.note("baitcounter AFTER  (recovery " .. tuned .. ") " .. kind .. " " .. row(label, after[kind][i]))
		end
	end
	local committed, quick = after.Committed[1], after.Quick[1]
	T.check(committed ~= nil and quick ~= nil, "B's counter lands in both runs")
	T.check(
		(committed :: Outcome).margin >= PUNISH - 1e-9,
		string.format("committed miss margin %+.4f >= +%.2f", (committed :: Outcome).margin, PUNISH)
	)
	T.check((quick :: Outcome).margin < 0, string.format("quick miss margin %+.4f < 0", (quick :: Outcome).margin))
	if okBefore then
		local old = (before :: any).Committed[1] :: Outcome
		T.check(old.margin < PUNISH, string.format("the old committed recovery was not enough: %+.4f", old.margin))
	end
	-- Closing in on the release also punishes a committed miss and the margin is the larger one.
	local early = after.Committed[2]
	T.check(early ~= nil and (early :: Outcome).margin > (committed :: Outcome).margin, "reacting to the release leaves B more time")
end)

T.test("baitcounter: the cut's own windows are unchanged; only the committed recovery grew", function()
	local q, c = timelineOf("Quick"), timelineOf("Committed")
	local function span(a: number, b: number): number
		return (b - a) * STEP
	end
	T.check(
		math.abs(span(q.active, q.recovery) - Tuning.Swing.Quick.Active) < 2 * STEP,
		"quick active window: " .. span(q.active, q.recovery)
	)
	T.check(math.abs(span(q.recovery, q.idle) - Tuning.Swing.Quick.Recovery) < 2 * STEP, "quick recovery: " .. span(q.recovery, q.idle))
	T.check(
		math.abs(span(c.active, c.recovery) - Tuning.Swing.Committed.Active) < 2 * STEP,
		"committed active window: " .. span(c.active, c.recovery)
	)
	T.check(
		math.abs(span(c.recovery, c.idle) - Tuning.Swing.Committed.Recovery) < 2 * STEP,
		"committed recovery: " .. span(c.recovery, c.idle)
	)
	T.check(Tuning.Swing.Committed.Recovery > Tuning.Swing.Quick.Recovery * 2, "the committed recovery is well over the quick one")
end)
