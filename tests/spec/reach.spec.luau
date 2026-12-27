--!strict
-- Pass 4 Phase 8: sword reach, hilt contact and cover. Real DuelSession, one record per fighter per server step.
-- A (slot 1) cuts; B (slot 2) stands still facing A. Setups: crowded = B at z -5.0, 1.5 studs ahead (contact at the grip end of the
-- blade; the blade now reaches about a stud farther, so the old 2.5 studs is a blade contact), normal reach = B 4.0 studs ahead (head or torso, along 2.4 to 3.4), cover = A(0,4.2) B(0,-1.8) aimed -1.4 rad (the crate
-- stops the cut; aimed -1.0 it clears the crate and meets B's leg).
local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local DuelNet = require(Shared.DuelNet)
local DuelSession = require(Shared.DuelSession)
local Pickups = require(Shared.Pickups)
local Strike = require(Shared.Strike)
local DuelInjury = require(Shared.DuelInjury)
local SwingCue = require(Shared.SwingCue)

local FRAME = 1 / 60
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

type Cut = { rig: Rig, hit: DuelSession.HitEvent?, along: number?, idleAt: number?, locked: boolean, sawRecovery: boolean }

-- One cut by A from (ax, az) at B (bx, bz), pitch `pitch`. `lateB` > 0: B sends nothing for that many steps, then all at
-- once (the contact is judged late: the "deferred" verdict). Records A's recovery length in steps.
local function cutOnce(
	ax: number,
	az: number,
	bx: number,
	bz: number,
	kind: string,
	pitch: number,
	lateB: number?,
	drift: number?,
	pauseAt: number?,
	left: boolean?
): Cut
	local rig = newRig({ at(ax, az, NORTH), at(bx, bz, SOUTH) }, 1)
	if left then
		-- A's right arm is broken before it picks the sword up: the grip is the left hand's (quick cuts only).
		local fa = fighter(rig, 1)
		fa.injury = DuelInjury.fromDamage({ 0, 0, 0, 3, 0, 0 })
		fa.swing:setLimits(fa.injury:gripSide() or 1, fa.injury:canCommit(), fa.injury:canSwing())
	end
	local a, b = rig.pilots[1], rig.pilots[2]
	a.pitch, b.pitch = pitch, pitch
	if kind == "Quick" then
		tap(a, 20)
	else
		hold(a, 20, 55)
	end
	if drift then
		-- B drifts sideways (a moving defender: its pose at the contact time depends on its newest records).
		b.move = function(seq: number): Vector3
			return if seq >= 5 then Vector3.new(drift, 0, 0) else NONE
		end
	end
	local swing = fighter(rig, 1).swing
	local out: Cut = { rig = rig, hit = nil, along = nil, idleAt = nil, locked = true, sawRecovery = false }
	local late = lateB or 0
	local function watch()
		if out.idleAt == nil and #rig.session.hits > 0 and swing.phase == "Idle" then
			out.idleAt = rig.session.time
		end
		if swing.phase == "Recovery" then
			out.sawRecovery = true
			out.locked = out.locked and swing.locked
		end
	end
	-- Frames of 1/60 s, two records per fighter per frame (as the duelcombat burst specs). With `late` > 0 B sends nothing
	-- from frame PAUSE_AT for `late` frames, then everything held back in one batch: the contact is judged late (the
	-- "deferred" verdict).
	local PAUSE_AT = pauseAt or 14
	for f = 1, 150 do
		for _, p in rig.pilots do
			if late > 0 and p == b and f >= PAUSE_AT and f < PAUSE_AT + late then
				continue
			end
			if late > 0 and p == b and f == PAUSE_AT + late then
				sendRecords(rig, p, 2 * (late + 1))
			else
				sendRecords(rig, p, 2)
			end
		end
		rig.session:step(FRAME)
		rig.session:drain()
		watch()
	end
	out.hit = rig.session.hits[1]
	local contact: any = swing.hit
	out.along = if contact then contact.along else nil
	return out
end

local function damageOfB(cut: Cut): number
	local total = 0
	for _, value in fighter(cut.rig, 2).injury:values() :: any do
		total += value
	end
	return total
end

local function recoveryOf(kind: string): number
	return (Tuning.Swing :: any)[kind].Recovery
end

-- The cut ends in a locked Recovery and the attacker is free `Recovery` seconds after the contact (the baseline's
-- Idle times: quick 0.333 -> 0.558, committed 0.750 -> 1.275 for a crate stop; a cut's recovery length is unchanged).
local function checkRecovery(label: string, cut: Cut, kind: string)
	T.check(cut.sawRecovery and cut.locked, label .. ": the cut ends in a locked Recovery")
	local hit = cut.hit
	T.check(hit ~= nil and cut.idleAt ~= nil, label .. ": the attacker becomes free again")
	if hit ~= nil and cut.idleAt ~= nil then
		local gap = (cut.idleAt :: number) - hit.time
		T.check(
			math.abs(gap - recoveryOf(kind)) <= 0.03,
			string.format("%s: free %.3f s after the contact vs Recovery %.3f s", label, gap, recoveryOf(kind))
		)
	end
end

T.test("reach: the near-grip boundary is on both sides of Tuning.Strike.HiltReach", function()
	local reach = (Tuning.Strike :: any).HiltReach
	T.check(reach > 0.55 and reach < 3, "HiltReach lies inside the blade: " .. tostring(reach))
	T.check(Strike.zone(0.55) == "hilt" and Strike.zone(reach - 0.01) == "hilt", "just below the threshold is the hilt zone")
	T.check(
		Strike.zone(reach) == "blade" and Strike.zone(reach + 0.01) == "blade" and Strike.zone(4.3) == "blade",
		"at and above it is the blade"
	)
end)

T.test("reach: a crowded hit is a hilt contact, a normal-reach hit is a blade contact (quick and committed)", function()
	for _, kind in { "Quick", "Committed" } do
		local crowded = cutOnce(-6.5, -3.5, -6.5, -5.0, kind, 0.2) -- B 1.5 studs ahead (along 1.0 quick, 1.3 committed)
		local hit = crowded.hit
		T.check(hit ~= nil and hit.target == 2, kind .. " crowded: B is hit: " .. describe(hit))
		T.check(hit ~= nil and hit.result == "hilt", kind .. " crowded: the result is hilt: " .. describe(hit))
		T.check(
			crowded.along ~= nil and (crowded.along :: number) < (Tuning.Strike :: any).HiltReach,
			kind .. " crowded: contact is near the grip"
		)
		T.check(hit ~= nil and (hit.damage == nil or hit.damage.dealt == 0), kind .. " crowded: a hilt hit deals no damage")
		T.check(damageOfB(crowded) == 0, kind .. " crowded: B's components are untouched")
		T.check(#crowded.rig.session.hits == 1, kind .. " crowded: one result per swing, got " .. #crowded.rig.session.hits)
		checkRecovery(kind .. " crowded", crowded, kind)

		local normal = cutOnce(-6.5, -3.5, -6.5, -7.5, kind, 0.2) -- B 4.0 studs ahead
		local nit = normal.hit
		T.check(
			nit ~= nil and nit.target == 2 and (nit.result == "clean" or nit.result == "glance"),
			kind .. " normal: a clean or glance blade hit: " .. describe(nit)
		)
		T.check(
			normal.along ~= nil and (normal.along :: number) >= (Tuning.Strike :: any).HiltReach,
			kind .. " normal: contact is along the blade"
		)
		T.check(nit ~= nil and nit.damage ~= nil and nit.damage.dealt > 0, kind .. " normal: it deals damage")
		T.check(#normal.rig.session.hits == 1, kind .. " normal: one result per swing")
		checkRecovery(kind .. " normal", normal, kind)
	end
end)

T.test("reach: hilt is decided by the contact's distance along the blade, never by the spacing alone", function()
	local reach = (Tuning.Strike :: any).HiltReach
	local sawHilt, sawBlade = false, false
	for tenth = 8, 60 do
		local cut = cutOnce(-6.5, -3.5, -6.5, -3.5 - tenth / 10, "Quick", 0.2)
		local hit = cut.hit
		if hit ~= nil and hit.target == 2 and cut.along ~= nil then
			local along = cut.along :: number
			T.check(
				(hit.result == "hilt") == (along < reach),
				string.format("spacing %.1f: along %.2f -> %s", tenth / 10, along, hit.result)
			)
			T.check(#cut.rig.session.hits == 1, string.format("spacing %.1f: one result per swing", tenth / 10))
			if hit.result == "hilt" then
				sawHilt = true
				T.check(damageOfB(cut) == 0, "a hilt hit never damages")
			else
				sawBlade = true
			end
		end
	end
	T.check(sawHilt and sawBlade, "the sweep of spacings crosses the threshold")
end)

T.test("reach: a hilt hit consumes the swing's one contact (no second hit farther down the blade)", function()
	for _, kind in { "Quick", "Committed" } do
		local cut = cutOnce(-6.5, -3.5, -6.5, -5.0, kind, 0.2)
		T.check(#cut.rig.session.hits == 1 and cut.hit ~= nil and cut.hit.result == "hilt", kind .. ": exactly one hit, a hilt")
		T.check(
			fighter(cut.rig, 1).swing.hit ~= nil and (fighter(cut.rig, 1).swing.hit :: any).result == "hilt",
			kind .. ": the swing keeps its hilt contact"
		)
		T.check(damageOfB(cut) == 0, kind .. ": nothing farther down the blade landed")
	end
end)

T.test("reach: a crate intercepts a cut before the fighter behind it; no damage through cover", function()
	for _, kind in { "Quick", "Committed" } do
		local cover = cutOnce(0, 4.2, 0, -1.8, kind, -1.4)
		local hit = cover.hit
		T.check(
			hit ~= nil and hit.target == 0 and hit.region == nil and hit.part == "Crate",
			kind .. " cover: the crate stops it: " .. describe(hit)
		)
		T.check(#cover.rig.session.hits == 1, kind .. " cover: one result per swing")
		T.check(hit ~= nil and hit.damage == nil, kind .. " cover: no damage event")
		T.check(damageOfB(cover) == 0, kind .. " cover: B took nothing")
		checkRecovery(kind .. " cover", cover, kind)
		T.check(fighter(cover.rig, 1).swing.outcome == "stopped by Crate", kind .. " cover: outcome names the box")
		local far = cutOnce(0, 4.2, 20, -1.8, kind, -1.4) -- B parked far away: the stop is the same
		T.check(
			far.hit ~= nil and far.hit.part == "Crate" and math.abs(far.hit.time - (hit :: any).time) < 1e-6,
			kind .. " cover: the stop does not depend on B"
		)
	end
end)

T.test("reach: with the grip in the left hand (right arm broken) hilt and cover behave the same, immediate and deferred", function()
	for _, late in { 0, 40 } do
		local label = if late > 0 then "deferred" else "immediate"
		local crowded = cutOnce(-6.5, -3.5, -6.5, -5.0, "Quick", 0.2, if late > 0 then late else nil, nil, nil, true)
		T.check(fighter(crowded.rig, 1).swing.side == -1, label .. ": left grip in use")
		local hit = crowded.hit
		T.check(hit ~= nil and hit.target == 2 and hit.result == "hilt", label .. " left crowded: a hilt contact: " .. describe(hit))
		T.check(damageOfB(crowded) == 0 and #crowded.rig.session.hits == 1, label .. " left crowded: no damage, the cut is consumed")
		local cover = cutOnce(0, 4.2, 0, -1.8, "Quick", -1.4, if late > 0 then late else nil, nil, nil, true)
		T.check(
			cover.hit ~= nil and cover.hit.part == "Crate" and cover.hit.target == 0 and damageOfB(cover) == 0,
			label .. " left cover: the crate stops it before B: " .. describe(cover.hit)
		)
	end
end)

local DRIFT = -0.1

T.test("reach: immediate and deferred contacts agree (same result, region, along, damage)", function()
	local setups = {
		{ label = "crowded", ax = -6.5, az = -3.5, bx = -6.5, bz = -5.0, pitch = 0.2 },
		{ label = "normal", ax = -6.5, az = -3.5, bx = -6.5, bz = -7.0, pitch = 0.3 },
		{ label = "cover", ax = 0, az = 4.2, bx = 0, bz = -1.8, pitch = -1.4 },
	}
	for _, setup in setups do
		for _, kind in { "Quick", "Committed" } do
			local smooth = cutOnce(setup.ax, setup.az, setup.bx, setup.bz, kind, setup.pitch, nil, DRIFT)
			local ref = smooth.hit
			T.check(ref ~= nil, setup.label .. " " .. kind .. ": smooth run hits")
			if ref == nil then
				continue
			end
			local sawDeferred = false
			for late = 8, 14, 2 do
				local cut =
					cutOnce(setup.ax, setup.az, setup.bx, setup.bz, kind, setup.pitch, late, DRIFT, math.floor(ref.time / FRAME) - 6)
				local hit = cut.hit
				local label = string.format("%s %s late %d", setup.label, kind, late)
				T.check(hit ~= nil and #cut.rig.session.hits == 1, label .. ": one result per swing")
				if hit == nil then
					continue
				end
				T.note(label .. " verdict " .. hit.verdict .. " t=" .. string.format("%.3f", hit.time))
				if hit.verdict == "deferred" then
					sawDeferred = true
				end
				T.check(
					hit.result == ref.result and tostring(hit.region) == tostring(ref.region) and hit.part == ref.part,
					label .. ": same result/region/part: " .. describe(hit) .. " vs " .. describe(ref)
				)
				T.check(
					Strike.zone(cut.along or 0) == Strike.zone(smooth.along or 0),
					label .. ": same zone of the blade: " .. tostring(cut.along) .. " vs " .. tostring(smooth.along)
				)
				local dealt = if hit.damage then hit.damage.dealt else 0
				local refDealt = if ref.damage then ref.damage.dealt else 0
				T.check(dealt == refDealt, label .. ": same damage")
				T.check(damageOfB(cut) == damageOfB(smooth), label .. ": same total damage on B")
				checkRecovery(label, cut, kind)
			end
			T.check(sawDeferred, setup.label .. " " .. kind .. ": at least one late delivery was judged deferred")
		end
	end
end)

T.test("reach: the hit cue travels for a hilt and for a cover stop and agrees with the server on both clients", function()
	local function roundTrip(cut: Cut): (DuelNet.HitCue?, DuelNet.HitCue?, DuelNet.HitCue?)
		local sources = cut.rig.session:poseSources()
		local one = DuelNet.decodePose(DuelNet.encodePose(1, sources, cut.rig.session:poseItems())) :: DuelNet.Pose
		local two = DuelNet.decodePose(DuelNet.encodePose(2, sources, cut.rig.session:poseItems())) :: DuelNet.Pose
		return one.fighters[1].lastHit, two.fighters[1].lastHit, fighter(cut.rig, 1).lastHit
	end
	local crowded = cutOnce(-6.5, -3.5, -6.5, -5.0, "Quick", 0.2)
	local first, second, truth = roundTrip(crowded)
	T.check(first ~= nil and truth ~= nil and first.result == "hilt" and truth.result == "hilt", "a hilt cue survives the wire as hilt")
	T.check(
		first ~= nil and second ~= nil and first.serial == second.serial and first.result == second.result,
		"both clients see the same serial and result"
	)
	T.check(
		first ~= nil and truth ~= nil and first.swing == truth.swing and first.target == 2 and first.region == truth.region,
		"swing, target, region"
	)
	local cover = cutOnce(0, 4.2, 0, -1.8, "Quick", -1.4)
	local cFirst, cSecond, cTruth = roundTrip(cover)
	T.check(
		cFirst ~= nil and cFirst.target == 0 and cFirst.region == nil and cFirst.part == "Crate",
		"a cover cue names the Crate with no region"
	)
	T.check(
		cFirst ~= nil and cSecond ~= nil and cFirst.serial == cSecond.serial and cTruth ~= nil and cFirst.swing == cTruth.swing,
		"both clients agree on the cover cue"
	)
	-- The cue's swing matches the swing now recovering, so SwingCue can say why it ended.
	local state: any = { phase = "Recovery", kind = "Quick", locked = true, swings = fighter(crowded.rig, 1).swing.swings }
	T.check(
		SwingCue.own(state, false, false, first :: any).word == "HILT · TOO CLOSE",
		"the replicated hilt cue explains the own recovery"
	)
	T.check(SwingCue.opponent(state, first :: any).word == "FOE JAMMED · OPEN", "and the opponent's opening")
end)

T.test("reach: SwingCue says why a cut ended and when the attacker is free again", function()
	local function recovering(swings: number): any
		return { phase = "Recovery", kind = "Quick", locked = true, swings = swings }
	end
	local hilt = { swing = 3, result = "hilt", region = "Torso" }
	local cover = { swing = 3, result = "glance", region = nil }
	local normal = { swing = 3, result = "clean", region = "Head" }
	T.check(SwingCue.own(recovering(3), false, false, hilt).word == "HILT · TOO CLOSE", "own: hilt")
	T.check(SwingCue.own(recovering(3), false, false, cover).word == "BLOCKED · COVER", "own: cover")
	T.check(SwingCue.own(recovering(3), false, false, normal).word == "RECOVERING", "own: a blade hit just recovers")
	T.check(SwingCue.own(recovering(3), false, false, nil).word == "RECOVERING", "own: no contact just recovers")
	T.check(SwingCue.own(recovering(4), false, false, hilt).word == "RECOVERING", "own: another swing's contact is ignored")
	T.check(
		SwingCue.own(recovering(3 + 65536), false, false, hilt).word == "HILT · TOO CLOSE",
		"own: the swing number matches modulo the wire's 16 bits"
	)
	T.check(SwingCue.opponent(recovering(3), hilt).word == "FOE JAMMED · OPEN", "foe: jammed")
	T.check(SwingCue.opponent(recovering(3), cover).word == "FOE BLOCKED · OPEN", "foe: blocked")
	T.check(
		SwingCue.opponent(recovering(3), normal).word == "FOE OPENING" and SwingCue.opponent(recovering(3)).word == "FOE OPENING",
		"foe: plain opening"
	)
	local feint: any = { phase = "Recovery", kind = "Quick", locked = false, swings = 3 }
	T.check(
		SwingCue.opponent(feint, hilt).word == "" and SwingCue.own(feint, false, false, hilt).word == "CANCELLED",
		"a feint is never a jam"
	)
	local idle: any = { phase = "Idle", locked = false, swings = 3 }
	T.check(
		SwingCue.opponent(idle, hilt, true).word == "FOE READY" and SwingCue.opponent(idle, hilt, false).word == "",
		"FOE READY shows only in its window"
	)
	T.check(SwingCue.own(idle, false, true, hilt).word == "READY", "own READY is unchanged")
	for _, word in { "HILT · TOO CLOSE", "BLOCKED · COVER", "FOE JAMMED · OPEN", "FOE BLOCKED · OPEN", "FOE READY" } do
		T.check((utf8.len(word) or #word) <= 22, "label fits 22 characters: " .. word)
	end
end)

T.test("reach: either side of the threshold, on the blade's sample positions", function()
	local reach = (Tuning.Strike :: any).HiltReach
	T.check(Strike.zone(1.59) == "hilt" and Strike.zone(1.61) == "blade", "1.59 is hilt, 1.61 is blade (HiltReach " .. reach .. ")")
	-- Blade positions are sampled every ~0.24 studs along the blade, so the contact's along steps: pairs either side of
	-- HiltReach (pitch 0.2 torso: spacing 1.5 is along 1.0 quick / 1.3 committed, spacing 3.0 is along 2.9 quick / 2.0 committed).
	for _, pair in { { "Quick", 1.5, 3.0 }, { "Committed", 1.5, 3.0 } } do
		local kind = pair[1] :: string
		local below = cutOnce(-6.5, -3.5, -6.5, -3.5 - (pair[2] :: number), kind, 0.2)
		local above = cutOnce(-6.5, -3.5, -6.5, -3.5 - (pair[3] :: number), kind, 0.2)
		T.check(
			below.hit ~= nil and below.hit.result == "hilt" and (below.along or 9) < reach,
			kind .. " just below: a hilt: " .. describe(below.hit)
		)
		T.check(
			above.hit ~= nil and (above.hit.result == "glance" or above.hit.result == "clean") and (above.along or 0) >= reach + 0.3,
			string.format("%s just above: a blade hit %.2f past the threshold: %s", kind, (above.along or 0) - reach, describe(above.hit))
		)
		T.check(damageOfB(below) == 0 and damageOfB(above) > 0, kind .. ": the hilt side deals nothing, the blade side its normal damage")
		T.check(#below.rig.session.hits == 1 and #above.rig.session.hits == 1, kind .. ": one result per swing on both sides")
		checkRecovery(kind .. " below", below, kind)
		checkRecovery(kind .. " above", above, kind)
	end
end)

T.test("reach: a hilt and a cover stop show both clients the same cue and free the attacker at the same time", function()
	for _, case in
		{
			{ label = "hilt", ax = -6.5, az = -3.5, bx = -6.5, bz = -5.0, pitch = 0.2, part = "Torso" },
			{ label = "cover", ax = 0, az = 4.2, bx = 0, bz = -1.8, pitch = -1.4, part = "Crate" },
		}
	do
		for _, kind in { "Quick", "Committed" } do
			local rig = newRig({ at(case.ax, case.az, NORTH), at(case.bx, case.bz, SOUTH) }, 1)
			rig.pilots[1].pitch, rig.pilots[2].pitch = case.pitch, case.pitch
			if kind == "Quick" then
				tap(rig.pilots[1], 20)
			else
				hold(rig.pilots[1], 20, 55)
			end
			local swing = fighter(rig, 1).swing
			local views = { { seen = false, serial = 0, freeAt = 0.0 }, { seen = false, serial = 0, freeAt = 0.0 } }
			for _ = 1, 150 do
				for _, p in rig.pilots do
					sendRecords(rig, p, 2)
				end
				rig.session:step(FRAME)
				rig.session:drain()
				-- Two clients decode the same broadcast and read the attacker's replicated state.
				for client = 1, 2 do
					local pose =
						DuelNet.decodePose(DuelNet.encodePose(client, rig.session:poseSources(), rig.session:poseItems())) :: DuelNet.Pose
					local f = pose.fighters[1]
					local v = views[client]
					if f.lastHit and not v.seen then
						v.seen, v.serial = true, f.lastHit.serial
						T.check(
							f.lastHit.part == case.part,
							case.label .. " " .. kind .. ": the cue names " .. case.part .. ", got " .. f.lastHit.part
						)
						local word = SwingCue.opponent(
							{ phase = "Recovery", kind = kind, locked = true, swings = f.swings or swing.swings },
							f.lastHit :: any
						).word
						T.check(
							word == (if case.label == "hilt" then "FOE JAMMED · OPEN" else "FOE BLOCKED · OPEN"),
							case.label .. ": foe word " .. word
						)
					end
					if v.seen and v.freeAt == 0 and f.swing.phase == "Idle" then
						v.freeAt = rig.session.time
					end
				end
			end
			T.check(
				views[1].seen and views[2].seen and views[1].serial == views[2].serial,
				case.label .. " " .. kind .. ": both clients see the same cue serial"
			)
			T.check(
				views[1].freeAt > 0 and views[1].freeAt == views[2].freeAt,
				case.label .. " " .. kind .. ": both clients see the attacker free at the same time"
			)
		end
	end
end)
