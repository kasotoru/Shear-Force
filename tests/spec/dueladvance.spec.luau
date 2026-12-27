--!strict
-- Pass 4 Phase 12: parity between the server's per-record advance (DuelSession) and the owner's prediction
-- (DuelNet.apply with Shove.moveScale, then DuelEdges.stepFighter). One record stream (movement, swing press, release and
-- feint, power press and throw, shove, an attacker thrown into a stumble) is filed one record per fixed step; after every
-- record the hand, the swing, the Shove timers and the body must agree exactly.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local Controller = require(Shared.Controller)
local DuelNet = require(Shared.DuelNet)
local DuelItems = require(Shared.DuelItems)
local DuelEdges = require(Shared.DuelEdges)
local DuelSession = require(Shared.DuelSession)
local Pickups = require(Shared.Pickups)
local Shove = require(Shared.Shove)
local Swing = require(Shared.Swing)

local STEP = 1 / Tuning.Simulation.StepRate
local EAST, WEST = Vector3.new(1, 0, 0), Vector3.new(-1, 0, 0)
local NONE = Vector3.new(0, 0, 0)
local SWORD, ROCK = 1, 2
local world = World.fromLayout(Tuning.Arena.Boxes)

local HOLD: DuelNet.HandReport = DuelNet.quantizeHand({
	item = Vector3.new(1.2, 4.2, -1.0),
	right = Vector3.new(1, 0, 0),
	up = Vector3.new(0, 1, 0),
	view = Vector3.new(3, 6.3, 14),
}) :: DuelNet.HandReport

type Stream = {
	item: number,
	last: number,
	move: (number) -> Vector3,
	actions: { [number]: DuelNet.Actions },
	kicks: { [number]: number }, -- record -> a hard torso kick on both bodies before it (an attacker pushed into a stumble)
	sprint: (number) -> boolean,
}

