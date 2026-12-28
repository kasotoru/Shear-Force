--!strict
-- Pass 4 review fixes, Phase 2: shove timing and recovery. These state the DESIRED behaviour: the same records give the
-- same shove outcome whatever the session's rotating stepping order (stepCount parity) or batching, and a target in the
-- recovery of a committed cut is easier to unbalance than one at rest.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local DuelNet = require(Shared.DuelNet)
local DuelSession = require(Shared.DuelSession)
local Controller = require(Shared.Controller)
local Prediction = require(Shared.Prediction)
local Shove = require(Shared.Shove)
local Pickups = require(Shared.Pickups)

local Rule = Tuning.Shove
local FRAME = 1 / 60
local EAST, WEST = Vector3.new(1, 0, 0), Vector3.new(-1, 0, 0)
local NONE = Vector3.new(0, 0, 0)
local SWORD, ROCK = 1, 2
local STEP = 1 / Tuning.Simulation.StepRate
local RANGE_GAP = 3.206 -- studs between the two at the start: just outside Reach (3.2)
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
	walk: Vector3,
	walkFrom: number, -- first record that walks
	actions: { [number]: DuelNet.Actions },
}
type Rig = { session: DuelSession.Session, pilots: { Pilot }, frames: number }

local function newRig(gap: number, aimB: Vector3, order: number): Rig
	local session = DuelSession.new(world, {
		{ position = Vector3.new(-9, 0, -8), facing = EAST },
		{ position = Vector3.new(-9 + gap, 0, -8), facing = aimB },
	})
	session:join(1, "a")
	session:join(2, "b")
	session:drain()
	-- The only difference between two rigs of one scenario: which slot steps first at a given update.
	session.stepCount = order
	local pilots: { Pilot } = {}
	for slot, aim in { EAST, aimB } do
		pilots[slot] = { id = slot, seq = 0, aim = aim, walk = NONE, walkFrom = math.huge, actions = {} }
	end
	return { session = session, pilots = pilots, frames = 0 }
end

local function send(rig: Rig, p: Pilot, count: number)
	local ticks = {}
	local throws: { DuelNet.ThrowSample } = {}
	for i = 1, count do
		local seq = p.seq + i
		local move = if seq >= p.walkFrom then p.walk else NONE
		local tick = DuelNet.quantize(move, false, p.aim, 0, false, p.actions[seq])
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

-- One 60 Hz update with two records each. `lag[slot]` = { from, to }: that pilot sends nothing in updates from..to - 1
-- and everything it owes in update `to`.
local function frame(rig: Rig, lag: { [number]: { number } }?)
	rig.frames += 1
	for slot, p in rig.pilots do
		local window = if lag then lag[slot] else nil
		if window and rig.frames >= window[1] and rig.frames < window[2] then
			continue
		end
		send(rig, p, rig.frames * 2 - p.seq)
	end
	rig.session:step(FRAME)
	rig.session:drain()
end

local function fighter(rig: Rig, slot: number): DuelSession.Fighter
	return rig.session.slots[slot] :: DuelSession.Fighter
end

local function stateOf(rig: Rig, slot: number)
	return fighter(rig, slot).controller:getState()
end

-- The kick (rad/s) the last shove gave `slot`, read from the controller's disruption note; 0 when none.
local function kickOn(rig: Rig, slot: number): number
	local note: any = stateOf(rig, slot).disruption
	if note == nil or note.kind ~= "shove" then
		return 0
	end
	return tonumber(string.match(note.detail, "kick ([%d%.]+)")) or 0
end

local NAMES = { [0] = "none", [1] = "hit", [2] = "blocked", [3] = "out of range", [4] = "refused" }

-- B walks at A from record 21; A shoves with record `shoveSeq`. Returns result, kick on B, centre distance afterwards.
local function approach(order: number, shoveSeq: number, lag: { [number]: { number } }?): (number, number, number)
	local rig = newRig(RANGE_GAP, WEST, order)
	rig.pilots[2].walk, rig.pilots[2].walkFrom = WEST, 21
	rig.pilots[1].actions[shoveSeq] = { shove = true }
	for _ = 1, 30 do
		frame(rig, lag)
	end
	local offset = stateOf(rig, 2).position - stateOf(rig, 1).position
	return fighter(rig, 1).shoveResult, kickOn(rig, 2), Vector3.new(offset.X, 0, offset.Z).Magnitude
