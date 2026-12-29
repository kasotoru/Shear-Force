--!strict
-- Phases 9-12 review fix, Phase 1: independent verification that the sword the view draws and the sword the server sweeps
-- are one geometry, resolved from the posed shoulder (FighterBody.combatShoulder given to swing:pose, solved by Swing.solve). Real DuelSession, one
-- record per step. The swept blades are read where the hit test receives them (Strike.firstContact), so this does not rely
-- on how Swing carries the shoulder to the sweep. Offline only: the view's part is the same two pure calls it must make.
--
-- Original repro: left hand, committed cut, aim pitch +1.20, about 57% through Active: the drawn grip was 0.385 studs from
-- the swept one (measured before the fix: 0.3853).

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local DuelNet = require(Shared.DuelNet)
local DuelSession = require(Shared.DuelSession)
local DuelInjury = require(Shared.DuelInjury)
local FighterBody = require(Shared.FighterBody)
local Pickups = require(Shared.Pickups)
local Strike = require(Shared.Strike)
local Swing = require(Shared.Swing)

local FRAME = 1 / 60
local NONE = Vector3.new(0, 0, 0)
local NORTH, SOUTH = Vector3.new(0, 0, -1), Vector3.new(0, 0, 1)
local world = World.fromLayout(Tuning.Arena.Boxes)
local Rig = Tuning.Rig
local UPPER, FORE = Rig.UpperArmLength, Rig.ForeArmLength
local ARM = UPPER + FORE
local HANDCLEAR = Tuning.Swing.HandClear
local CLEAR_FLOOR = 0.15
local GRIP_TOLERANCE = 0.02 -- drawn vs authoritative grip and tip
local SWORD = 1

local HOLD: DuelNet.HandReport = DuelNet.quantizeHand({
	item = Vector3.new(1.2, 4.2, -1.0),
	right = Vector3.new(1, 0, 0),
	up = Vector3.new(0, 1, 0),
	view = Vector3.new(3, 6.3, 14),
}) :: DuelNet.HandReport

local function implemented(): boolean
	T.check((FighterBody :: any).combatShoulder ~= nil, "FighterBody.combatShoulder is not implemented yet")
	T.check((Swing :: any).solve ~= nil, "Swing.solve is not implemented yet")
	return true
end

local function combatShoulder(state: any, aim: any, side: number): any
	return (FighterBody :: any).combatShoulder(state, aim, side)
end

-- The sword the view draws for a swing and a body state.
local function drawn(swing: any, state: any): any
	local waist = Swing.waist(state.position, state.crouch, state.stumbleBlend)
	return swing:pose(waist, combatShoulder(state, swing.aim, swing.side))
end

-- ---------------------------------------------------------------------------------------------------------
-- A small duel rig: slot 1 cuts, slot 2 stands.

type Pilot = {
	id: number,
	seq: number,
	aim: (number) -> Vector3,
	pitch: number,
	move: (number) -> Vector3,
	sprint: boolean,
	actions: { [number]: any },
}

local function newDuel(ax: number, az: number, bx: number, bz: number, pitch: number, left: boolean?, injured: boolean?): any
	local spawns = {
		{ position = Vector3.new(ax, 0, az), facing = NORTH },
		{ position = Vector3.new(bx, 0, bz), facing = SOUTH },
	}
	local session = DuelSession.new(world, spawns)
	session:join(1, "a")
	session:join(2, "b")
	session:drain()
	local sword = session.items:itemAt(SWORD) :: Pickups.Item
	sword.position = Vector3.new(ax + 0.4, sword.position.Y, az)
	local pilots: { Pilot } = {}
	for id = 1, 2 do
		local facing = spawns[id].facing
		table.insert(pilots, {
			id = id,
			seq = 0,
			aim = function(_: number)
				return facing
			end,
			pitch = pitch,
			move = function(_: number)
				return NONE
			end,
			sprint = false,
			actions = {},
		})
	end
	pilots[1].actions[1] = { pickup = SWORD }
	local a = session.slots[1] :: any
	if left then
		if injured then
			-- The real left grip: the right arm broken (quick cuts only).
			a.injury = DuelInjury.fromDamage({ 0, 0, 0, 3, 0, 0 })
			a.swing:setLimits(a.injury:gripSide() or 1, a.injury:canCommit(), a.injury:canSwing())
		else
			-- The review's repro: a left-hand committed cut (the limits set directly).
			a.swing:setLimits(-1, true, true)
		end
	end
	return { session = session, pilots = pilots, a = a, b = session.slots[2] }