local function runStream(stream: Stream): (number, number, number, number)
	local spawns: { DuelSession.Spawn } = {
		{ position = Vector3.new(-9, 0, -8), facing = EAST },
		{ position = Vector3.new(30, 0, 30), facing = WEST },
	}
	local session = DuelSession.new(world, spawns)
	session:join(1, "a")
	session:join(2, "b")
	session:drain()
	local lying = session.items:itemAt(stream.item) :: Pickups.Item
	lying.position = Vector3.new(-8.6, lying.position.Y, -8)
	local fighter = session.slots[1] :: DuelSession.Fighter
	-- The replica: a fresh body at the same spawn, the hand already holding the item (record 1 picks it up on the server).
	local body = Controller.new(world, spawns[1].position, EAST)
	local hand = DuelItems.newHand()
	hand.held = stream.item
	local cut = Swing.new(nil)
	local timers = Shove.new()
	local worst = { hand = 0, cut = 0, timers = 0, body = 0 }
	local stumbleShoves, shoveRecords, accepted = 0, 0, 0
	local mismatches = 0
	local ticks: { [number]: DuelNet.Tick } = {}
	for seq = 1, stream.last do
		local actions = if seq == 1 then { pickup = stream.item } else stream.actions[seq]
		ticks[seq] = DuelNet.quantize(stream.move(seq), stream.sprint(seq), EAST, 0.1, false, actions)
	end
	for seq = 1, stream.last do
		local actions = if seq == 1 then { pickup = stream.item } else stream.actions[seq]
		local tick = ticks[seq]
		if seq % 2 == 1 then
			-- Packets of two records (the session drops more than MaxPacketsPerSecond); a kick lands on an odd record.
			if stream.kicks[seq] then
				fighter.controller:shove(EAST, stream.kicks[seq], 0)
			end
			local pair = { tick, ticks[seq + 1] }
			local throws: { DuelNet.ThrowSample } = {}
			for index, t in pair do
				if DuelNet.throws(t) then
					table.insert(throws, { seq = seq + index - 1, hand = HOLD })
				end
			end
			session:receive(
				1,
				DuelNet.decodeInput(
					DuelNet.encodeInput(
						{ first = seq, ticks = pair, ack = 0, hand = HOLD, throws = if #throws > 0 then throws else nil } :: any
					)
				) :: DuelNet.InputPacket
			)
			local idle = DuelNet.quantize(NONE, false, WEST, 0, false, nil)
			session:receive(
				2,
				DuelNet.decodeInput(DuelNet.encodeInput({ first = seq, ticks = { idle, idle }, ack = 0, hand = nil } :: any)) :: DuelNet.InputPacket
			)
		end
		if stream.kicks[seq] then
			body:shove(EAST, stream.kicks[seq], 0)
		end
		session:step(STEP)
		session:drain()
		if fighter.nextSeq ~= seq + 1 then
			T.check(false, string.format("record %d: the server stepped to %d", seq, fighter.nextSeq))
			break
		end
		-- The replica, in the owner's order.
		local before = body:getState().mode
		DuelNet.apply(body, tick, STEP, Shove.moveScale(timers))
		local state = body:getState()
		DuelEdges.stepFighter(hand, cut, {
			tick = tick,
			dt = STEP,
			onFeet = DuelItems.onFeet(state.mode),
			waist = Swing.waist(state.position, state.crouch, state.stumbleBlend),
			shove = timers,
			upright = state.mode == "Upright",
		})
		if DuelNet.shoves(tick) then
			shoveRecords += 1
			if state.mode ~= "Upright" then
				stumbleShoves += 1
			end
			local _ = before
		end
		if seq >= 2 then -- record 1 is the pickup, done by the server's items
			local theirs = fighter.hand
			local sc = fighter.swing
			local issues = {}
			if theirs.held ~= hand.held or theirs.mode ~= hand.mode then
				table.insert(issues, string.format("hand %d/%s vs %d/%s", theirs.held, theirs.mode, hand.held, hand.mode))
			end
			if sc.phase ~= cut.phase or sc.swings ~= cut.swings or sc.cancels ~= cut.cancels or sc.feints ~= cut.feints then
				table.insert(issues, string.format("swing %s/%d vs %s/%d", sc.phase, sc.swings, cut.phase, cut.swings))
			end
			local dc, dr = math.abs(fighter.shove.cooldown - timers.cooldown), math.abs(fighter.shove.recovery - timers.recovery)
			worst.timers = math.max(worst.timers, dc, dr)
			local db = (fighter.controller:getState().position - state.position).Magnitude
			worst.body = math.max(worst.body, db)
			if dc > 1e-9 or dr > 1e-9 then
				table.insert(
					issues,
					string.format(
						"timers %.4f/%.4f vs %.4f/%.4f",
						fighter.shove.cooldown,
						fighter.shove.recovery,
						timers.cooldown,
						timers.recovery
					)
				)
			end
			if db > 1e-6 then
				table.insert(issues, string.format("body %.2e", db))
			end
			if #issues > 0 then
				mismatches += 1
				if mismatches <= 3 then
					T.check(false, string.format("record %d: %s", seq, table.concat(issues, "; ")))
				end
			end
		end
		if actions and actions.shove and fighter.shoves > accepted then
			accepted = fighter.shoves
		end
	end
	T.check(mismatches == 0, mismatches .. " records disagreed")
	return shoveRecords, stumbleShoves, fighter.shoves, worst.body
end

local function plain(): Stream
	return {
		item = SWORD,
		last = 420,
		move = function(_: number): Vector3
			return NONE
		end,
		actions = {},
		kicks = {},
		sprint = function(_: number): boolean
			return false
		end,
	}
end

T.test(
	"dueladvance: sword stream (walk, tap, feint, shoves, cooldown and lockout refusals, a stumbling attacker) agrees every record",
	function()
		local s = plain()
		s.move = function(seq: number): Vector3
			return if seq >= 10 and seq < 60 then EAST elseif seq >= 300 and seq < 330 then Vector3.new(0, 0, 1) else NONE
		end
		s.sprint = function(seq: number): boolean
			return seq >= 20 and seq < 50
		end
		local a = s.actions
		a[30] = { throw = true }
		a[31] = { primaryUp = true } -- a quick tap
		a[90] = { shove = true } -- accepted: nothing under way
		a[92] = { shove = true } -- refused: the cooldown
		a[94] = { throw = true } -- a press inside the recovery starts no cut
		a[95] = { primaryUp = true }
		a[160] = { throw = true } -- a prepared cut...
		a[190] = { swingCancel = true } -- ...fed back as a feint
		a[191] = { primaryUp = true }
		a[200] = { throw = true } -- prepared and still Held
		a[205] = { shove = true } -- refused: a cut is under way
		a[230] = { primaryUp = true }
		a[300] = { shove = true } -- walking sideways: accepted
		a[340] = { shove = true } -- (cooldown over)
		s.kicks[345] = 3.2 -- the attacker is shoved into a stumble
		a[346] = { shove = true }
		a[352] = { shove = true }
		a[360] = { shove = true }
		a[370] = { shove = true }
		a[400] = { shove = true }
		local records, stumbling, accepted, worst = runStream(s)
		T.check(records == 10, "set-up: " .. records .. " shove records in the stream")
		T.check(stumbling >= 1, "at least one shove record came from an attacker that was not Upright: " .. stumbling)
		T.check(accepted >= 2, "and some were accepted: " .. accepted)
		T.note(
			string.format(
				"dueladvance sword: %d shove records (%d from a stumbling attacker), %d accepted by the server, worst body gap %.1e studs",
				records,
				stumbling,
				accepted,
				worst
			)
		)
	end
)

T.test("dueladvance: rock stream (charge, throw, shove with a throw pending, shove after) agrees every record", function()
	local s = plain()
	s.item = ROCK
	local a = s.actions
	a[10] = { powerDown = true }
	a[50] = { powerUp = true }
	a[54] = { throw = true } -- the throw
	a[70] = { shove = true } -- empty-handed afterwards: accepted
	a[200] = { pickup = ROCK }
	a[210] = { powerDown = true }
	a[215] = { shove = true } -- a charge pending: refused
	a[230] = { powerUp = true }
	a[260] = { shove = true } -- a charge set, not thrown: refused (the hand is not Idle)
	a[280] = { throw = true } -- thrown from the Set power
	a[300] = { shove = true }
	local records, stumbling, accepted = runStream(s)
	T.note(string.format("dueladvance rock: %d shove records (%d stumbling), %d accepted", records, stumbling, accepted))
end)