end

T.test("shove order: an approaching target at the range edge gets one outcome in either stepping order", function()
	local differences = {}
	for shoveSeq = 21, 34 do
		local first, firstKick = approach(0, shoveSeq)
		local second, secondKick = approach(1, shoveSeq)
		if first ~= second or math.abs(firstKick - secondKick) > 1e-6 then
			table.insert(differences, shoveSeq)
			T.note(
				string.format(
					"range edge (start %.3f): shove on record %d: order 0 %s kick %.2f, order 1 %s kick %.2f",
					RANGE_GAP,
					shoveSeq,
					NAMES[first],
					firstKick,
					NAMES[second],
					secondKick
				)
			)
		end
	end
	T.check(#differences == 0, "the outcome depends on the stepping order for shove records " .. table.concat(differences, ", "))
end)

T.test("shove order: a defender whose records arrive a few updates late gets the same outcome", function()
	local differences = {}
	for shoveSeq = 21, 34 do
		local onTime, onTimeKick = approach(0, shoveSeq)
		-- B's records for updates 10..17 all arrive in update 17 (0.13 s late, inside the contact deadline).
		local late, lateKick = approach(0, shoveSeq, { [2] = { 10, 17 } })
		if onTime ~= late or math.abs(onTimeKick - lateKick) > 1e-6 then
			table.insert(differences, shoveSeq)
			T.note(
				string.format(
					"late defender: shove on record %d: on time %s kick %.2f, late %s kick %.2f",
					shoveSeq,
					NAMES[onTime],
					onTimeKick,
					NAMES[late],
					lateKick
				)
			)
		end
	end
	T.check(#differences == 0, "the outcome depends on the defender's delivery for shove records " .. table.concat(differences, ", "))
end)

T.test("shove order: two shoves on the same tick both land, whichever fighter steps first", function()
	local gap = Rule.Reach - 0.02
	local outcomes = {}
	for order = 0, 1 do
		local rig = newRig(gap, WEST, order)
		rig.pilots[1].actions[21] = { shove = true }
		rig.pilots[2].actions[21] = { shove = true }
		for _ = 1, 20 do
			frame(rig)
		end
		local a, b = fighter(rig, 1).shoveResult, fighter(rig, 2).shoveResult
		T.note(string.format("mutual shove at %.3f, order %d: A %s, B %s", gap, order, NAMES[a], NAMES[b]))
		table.insert(outcomes, a == 1 and b == 1)
	end
	T.check(outcomes[1] and outcomes[2], "a simultaneous mutual shove is one-sided")
end)

local function committedRecovery(rig: Rig): boolean
	local swing = fighter(rig, 2).swing
	return swing.phase == "Recovery" and swing.locked
end

-- B holds the sword, faces away from A (so its cut cannot reach A) and, when `cutting`, lets a quick cut go. A shoves on
-- the first update in which B is in the recovery of that cut; the idle control shoves on the same record.
local function against(cutting: boolean, shoveSeq: number?): (number, number)
	local rig = newRig(3.0, EAST, 0)
	local lying = rig.session.items:itemAt(SWORD) :: Pickups.Item
	lying.position = Vector3.new(-9 + 3.4, lying.position.Y, -8)
	rig.pilots[2].actions[1] = { pickup = SWORD }
	if cutting then
		rig.pilots[2].actions[21] = { throw = true }
		rig.pilots[2].actions[23] = { primaryUp = true }
	end
	local used: number? = nil
	for _ = 1, 80 do
		local swing = fighter(rig, 2).swing
		local due = if shoveSeq then rig.frames * 2 + 1 == shoveSeq else swing.phase == "Recovery" and swing.locked
		if used == nil and due then
			used = rig.frames * 2 + 1
			rig.pilots[1].actions[used :: number] = { shove = true }
		end
		frame(rig)
		if used ~= nil and rig.frames * 2 >= used :: number then
			break
		end
	end
	assert(used, "set-up: the shove was never sent")
	assert(fighter(rig, 2).hand.held == SWORD, "set-up: B holds the sword")
	if cutting then
		assert(committedRecovery(rig), "set-up: B is not in committed recovery at the shove")
	end
	assert(fighter(rig, 1).shoveResult == 1, "set-up: the shove did not land: " .. NAMES[fighter(rig, 1).shoveResult])
	return kickOn(rig, 2), used :: number
end

T.test("shove balance: a target in committed sword recovery is kicked harder than the same target at rest", function()
	local recovering, seq = against(true)
	local idle = against(false, seq)
	T.note(string.format("kick on record %d: idle %.3f rad/s, committed recovery %.3f rad/s", seq, idle, recovering))
	T.check(recovering > idle + 1e-6, string.format("recovery kick %.3f is not above the idle kick %.3f", recovering, idle))
	T.check(recovering <= Rule.MaxKick + 1e-9, "capped at MaxKick")
end)

-- ---------------------------------------------------------------------------------------------------------
-- The same outcome and effect under delivery

-- B's final position, A's result and the kick after the approach scenario.
local function effect(order: number, shoveSeq: number, lag: { [number]: { number } }?): (number, number, Vector3)
	local rig = newRig(3.0, WEST, order)
	rig.pilots[1].actions[shoveSeq] = { shove = true }
	for _ = 1, 90 do
		frame(rig, lag)
	end
	return fighter(rig, 1).shoveResult, kickOn(rig, 2), stateOf(rig, 2).position
end

T.test("shove order: a late defender inside the deadline ends exactly where an on-time one does", function()
	local result, kick, position = effect(0, 25)
	T.check(result == 1, "set-up: the shove lands")
	for order = 0, 1 do
		local r, k, pos = effect(order, 25, { [2] = { 10, 17 } })
		T.check(r == result and math.abs(k - kick) < 1e-9, "same result and kick")
		T.check((pos - position).Magnitude < 1e-6, string.format("same effect (off %.2e)", (pos - position).Magnitude))
	end
end)

T.test("shove order: a late attacker gets the on-time result and kick (the body it hits has moved on)", function()
	for shoveSeq = 21, 34 do
		local onTime, onTimeKick = approach(0, shoveSeq)
		for order = 0, 1 do
			local late, lateKick = approach(order, shoveSeq, { [1] = { 10, 17 } })
			T.check(late == onTime and math.abs(lateKick - onTimeKick) < 1e-6, "record " .. shoveSeq)
		end
	end
	local result, kick = effect(0, 25)
	local late, lateKick = effect(1, 25, { [1] = { 10, 17 } })
	T.check(late == result and math.abs(kick - lateKick) < 1e-9, "a stationary target: same result and kick")
end)

T.test("shove order: a silent defender cannot hold a shove past the deadline", function()
	-- B sends nothing from update 10 on; the shove of record 25 (update 13) is still published in time.
	for _, deadline in { false, true } do
		local rig = newRig(3.0, WEST, 0)
		if deadline then
			rig.session.contactDeadline = 0.05 -- force the deadline path (normally neutral steps cover the tick first)
		end
		rig.pilots[1].actions[25] = { shove = true }
		local published: number? = nil
		for _ = 1, 60 do
			frame(rig, { [2] = { 10, 1000 } })
			if published == nil and fighter(rig, 1).shoves == 1 then
				published = rig.frames
			end
		end
		local limit = 13 + math.ceil((if deadline then 0.05 else rig.session.contactDeadline) / FRAME) + 1
		T.check(published ~= nil and published <= limit, "published by update " .. limit .. ": " .. tostring(published))
		T.check(fighter(rig, 1).shoveResult == 1 and #fighter(rig, 1).shoveIntents == 0, "judged on B's newest sample")
		T.note(string.format("silent defender: shove in update 13 published in update %d", published :: number))
	end
end)

T.test("shove order: the repeat limit is measured in simulation time, whatever the delivery", function()
	local function second(shoveSeq: number, lag: { [number]: { number } }?): (number, number)
		local rig = newRig(2.0, WEST, 0)
		rig.pilots[1].actions[21] = { shove = true }
		rig.pilots[1].actions[shoveSeq] = { shove = true }
		for _ = 1, math.ceil(shoveSeq / 2) + 40 do
			frame(rig, lag)
		end
		assert(fighter(rig, 2).shoved == 2, "set-up: both shoves land")
		return kickOn(rig, 2), fighter(rig, 1).shoveResult
	end
	local immunity = math.floor(Rule.Immunity / STEP + 0.5)
	for _, shoveSeq in { 21 + immunity - 4, 21 + immunity + 4 } do
		local kick = second(shoveSeq)
		local window = { math.ceil(shoveSeq / 2) - 5, math.ceil(shoveSeq / 2) + 5 }
		for slot = 1, 2 do
			T.check(math.abs(second(shoveSeq, { [slot] = window }) - kick) < 1e-9, "same kick with slot " .. slot .. " late")
		end
		local want = if shoveSeq < 21 + immunity then Rule.Base * Rule.RepeatScale else Rule.Base
		T.near(kick, want, 0.006, "record " .. shoveSeq)
	end
end)

-- ---------------------------------------------------------------------------------------------------------
-- Balance by the target's state

type Case = { cut: string?, sideways: boolean?, offBalance: boolean?, shoveAt: number? }

-- B holds the sword and faces away. Returns the kick, B's peak tilt and whether B fell, and the record shoved on.
local function balanceCase(case: Case): (number, number, boolean, number)
	local rig = newRig(2.6, EAST, 0)
	local lying = rig.session.items:itemAt(SWORD) :: Pickups.Item
	lying.position = Vector3.new(-9 + 3.0, lying.position.Y, -8)
	rig.pilots[2].actions[1] = { pickup = SWORD }
	if case.cut then
		rig.pilots[2].actions[121] = { throw = true }
		rig.pilots[2].actions[if case.cut == "quick" then 123 else 181] = { primaryUp = true }
	end
	if case.sideways then
		rig.pilots[2].walk, rig.pilots[2].walkFrom = Vector3.new(0, 0, -1), if case.cut == "quick" then 141 else 199
	end
	local used: number? = nil
	for _ = 1, 180 do
		local swing = fighter(rig, 2).swing
		local due = if case.shoveAt then rig.frames * 2 + 1 == case.shoveAt else swing.phase == "Recovery" and swing.locked
		if used == nil and due then
			used = rig.frames * 2 + 1
			rig.pilots[1].actions[used :: number] = { shove = true }
			if case.offBalance then
				stateOf(rig, 2).stumbleBlend = 1
			end
		end
		frame(rig)
		if used ~= nil and fighter(rig, 1).shoves == 1 then
			break
		end
	end
	assert(used and fighter(rig, 1).shoveResult == 1, "set-up: the shove lands")
	local kick = kickOn(rig, 2)
	local tilt, fell = 0, false
	for _ = 1, 120 do
		frame(rig)
		local state = stateOf(rig, 2)
		tilt = math.max(tilt, state.tilt.Magnitude)
		fell = fell or state.mode == "Fallen"
	end
	assert(fighter(rig, 2).hand.held == SWORD or fell, "B keeps the sword unless it falls")
	return kick, tilt, fell, used :: number
end

T.test("shove balance: quick and committed recovery, off balance, sideways, and no fall for a stable target", function()
	local function report(label: string, kick: number, tilt: number, fell: boolean)
		T.note(string.format("%s: kick %.2f rad/s, max tilt %.1f deg, fell %s", label, kick, math.deg(tilt), tostring(fell)))
	end
	for _, cut in { "quick", "committed" } do
		local kick, tilt, fell, seq = balanceCase({ cut = cut })
		local idle, idleTilt, idleFell = balanceCase({ shoveAt = seq })
		report(cut .. " idle control", idle, idleTilt, idleFell)
		report(cut .. " recovery", kick, tilt, fell)
		T.near(kick, idle + Rule.Base * Rule.RecoveryGain, 0.006, cut .. ": the recovery bonus")
		T.check(tilt > idleTilt and not fell and not idleFell, "leans further, stays up")
		local off, offTilt, offFell = balanceCase({ shoveAt = seq, offBalance = true })
		report("off balance, idle", off, offTilt, offFell)
		local both, bothTilt, bothFell = balanceCase({ cut = cut, offBalance = true })
		report("off balance, " .. cut .. " recovery", both, bothTilt, bothFell)
		T.check(off > idle and both > off and both <= Rule.MaxKick + 1e-9, "the gains add, capped")
		local side, sideTilt, sideFell = balanceCase({ cut = cut, sideways = true })
		report("sideways " .. cut .. " recovery", side, sideTilt, sideFell)
		T.check(side > kick and side <= Rule.MaxKick + 1e-9, "sideways movement still raises it")
	end
	local capped = Shove.kick(Rule.SidewaysSpeed, 1, false, true)
	T.near(capped, Rule.MaxKick, 1e-9, "everything together is capped")
	T.near((Shove.kick(0, 0, true, true)), Rule.Base * (1 + Rule.RecoveryGain) * Rule.RepeatScale, 1e-9, "a repeat is still scaled")
end)

T.test("shove balance: a feint's and an interrupt's recovery get no bonus", function()
	for _, kind in { "feint", "interrupt" } do
		local rig = newRig(2.6, EAST, 0)
		local lying = rig.session.items:itemAt(SWORD) :: Pickups.Item
		lying.position = Vector3.new(-9 + 3.0, lying.position.Y, -8)
		rig.pilots[2].actions[1] = { pickup = SWORD }
		rig.pilots[2].actions[21] = { throw = true }
		if kind == "feint" then
			rig.pilots[2].actions[31] = { swingCancel = true }
		end
		rig.pilots[1].actions[33] = { shove = true }
		for frameNo = 1, 20 do
			if kind == "interrupt" and frameNo == 16 then
				assert(fighter(rig, 2).swing:interrupt(), "set-up: interrupted")
			end
			frame(rig)
		end
		local swing = fighter(rig, 2).swing
		T.check(swing.phase == "Recovery" and not swing.locked, "set-up: " .. kind .. " recovery")
		T.near(kickOn(rig, 2), Rule.Base, 0.006, kind)
	end
end)

-- ---------------------------------------------------------------------------------------------------------
-- Cover, gear, pickups

T.test("shove order: the crate still blocks, in either order", function()
	for order = 0, 1 do
		local session = DuelSession.new(world, {
			{ position = Vector3.new(0, 0, 1.75), facing = Vector3.new(0, 0, -1) },
			{ position = Vector3.new(0, 0, -1.35), facing = Vector3.new(0, 0, 1) },
		})
		session:join(1, "a")
		session:join(2, "b")
		session:drain()
		session.stepCount = order
		local rig: Rig = { session = session, pilots = {}, frames = 0 }
		for slot, aim in { Vector3.new(0, 0, -1), Vector3.new(0, 0, 1) } do
			rig.pilots[slot] = { id = slot, seq = 0, aim = aim, walk = NONE, walkFrom = math.huge, actions = {} }
		end
		rig.pilots[1].actions[21] = { shove = true }
		for _ = 1, 20 do
			frame(rig)
		end
		T.check(fighter(rig, 1).shoveResult == 2 and fighter(rig, 2).shoved == 0, "blocked")
	end
end)

T.test("shove order: a pickup contest is decided as without the shove", function()
	for order = 0, 1 do
		local function winner(shoving: boolean): (number, number)
			local rig = newRig(2.4, WEST, order)
			local lying = rig.session.items:itemAt(ROCK) :: Pickups.Item
			lying.position = Vector3.new(-9 + 1.2, lying.position.Y, -8)
			rig.pilots[1].actions[21] = { pickup = ROCK }
			rig.pilots[2].actions[21] = { pickup = ROCK }
			if shoving then
				rig.pilots[1].actions[21] = { pickup = ROCK, shove = true }
			end
			for _ = 1, 20 do
				frame(rig)
			end
			local a, b = fighter(rig, 1).hand.held, fighter(rig, 2).hand.held
			assert((a == ROCK) ~= (b == ROCK), "set-up: exactly one takes it")
			return if a == ROCK then 1 else 2, fighter(rig, 1).shoveResult
		end
		local plain = winner(false)
		local shoved, result = winner(true)
		T.check(shoved == plain and result == 1, "order " .. order .. ": same winner, and the shove lands")
	end
end)

-- ---------------------------------------------------------------------------------------------------------
-- Correction and replay

local function replica(position: Vector3, facing: Vector3): Controller.Controller
	return Controller.new(world, position, facing)
end

T.test("shove prediction: the target's correction and replay land on the server's state", function()
	local rig = newRig(3.0, WEST, 0)
	rig.pilots[1].actions[21] = { shove = true }
	local client = Prediction.new(replica(Vector3.new(-6, 0, -8), WEST), 0, 0)
	local ahead = 8 -- the client's records beyond what it has sent
	local corrections = 0
	local function predict(upTo: number)
		while client.seq < upTo do
			client:step(DuelNet.quantize(NONE, false, WEST, 0, false, nil), STEP)
		end
	end
	for _ = 1, 40 do
		rig.frames += 1
		predict(rig.frames * 2 + ahead)
		for _, p in rig.pilots do
			send(rig, p, rig.frames * 2 - p.seq)
		end
		rig.session:step(FRAME)
		for _, message in rig.session:drain() do
			if message.to == 2 and message.kind == "correction" then
				client:correct(message.seq :: number, message.state :: { [string]: any }, message.generation :: number, message.rebase)
				corrections += 1
			end
		end
	end
	for _ = 1, ahead / 2 do
		rig.frames += 1
		for _, p in rig.pilots do
			send(rig, p, rig.frames * 2 - p.seq)
		end
		rig.session:step(FRAME)
	end
	local want = stateOf(rig, 2).position
	local off = (client.controller:getState().position - want).Magnitude
	T.check(corrections >= 1 and (want - Vector3.new(-6, want.Y, -8)).Magnitude > 0.3, "corrected and pushed")
	T.check(off < 1e-6, string.format("the replayed target is where the server has it (off %.2e)", off))
end)

T.test("shove prediction: the record scales follow the server's timers, and a refused shove leaves the replay", function()
	-- scaleBefore against stepped timers: a shove started after record 0.
	local timers = Shove.new()
	Shove.tryStart(timers, true)
	local scales = {}
	for seq = 1, 160 do
		scales[seq] = Shove.moveScale(timers)
		Shove.step(timers, STEP)
		for back = 0, seq - 1 do
			local got = Shove.scaleBefore(Shove.fromTicks(Shove.toTicks(timers.cooldown)), back)
			if timers.cooldown > 1e-9 then
				assert(got == scales[seq - back], "scale of record " .. (seq - back) .. " seen from " .. seq)
			end
		end
	end
	-- The owner predicted a shove after record 2 that the server refused: its records 3.. were slowed.
	local start = Vector3.new(-20, 0, -20)
	local server = replica(start, EAST)
	local client = Prediction.new(replica(start, EAST), 0, 0)
	local snapshot: { [string]: any }? = nil
	local tick = DuelNet.quantize(EAST, false, EAST, 0, false, nil)
	for seq = 1, 30 do
		DuelNet.apply(server, tick, STEP)
		client:step(tick, STEP, if seq > 2 then Rule.RecoveryMove else 1)
		if seq == 2 then
			snapshot = DuelNet.capture(server:getState())
		end
	end
	client:rescale(20, 0) -- the server's pose at record 20: no shove
	for seq = 21, 30 do
		client:setScale(seq, 1)
	end
	client:correct(2, snapshot :: { [string]: any }, 1, false, STEP)
	local off = (client.controller:getState().position - server:getState().position).Magnitude
	T.check(off < 1e-6, string.format("the replay matches the server (off %.2e)", off))
end)