end

local function send(duel: any, p: Pilot, count: number)
	while count > 0 do
		local n = math.min(count, Tuning.Duel.MaxBatch)
		local ticks, throws = {}, {}
		for i = 1, n do
			local seq = p.seq + i
			local tick = DuelNet.quantize(p.move(seq), p.sprint, p.aim(seq), p.pitch, false, p.actions[seq])
			table.insert(ticks, tick)
			if DuelNet.throws(tick) and #throws < DuelNet.MaxThrowSamples then
				table.insert(throws, { seq = seq, hand = HOLD })
			end
		end
		local packet: any = { first = p.seq + 1, ticks = ticks, ack = 0, hand = HOLD, throws = if #throws > 0 then throws else nil }
		duel.session:receive(p.id, DuelNet.decodeInput(DuelNet.encodeInput(packet)) :: DuelNet.InputPacket)
		p.seq += n
		count -= n
	end
end

local function cutAt(duel: any, kind: string, seq: number)
	local actions = duel.pilots[1].actions
	actions[seq] = actions[seq] or {}
	actions[seq].throw = true
	local up = seq + (if kind == "Quick" then 1 else 55)
	actions[up] = actions[up] or {}
	actions[up].primaryUp = true
end

local function run(duel: any, frames: number, after: (() -> ())?)
	for _ = 1, frames do
		for _, p in duel.pilots do
			send(duel, p, 2)
		end
		duel.session:step(FRAME)
		duel.session:drain()
		if after then
			after()
		end
	end
end

-- Run with every blade the hit test receives handed to `seen` (the last blade of the call is the pose at this tick's angle).
local function hooked(seen: ({ any }) -> (), body: () -> ())
	local original = Strike.firstContact;
	(Strike :: any).firstContact = function(scene: any, blades: any)
		seen(blades)
		return original(scene, blades)
	end
	local ok, err = pcall(body);
	(Strike :: any).firstContact = original
	if not ok then
		error(err, 0)
	end
end

-- ---------------------------------------------------------------------------------------------------------
-- Measurements over one cut

type Measure = {
	ticks: number, -- active sweeps compared
	grip: number, -- worst drawn-vs-swept grip and tip
	tip: number,
	upper: number, -- worst segment length errors
	fore: number,
	wristJoint: number, -- worst wrist-to-hand joint gap
	hilt: number, -- worst grip-to-hand offset error
	shoulderGap: number, -- worst resolved shoulder vs combatShoulder
	clear: number, -- smallest hand-to-forearm angle
	reach: number, -- greatest wrist reach fraction
	boxes: number, -- worst holding-arm hit box centre vs the resolved chain
	atGrip: number, -- gap at the sample nearest 57% of Active
	atTip: number,
	wireGrip: number,
	wireTip: number,
	midReach: number,
}

local function armOf(m: Measure, pose: any, shoulder: any)
	local offset = Tuning.Arm.GripOffset
	local side = pose.side
	local onHilt = pose.handCenter + pose.handRight * (offset.X * side) + pose.handUp * offset.Y + pose.handBack * offset.Z
	m.hilt = math.max(m.hilt, (onHilt - pose.grip).Magnitude)
	m.upper = math.max(m.upper, math.abs((pose.elbow - pose.shoulder).Magnitude - UPPER))
	m.fore = math.max(m.fore, math.abs((pose.wrist - pose.elbow).Magnitude - FORE))
	m.wristJoint = math.max(m.wristJoint, (pose.handCenter + pose.handUp * (Rig.HandSize.Y * 0.5) - pose.wrist).Magnitude)
	m.shoulderGap = math.max(m.shoulderGap, (pose.shoulder - shoulder).Magnitude)
	local forearm = pose.wrist - pose.elbow
	m.clear = math.min(m.clear, math.acos(math.clamp(pose.handUp:Dot(forearm.Unit), -1, 1)))
	m.reach = math.max(m.reach, (pose.wrist - pose.shoulder).Magnitude / ARM)
end

-- One cut by A with B far away; `setup` shapes A's movement and aim. Every Active sweep is compared with the drawn sword.
local function measure(kind: string, side: number, pitch: number, setup: ((any) -> ())?): Measure
	local duel = newDuel(0, 20, 25, -25, pitch, side < 0, false)
	if setup then
		setup(duel)
	end
	cutAt(duel, kind, 20)
	local m: Measure = {
		ticks = 0,
		grip = 0,
		tip = 0,
		upper = 0,
		fore = 0,
		wristJoint = 0,
		hilt = 0,
		shoulderGap = 0,
		clear = math.huge,
		reach = 0,
		boxes = 0,
		atGrip = -1,
		atTip = -1,
		wireGrip = -1,
		wireTip = -1,
		midReach = 0,
	}
	local swing = duel.a.swing
	local nearest = math.huge
	hooked(function(blades)
		local progress = swing:activeProgress()
		if progress == nil then
			return
		end
		local state = duel.a.controller:getState()
		local view = drawn(swing, state)
		local swept = blades[#blades]
		local grip, tip = (view.grip - swept.grip).Magnitude, (view.tip - swept.tip).Magnitude
		m.ticks += 1
		m.grip, m.tip = math.max(m.grip, grip), math.max(m.tip, tip)
		armOf(m, view, combatShoulder(state, swing.aim, view.side))
		local gap = math.abs(progress - 0.57)
		if gap < nearest then
			nearest = gap
			m.atGrip, m.atTip = grip, tip
			m.midReach = (view.wrist - view.shoulder).Magnitude / ARM
			-- The same sword as a client draws it from the pose packet (quantization included).
			local packet = DuelNet.decodePose(DuelNet.encodePose(1, duel.session:poseSources(), duel.session:poseItems())) :: DuelNet.Pose
			local other = packet.fighters[1] :: any
			local client = Swing.new(nil)
			client:restore(other.swing)
			local seen = drawn(client, other)
			m.wireGrip = (seen.grip - swept.grip).Magnitude
			m.wireTip = (seen.tip - swept.tip).Magnitude
		end
	end, function()
		run(duel, 100, function()
			local state = duel.a.controller:getState()
			local view = drawn(swing, state)
			if view == nil then
				return
			end
			armOf(m, view, combatShoulder(state, swing.aim, view.side))
			-- The holding arm's hit boxes follow the same chain (at full swing weight).
			if swing.phase == "Active" then
				local hand = if view.side < 0 then "Left" else "Right"
				for _, box in duel.session:bodyBoxes(1) do
					local want = if box.name == hand .. "UpperArm"
						then (view.shoulder + view.elbow) * 0.5
						elseif box.name == hand .. "ForeArm" then (view.elbow + view.wrist) * 0.5
						elseif box.name == hand .. "Hand" then view.handCenter
						else nil
					if want then
						m.boxes = math.max(m.boxes, (box.center - want).Magnitude)
					end
				end
			end
		end)
	end)
	return m
end

local VARIANTS: { { name: string, setup: (any) -> () } } = {
	{ name = "standing", setup = function(_) end },
	{
		name = "sprinting (lean)",
		setup = function(duel)
			duel.pilots[1].sprint = true
			duel.pilots[1].move = function(seq: number)
				return if seq >= 5 then NORTH else NONE
			end
		end,
	},
	{
		name = "starting and reversing (accel)",
		setup = function(duel)
			duel.pilots[1].move = function(seq: number)
				if seq < 20 then
					return NONE
				end
				return Vector3.new(if (seq // 20) % 2 == 0 then 1 else -1, 0, 0)
			end
		end,
	},
	{
		name = "turning (twist and bank)",
		setup = function(duel)
			duel.pilots[1].move = function(seq: number)
				return if seq >= 5 then NORTH else NONE
			end
			duel.pilots[1].aim = function(seq: number)
				local yaw = math.max(0, seq - 20) * 0.03
				return Vector3.new(-math.sin(yaw), 0, -math.cos(yaw))
			end
		end,
	},
	{
		name = "aim yawed 80 degrees off the facing",
		setup = function(duel)
			duel.pilots[1].aim = function(seq: number)
				local yaw = if seq >= 15 then math.rad(80) else 0
				return Vector3.new(-math.sin(yaw), 0, -math.cos(yaw))
			end
		end,
	},
}

local KINDS = { "Quick", "Committed" }
local PITCHES = { 1.2, 0, -1.2 }

-- The whole matrix is measured once.
local matrix: { { label: string, kind: string, pitch: number, variant: string, m: Measure } }? = nil
local function all(): { { label: string, kind: string, pitch: number, variant: string, m: Measure } }
	implemented()
	local cached = matrix
	if cached then
		return cached
	end
	local out = {}
	for _, variant in VARIANTS do
		for _, side in { -1, 1 } do
			for _, kind in KINDS do
				for _, pitch in PITCHES do
					local label = string.format("%s %s pitch %+.1f, %s", if side < 0 then "left" else "right", kind, pitch, variant.name)
					local m = measure(kind, side, pitch, variant.setup)
					table.insert(out, { label = label, kind = kind, pitch = pitch, variant = variant.name, m = m })
				end
			end
		end
	end
	matrix = out
	return out
end

local function worst(field: string, smallest: boolean?): (number, string)
	local value, at = if smallest then math.huge else -math.huge, ""
	for _, row in all() do
		local x = (row.m :: any)[field]
		if (smallest and x < value) or (not smallest and x > value) then
			value, at = x, row.label
		end
	end
	return value, at
end

local function atMost(field: string, limit: number, what: string)
	local value, label = worst(field)
	T.note(string.format("swingsync worst %s %.6f (%s), limit %.6f", what, value, label, limit))
	T.check(value <= limit, string.format("%s %.4f > %.4f: %s", what, value, limit, label))
end

-- ---------------------------------------------------------------------------------------------------------

T.test("swingsync: repro closed (left, committed, +1.20, 57% of Active): drawn grip and tip are the swept ones", function()
	implemented()
	local m = measure("Committed", -1, 1.2)
	T.check(m.ticks > 5, "the cut was swept: " .. m.ticks)
	T.note(
		string.format(
			"swingsync repro: grip %.6f tip %.6f studs at 57%% (before: 0.3853); via the pose packet grip %.5f tip %.5f; wrist reach %.3f",
			m.atGrip,
			m.atTip,
			m.wireGrip,
			m.wireTip,
			m.midReach
		)
	)
	T.check(m.atGrip <= GRIP_TOLERANCE and m.atTip <= GRIP_TOLERANCE, string.format("grip %.4f tip %.4f", m.atGrip, m.atTip))
	T.check(m.wireGrip >= 0 and m.wireGrip <= GRIP_TOLERANCE and m.wireTip <= GRIP_TOLERANCE, "as the client decodes it")
end)

T.test("swingsync: drawn equals swept for both hands, quick and committed, steep aim, lean and turn", function()
	for _, row in all() do
		T.check(row.m.ticks > 5, row.label .. ": swept ticks " .. row.m.ticks)
	end
	T.note("swingsync matrix: " .. #all() .. " cuts")
	atMost("grip", GRIP_TOLERANCE, "grip gap")
	atMost("tip", GRIP_TOLERANCE, "tip gap")
	atMost("wireGrip", GRIP_TOLERANCE, "grip gap via the pose packet")
	atMost("wireTip", GRIP_TOLERANCE, "tip gap via the pose packet")
end)

T.test("swingsync: the solved arm keeps its lengths, starts at the combat shoulder, and the hand is on the hilt", function()
	atMost("upper", 1e-4, "upper arm length error")
	atMost("fore", 1e-4, "forearm length error")
	atMost("wristJoint", 1e-4, "wrist-to-hand gap")
	atMost("hilt", 1e-4, "grip off the hand")
	atMost("shoulderGap", 1e-4, "resolved shoulder off the combat shoulder")
end)

T.test("swingsync: the holding arm's hit boxes are posed on the solved chain", function()
	atMost("boxes", 0.01, "arm box centre off the chain")
end)

T.test("swingsync: the hand keeps clear of the forearm", function()
	local value, label = worst("clear", true)
	T.note(string.format("swingsync smallest hand clearance %.4f rad (%s), HandClear %.4f", value, label, HANDCLEAR))
	for _, pitch in PITCHES do
		local low = math.huge
		for _, row in all() do
			if row.pitch == pitch then
				low = math.min(low, row.m.clear)
			end
		end
		T.note(string.format("swingsync smallest hand clearance at pitch %+.1f: %.4f rad", pitch, low))
	end
	-- HandClear is where the hand starts to roll about the blade, not a floor: with the hand on the sword, a
	-- rule that held it everywhere would have to flip sides (a hand that jumps). The floor is what the
	-- continuous roll leaves on the steepest committed cut (0.170); bladecontinuity bounds how often.
	T.check(value >= CLEAR_FLOOR, string.format("hand clearance %.4f < %.4f: %s", value, CLEAR_FLOOR, label))
end)

T.test("swingsync: the wrist is never stretched past MaxArmReach", function()
	atMost("reach", Tuning.Swing.MaxArmReach + 1e-3, "wrist reach fraction")
end)

T.test("swingsync: the arm is near-extended mid-cut at a level aim", function()
	local failed = {}
	for _, row in all() do
		if row.pitch == 0 and row.variant == "standing" then
			local need = if row.kind == "Quick" then 0.84 else 0.80
			T.note(string.format("swingsync mid-Active wrist reach %.3f, need %.2f (%s)", row.m.midReach, need, row.label))
			if row.m.midReach < need then
				table.insert(failed, string.format("%.3f < %.2f: %s", row.m.midReach, need, row.label))
			end
		end
	end
	T.check(#failed == 0, table.concat(failed, "; "))
end)

-- ---------------------------------------------------------------------------------------------------------
-- Contacts

-- One cut by A at a standing B. `late` > 0: B's records are held back that many frames, so the verdict is deferred.
local function contact(
	ax: number,
	az: number,
	bx: number,
	bz: number,
	kind: string,
	pitch: number,
	left: boolean?,
	late: number?,
	pauseAt: number?
): any
	local duel = newDuel(ax, az, bx, bz, pitch, left, true)
	cutAt(duel, kind, 20)
	local held = late or 0
	local from = pauseAt or 14 -- the frame B stops sending
	for f = 1, 150 do
		for index, p in duel.pilots do
			if held > 0 and index == 2 and f >= from and f < from + held then
				continue
			end
			send(duel, p, if held > 0 and index == 2 and f == from + held then 2 * (held + 1) else 2)
		end
		duel.session:step(FRAME)
		duel.session:drain()
	end
	local hit = duel.session.hits[1]
	local record: any = duel.a.swing.hit
	return {
		hit = hit,
		along = if record then record.along else nil,
		angle = if record then record.angle else nil,
		count = #duel.session.hits,
	}
end

local function describe(hit: any): string
	if hit == nil then
		return "no hit"
	end
	return string.format("%s/%s %s %s on %d (%s)", tostring(hit.region), hit.part, hit.result, hit.cut, hit.target, hit.verdict)
end

local function kindsFor(left: boolean): { string }
	return if left then { "Quick" } else KINDS -- the injured left grip makes quick cuts only
end

T.test("swingsync: high and low cuts still reach the head and the legs", function()
	implemented()
	for _, left in { false, true } do
		for _, kind in kindsFor(left) do
			local high = contact(-6.5, -3.5, -6.5, -7.5, kind, 0.5, left)
			local low = contact(-6.5, -3.5, -6.5, -7.5, kind, -1.2, left)
			T.note(
				string.format(
					"swingsync %s %s: high %s | low %s",
					if left then "left" else "right",
					kind,
					describe(high.hit),
					describe(low.hit)
				)
			)
			T.check(high.hit ~= nil and high.hit.region == "Head", "high: " .. describe(high.hit))
			T.check(low.hit ~= nil and string.find(tostring(low.hit.region), "Leg") ~= nil, "low: " .. describe(low.hit))
		end
	end
end)

T.test("swingsync: a hilt hit deals zero damage", function()
	implemented()
	for _, left in { false, true } do
		for _, kind in kindsFor(left) do
			local c = contact(-6.5, -3.5, -6.5, -5.0, kind, 0.2, left)
			T.check(c.hit ~= nil and c.hit.result == "hilt" and c.count == 1, kind .. ": a hilt: " .. describe(c.hit))
			T.check(c.hit.damage == nil or c.hit.damage.dealt == 0, kind .. ": no damage")
		end
	end
end)

T.test("swingsync: the crate is hit before the body", function()
	implemented()
	for _, left in { false, true } do
		for _, kind in kindsFor(left) do
			local c = contact(0, 4.2, 0, -1.8, kind, -1.4, left)
			T.check(
				c.hit ~= nil and c.hit.part == "Crate" and c.hit.target == 0 and c.count == 1,
				string.format("%s left=%s: %s", kind, tostring(left), describe(c.hit))
			)
			T.check(c.hit.damage == nil, "no damage through cover")
		end
	end
end)

T.test("swingsync: immediate and deferred sweeps give the same contact (1e-6)", function()
	implemented()
	local setups = {
		{ 0, 4.2, 0, -1.8, -1.4 }, -- cover
		{ -6.5, -3.5, -6.5, -5.0, 0.2 }, -- hilt
		{ -6.5, -3.5, -6.5, -7.0, 0.3 }, -- blade
		{ -6.5, -3.5, -6.5, -7.0, 1.2 }, -- steep
	}
	for _, s in setups do
		for _, left in { false, true } do
			for _, kind in kindsFor(left) do
				local now = contact(s[1], s[2], s[3], s[4], kind, s[5], left)
				local label = string.format("%s left=%s pitch %.1f", kind, tostring(left), s[5])
				if now.hit == nil then
					T.note("swingsync deferred " .. label .. ": no contact")
				end
				local deferred = false
				for _, late in { 20, 30, 45 } do
					local pause = if now.hit then math.floor(now.hit.time / FRAME) - 6 else 14 -- just before the contact
					local after = contact(s[1], s[2], s[3], s[4], kind, s[5], left, late, pause)
					T.check((after.hit == nil) == (now.hit == nil), label .. ": hit or miss alike: " .. describe(after.hit))
					if now.hit == nil then
						continue
					end
					deferred = deferred or after.hit.verdict == "deferred"
					T.check(
						after.hit.part == now.hit.part and after.hit.result == now.hit.result and after.count == 1,
						label .. ": " .. describe(after.hit) .. " vs " .. describe(now.hit)
					)
					T.check(
						(after.hit.point - now.hit.point).Magnitude <= 1e-6,
						string.format("%s late %d: point gap %.7f", label, late, (after.hit.point - now.hit.point).Magnitude)
					)
					T.check(
						math.abs(after.along - now.along) <= 1e-6 and math.abs(after.angle - now.angle) <= 1e-6,
						label .. ": along/angle"
					)
				end
				T.check(now.hit == nil or deferred, label .. ": at least one late delivery was judged deferred")
			end
		end
	end
end)

T.test("swingsync: a stored sweep replayed after the fighter has moved gives the same contact", function()
	implemented()
	for _, side in { -1, 1 } do
		local duel = newDuel(0, 20, 25, -25, 1.2, side < 0, false)
		duel.pilots[1].move = function(seq: number)
			return if seq >= 5 then NORTH else NONE
		end
		cutAt(duel, "Committed", 20)
		local swing = duel.a.swing
		local stored: any, first: any, scene: any = nil, nil, nil
		local original = (Swing :: any).request;
		(Swing :: any).request = function(self: any, ...)
			local request = original(self, ...)
			local progress = self:activeProgress()
			if self == swing and stored == nil and progress ~= nil and progress >= 0.55 then
				stored = request
				-- A small box on the middle of the swept blade, so the sweep has something to meet.
				local view = drawn(self, duel.a.controller:getState())
				local box = (require(Shared.PracticeTarget) :: any).box(
					"Torso",
					"Torso",
					view.grip:Lerp(view.tip, 0.6),
					Vector3.new(1, 0, 0),
					Vector3.new(0, 1, 0),
					Vector3.new(0.3, 0.3, 0.3)
				)
				scene = { boxes = { box }, target = nil, removed = {} }
				first = Swing.contact(request, scene)
			end
			return request
		end
		local ok, err = pcall(run, duel, 80);
		(Swing :: any).request = original
		T.check(ok, tostring(err))
		T.check(stored ~= nil and first ~= nil, "captured a sweep that meets the box")
		T.check(stored.shoulder ~= nil and stored.fromShoulder ~= nil, "the sweep stores shoulder and fromShoulder")
		-- Offsets from the waist: a shoulder, not a world position.
		T.check(stored.shoulder.Magnitude < 5 and stored.fromShoulder.Magnitude < 5, "stored as offsets from the waist")
		local before = duel.a.controller:getState().position
		duel.pilots[1].aim = function(_: number)
			return SOUTH
		end
		duel.pilots[1].pitch = -1.2
		run(duel, 60)
		T.check((duel.a.controller:getState().position - before).Magnitude > 1, "the fighter moved on")
		local again = Swing.contact(stored, scene) :: any
		T.check(again ~= nil, "the replay meets it")
		T.check(
			(again.point - first.point).Magnitude <= 1e-9 and again.along == first.along and again.angle == first.angle,
			"identical replay"
		)
	end
end)
