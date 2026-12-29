--!strict
-- Pass 4: a shove reads the target's sword recovery from the cut's authoritative verdict, however late that verdict is.
-- A (slot 1) holds the sword and cuts; B (slot 2), crowded in front of it, shoves. B's late records defer A's verdicts
-- (and B's own shove): the same records must give the same shove result and kick under every delivery.
local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local DuelNet = require(Shared.DuelNet)
local DuelSession = require(Shared.DuelSession)
local DuelInjury = require(Shared.DuelInjury)
local Pickups = require(Shared.Pickups)

local Rule = Tuning.Shove
local FRAME = 1 / 60
local RATE = Tuning.Simulation.StepRate
local NORTH, SOUTH = Vector3.new(0, 0, -1), Vector3.new(0, 0, 1)
local world = World.fromLayout(Tuning.Arena.Boxes)
local SWORD = 1
local IDLE, BONUS = Rule.Base, Rule.Base * (1 + Rule.RecoveryGain)
local CONTACT = 93 -- the record of A's committed hilt contact in the repro

local HOLD: DuelNet.HandReport = DuelNet.quantizeHand({
	item = Vector3.new(1.2, 4.2, -1.0),
	right = Vector3.new(1, 0, 0),
	up = Vector3.new(0, 1, 0),
	view = Vector3.new(3, 6.3, 14),
}) :: DuelNet.HandReport

-- How many records a pilot has sent by the end of update `f` (never more than the 2 per update it has made).
type Delivery = (f: number) -> number
type Pilot = { id: number, seq: number, aim: Vector3, actions: { [number]: DuelNet.Actions } }
type Rig = { session: DuelSession.Session, pilots: { Pilot }, frames: number }

local function onTime(f: number): number
	return 2 * f
end

-- Nothing in updates from..to - 1, everything owed in update `to`.
local function late(from: number, to: number): Delivery
	return function(f)
		return if f >= from and f < to then 2 * (from - 1) else 2 * f
	end
end

-- Nothing in updates from..to - 1, then the backlog in pieces of `piece` records per update.
local function split(from: number, to: number, piece: number): Delivery
	return function(f)
		if f < from then
			return 2 * f
		elseif f < to then
			return 2 * (from - 1)
		end
		return math.min(2 * f, 2 * (from - 1) + piece * (f - to + 1))
	end
end

-- From update 6 (the timelines are anchored by the first packets): alternate updates carry four records and none.
local function bunched(f: number): number
	return if f < 6 then 2 * f else 4 * (f // 2)
end

local function fighter(rig: Rig, slot: number): DuelSession.Fighter
	return rig.session.slots[slot] :: DuelSession.Fighter
end

local function newRig(gap: number): Rig
	local session = DuelSession.new(world, {
		{ position = Vector3.new(-6.5, 0, -3.5), facing = NORTH },
		{ position = Vector3.new(-6.5, 0, -3.5 - gap), facing = SOUTH },
	})
	session:join(1, "a")
	session:join(2, "b")
	session:drain()
	local sword = session.items:itemAt(SWORD) :: Pickups.Item
	sword.position = Vector3.new(-6.1, sword.position.Y, -3.5)
	local pilots: { Pilot } = {}
	for id, aim in { NORTH, SOUTH } do
		pilots[id] = { id = id, seq = 0, aim = aim, actions = {} }
	end
	pilots[1].actions[1] = { pickup = SWORD }
	return { session = session, pilots = pilots, frames = 0 }
end

local function send(rig: Rig, p: Pilot, upTo: number)
	while p.seq < upTo do
		local n = math.min(upTo - p.seq, Tuning.Duel.MaxBatch)
		local ticks = {}
		local throws: { DuelNet.ThrowSample } = {}
		for i = 1, n do
			local tick = DuelNet.quantize(Vector3.new(0, 0, 0), false, p.aim, 0.2, false, p.actions[p.seq + i])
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
		rig.session:receive(p.id, DuelNet.decodeInput(DuelNet.encodeInput(packet)) :: DuelNet.InputPacket)
		p.seq += n
	end
end

type Case = {
	cut: ("quick" | "committed")?, -- A's cut (default committed)
	press: number?, -- the record of the sword press
	release: number?, -- records from the press to the release
	cancel: number?, -- records from the press to a feint
	interrupt: number?, -- update before which a rock interrupt breaks A's draw
	gap: number?, -- studs between the two
	shove: number, -- B's shove record
	aim: Vector3?, -- A's aim
	a: Delivery?,
	b: Delivery?,
	deadline: number?, -- contactDeadline
	doomed: boolean?, -- B's torso is one hit from destroyed
	rebase: number?, -- update before which A is resynced
}

type Outcome = {
	result: number,
	kick: number,
	hit: DuelSession.HitEvent?,
	published: number?, -- the update the shove was judged in
	rig: Rig,
}

local PRESS = 20

local function run(case: Case): Outcome
	local rig = newRig(case.gap or 1.5)
	if case.deadline then
		rig.session.contactDeadline = case.deadline
	end
	if case.doomed then
		local b = fighter(rig, 2)
		b.injury = DuelInjury.fromDamage({ 0, 2.9, 0, 0, 0, 0 })
	end
	local press = case.press or PRESS
	local a, b = rig.pilots[1], rig.pilots[2]
	a.aim = case.aim or NORTH
	a.actions[press] = { throw = true }
	if case.cancel then
		a.actions[press + case.cancel] = { swingCancel = true }
	else
		a.actions[press + (case.release or if case.cut == "quick" then 2 else 55)] = { primaryUp = true }
	end
	b.actions[case.shove] = { shove = true }
	local out: Outcome = { result = 0, kick = 0, hit = nil, published = nil, rig = rig }
	for f = 1, math.ceil(case.shove / 2) + 60 do
		rig.frames = f
		if case.interrupt == f then
			assert(fighter(rig, 1).swing:interrupt(), "set-up: interrupted")
		end
		if case.rebase == f then
			assert(rig.session:resync(1), "set-up: resynced")
		end
		send(rig, a, (case.a or onTime)(f))
		send(rig, b, (case.b or onTime)(f))
		rig.session:step(FRAME)
		rig.session:drain()
		if out.published == nil and fighter(rig, 2).shoveResult ~= 0 then
			out.published = f
			out.result = fighter(rig, 2).shoveResult
			local note: any = fighter(rig, 1).controller:getState().disruption
			if note ~= nil and note.kind == "shove" then
				out.kick = tonumber(string.match(note.detail, "kick ([%d%.]+)")) or 0
			end
		end
	end
	out.hit = rig.session.hits[1]
	assert(rig.session.timelineBreaks == 0, "timeline break")
	return out
end

-- The deliveries every case is compared under; `at` is the update around which the lateness falls.
local function deliveries(at: number): { { name: string, a: Delivery?, b: Delivery? } }
	return {
		{ name = "on time" },
		{ name = "target late", b = late(at - 3, at + 4) },
		{ name = "target very late", b = late(at - 5, at + 4) },
		{ name = "target split", b = split(at - 3, at + 3, 3) },
		{ name = "target bunched", b = bunched },
		{ name = "cutter late", a = late(at - 3, at + 4) },
	}
end

-- One shove under every delivery: all must give `want` (nil: whatever on time gives). Returns the on-time outcome.
local function same(label: string, case: Case, want: number?): Outcome
	local first: Outcome? = nil
	for _, d in deliveries(math.ceil(case.shove / 2)) do
		local c = table.clone(case)
		c.a, c.b = d.a, d.b
		local got = run(c)
		if first == nil then
			first = got
		end
		local base = first :: Outcome
		T.check(
			got.result == base.result and math.abs(got.kick - base.kick) < 1e-6,
			string.format("%s, %s: result %d kick %.2f, on time %d %.2f", label, d.name, got.result, got.kick, base.result, base.kick)
		)
	end
	local base = first :: Outcome
	if want then
		T.near(base.kick, want, 0.006, label .. ": kick")
	end
	return base
end

T.test("shove recovery: the deferred hilt cut's recovery counts exactly as an immediate one", function()
	local case: Case = { shove = CONTACT + 1 }
	local now = run(case)
	local delayed = run({ shove = CONTACT + 1, b = late(44, 51) })
	local hit, other = now.hit, delayed.hit
	assert(hit and hit.result == "hilt" and hit.cut == "Committed", "set-up: a committed hilt hit")
	assert(hit.seq == CONTACT and hit.verdict == "immediate", "set-up: immediate on record " .. hit.seq)
	assert(other and other.seq == CONTACT and other.verdict == "deferred", "set-up: deferred on the same record")
	assert(now.result == 1 and delayed.result == 1, "set-up: both shoves land")
	T.note(
		string.format("hilt on record %d, shove on %d: on time kick %.2f, delayed kick %.2f", CONTACT, CONTACT + 1, now.kick, delayed.kick)
	)
	same("repro", case, BONUS)
end)

-- The records of a committed and a quick recovery: a contact on record c, or none (the blade returns by itself).
local function steps(kind: string): number
	return math.ceil((Tuning.Swing :: any)[kind].Recovery * RATE - 1e-6)
end

T.test("shove recovery: the records where a stopped cut's recovery begins and ends", function()
	for _, kind in { "committed", "quick" } do
		local probe = run({ cut = kind :: any, shove = 200 })
		local hit = assert(probe.hit, "set-up: a contact")
		assert(hit.result == "hilt", "set-up: hilt")
		local c, n = hit.seq, steps(if kind == "quick" then "Quick" else "Committed")
		-- A shove on the contact's record is judged before the sweeps of that tick.
		for _, case in { { c - 1, IDLE }, { c, IDLE }, { c + 1, BONUS }, { c + n - 1, BONUS }, { c + n, IDLE }, { c + n + 1, IDLE } } do
			local shove, want = case[1], case[2]
			local got = same(string.format("%s contact %d, shove %d", kind, c, shove), { cut = kind :: any, shove = shove }, want)
			T.check(got.result == 1, "the shove lands")
		end
		T.note(string.format("%s: contact on record %d, bonus on shove records %d..%d", kind, c, c + 1, c + n - 1))
	end
end)

T.test("shove recovery: the records where a missed cut's recovery begins and ends", function()
	-- A aims away from B, so no verdict ever settles the swing: its own records alone time the recovery.
	for _, kind in { "committed", "quick" } do
		-- The first and last record in Recovery, read from an on-time run.
		local first, last = 0, 0
		local rig = newRig(1.5)
		local a = rig.pilots[1]
		a.aim = SOUTH
		a.actions[PRESS] = { throw = true }
		a.actions[PRESS + (if kind == "quick" then 2 else 55)] = { primaryUp = true }
		for seq = 1, 200 do
			send(rig, a, seq)
			send(rig, rig.pilots[2], seq)
			rig.session:step(1 / RATE)
			local swing = fighter(rig, 1).swing
			if swing.phase == "Recovery" and swing.locked then
				first = if first == 0 then fighter(rig, 1).nextSeq - 1 else first
				last = fighter(rig, 1).nextSeq - 1
			end
		end
		assert(#rig.session.hits == 0 and first > 0, "set-up: a miss")
		-- The blade turns into Recovery after that record's snapshot, so a shove reads it from the next record on.
		for _, case in { { first, IDLE }, { first + 1, BONUS }, { last, BONUS }, { last + 1, IDLE } } do
			local got = same(kind .. " miss, shove " .. case[1], { cut = kind :: any, aim = SOUTH, shove = case[1] }, case[2])
			T.check(got.result == 1 and got.hit == nil, "the shove lands on a miss")
		end
		T.note(string.format("%s miss: bonus on shove records %d..%d", kind, first + 1, last))
	end
end)

T.test("shove recovery: a feint and a rock interrupt get no bonus, however late", function()
	for _, case in { { "feint", { cancel = 20, shove = 45 } }, { "interrupt", { interrupt = 20, shove = 45 } } } do
		local label, spec = case[1] :: string, case[2] :: any
		for _, shove in { 42, 45, 55 } do
			local c: Case = table.clone(spec)
			c.shove = shove
			local got = run(c)
			local swing = fighter(got.rig, 1).swing
			assert(swing.quick + swing.committed == 0, "set-up: no cut")
			local d = same(label .. " shove " .. shove, c, IDLE)
			T.check(d.result == 1, label .. ": the shove lands")
		end
	end
end)

T.test("shove recovery: a verdict forced by the deadline still gives the bonus", function()
	-- B is silent past a short deadline: A's verdicts are forced on B's newest snapshot, then B's records arrive.
	for _, d in { late(44, 52), split(44, 52, 3) } do
		local got = run({ shove = CONTACT + 1, b = d, deadline = 0.05 })
		local hit = assert(got.hit, "set-up: a contact")
		assert(hit.verdict == "deadline", "set-up: forced, not " .. hit.verdict)
		T.check(got.result == 1, "the shove lands")
		T.near(got.kick, BONUS, 0.006, "forced contact on record " .. hit.seq)
	end
	-- A silent B's shove that was stepped before it went silent is judged by the deadline after A's forced verdicts.
	local got = run({ shove = CONTACT + 1, b = late(48, 200), deadline = 0.05 })
	T.check(got.result == 1 and got.published ~= nil and got.published < 70, "published although B is silent")
	T.near(got.kick, BONUS, 0.006, "silent target")
end)

T.test("shove recovery: a cut that destroys the shover keeps the shoves of its tick and earlier, under any delivery", function()
	local probe = run({ shove = 200, gap = 3.0, doomed = true })
	local hit = assert(probe.hit, "set-up: a contact")
	assert(hit.damage and hit.damage.down, "set-up: the blade destroys B: " .. tostring(hit.result))
	local c = hit.seq
	for _, shove in { c - 1, c, c + 1 } do
		local got = same("destroying contact " .. c .. ", shove " .. shove, { shove = shove, gap = 3.0, doomed = true })
		T.check(got.result == (if shove <= c then 1 else 4), "shove " .. shove .. " result " .. got.result)
		if shove <= c then
			T.near(got.kick, IDLE, 0.006, "not yet recovering")
		end
	end
end)

T.test("shove recovery: after a resync of the cutter the late shove reads the recovery that continues", function()
	for _, d in { onTime, late(44, 51) } do
		-- A is resynced once the contact's update has passed; B's shove is for a later tick.
		local got = run({ shove = CONTACT + 11, b = d, rebase = 49 })
		T.check(got.result == 1, "the shove lands")
		T.note(string.format("resync in update 49: kick %.2f", got.kick))
	end
end)
