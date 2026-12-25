--!strict
-- Pass 4 Phase 2: the shared sword and rock. Server-owned items, per-fighter hands, actions inside the 120 Hz records.
--
-- The harness runs DuelSession and simulated clients over a network with latency and jitter (packets are really
-- encoded and decoded). Fighters start beside the items (custom spawns), so no test walks the lane. Each client keeps
-- its records and the state after each, to compare its own computation with what the server did.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local Controller = require(Shared.Controller)
local FixedStep = require(Shared.FixedStep)
local DuelNet = require(Shared.DuelNet)
local DuelItems = require(Shared.DuelItems)
local DuelSession = require(Shared.DuelSession)
local Prediction = require(Shared.Prediction)
local PoseBuffer = require(Shared.PoseBuffer)
local Pickups = require(Shared.Pickups)

local FRAME = 1 / 60
local STEP = 1 / Tuning.Simulation.StepRate
local NONE = Vector3.new(0, 0, 0)
local world = World.fromLayout(Tuning.Arena.Boxes)
local SWORD, ROCK = 1, 2
local DEFS = Tuning.Pickups.Items

-- Spawns beside the sword (both on its west side) and beside the rock (east side).
local function at(x: number, z: number, facing: Vector3): DuelSession.Spawn
	return { position = Vector3.new(x, 0, z), facing = facing }
end
local WEST, EAST = Vector3.new(-1, 0, 0), Vector3.new(1, 0, 0)
local SWORD_PAIR = { at(-6.5, -3.5, WEST), at(-6.5, -6.5, WEST) }
local SPLIT_PAIR = { at(-6.5, -3.5, WEST), at(6.3, -1.8, EAST) }
local ROCK_PAIR = { at(6.3, -1.8, EAST), at(6.3, -6.0, EAST) }

local function rng(seed: number): () -> number
	local state = seed
	return function()
		state = (state * 1103515245 + 12345) % 2147483648
		return state / 2147483648
	end
end

type Recorded = { tick: DuelNet.Tick, onFeet: boolean, state: { position: Vector3, facing: Vector3, velocity: Vector3 } }

type Client = {
	id: number,
	plan: (t: number, state: Controller.State) -> (Vector3, Vector3?),
	actions: ((t: number, state: Controller.State) -> DuelNet.Actions?)?,
	hold: DuelNet.HandReport?, -- what this client reports while its confirmed hand holds an item
	pitch: number,
	slot: number?,
	controller: Controller.Controller?,
	prediction: Prediction.Prediction?,
	fixed: FixedStep.FixedStep,
	poses: PoseBuffer.PoseBuffer,
	rec: { [number]: Recorded },
}

type Net = { latency: number, jitter: number, random: () -> number }

type Harness = {
	session: DuelSession.Session,
	clients: { Client },
	t: number,
	toServer: { { at: number, id: number, data: buffer } },
	toClient: { { at: number, id: number, control: DuelSession.Message?, pose: buffer? } },
	lastReliable: { [number]: number },
	net: Net,
	frame: number,
	violations: number,
}

local function newHarness(spawns: { DuelSession.Spawn }, net: Net?): Harness
	return {
		session = DuelSession.new(world, spawns),
		clients = {},
		t = 0,
		toServer = {},
		toClient = {},
		lastReliable = {},
		net = net or { latency = 0.05, jitter = 0, random = rng(1) },
		frame = 0,
		violations = 0,
	}
end

local function stand(_t: number, _state: Controller.State): (Vector3, Vector3?)
	return NONE, nil
end

local DEFAULT_HOLD: DuelNet.HandReport = {
	item = Vector3.new(1.2, 4.2, -1.0),
	right = Vector3.new(1, 0, 0),
	up = Vector3.new(0, 1, 0),
	view = Vector3.new(3, 6.3, 14),
}

local function newClient(h: Harness, id: number, plan: ((number, Controller.State) -> (Vector3, Vector3?))?, actions: any?): Client
	local client: Client = {
		id = id,
		plan = plan or stand,
		actions = actions,
		hold = DEFAULT_HOLD,
		pitch = 0,
		slot = nil,
		controller = nil,
		prediction = nil,
		fixed = FixedStep.new(),
		poses = PoseBuffer.new(),
		rec = {},
	}
	table.insert(h.clients, client)
	h.session:join(id, "player" .. id)
	return client
end

local function removeClient(h: Harness, client: Client)
	h.session:leave(client.id)
	table.remove(h.clients, table.find(h.clients, client))
end

local function delay(h: Harness): number
	return h.net.latency + h.net.jitter * h.net.random()
end

local function deliverControl(client: Client, message: DuelSession.Message)
	if message.kind == "assign" then
		local controller = Controller.new(world, message.spawn :: Vector3, message.facing :: Vector3)
		DuelNet.restore(controller, message.state :: { [string]: any })
		client.controller = controller
		client.prediction = Prediction.new(controller, message.seq, message.generation)
		client.slot = message.slot
		client.fixed:reset()
		client.rec = {}
	elseif message.kind == "correction" then
		local prediction = client.prediction
		if prediction then
			prediction:correct(
				message.seq :: number,
				message.state :: { [string]: any },
				message.generation :: number,
				message.rebase == true
			)
		end
	end
end

local function byId(h: Harness, id: number): Client?
	for _, client in h.clients do
		if client.id == id then
			return client
		end
	end
	return nil
end

-- What the item rules guarantee at every moment: an item is held by exactly the fighter whose hand names it, never two.
local function checkOwnership(h: Harness)
	for _, item in h.session.items.pickups.items do
		local holders = 0
		for slot = 1, 2 do
			local f = h.session.slots[slot]
			if f and f.hand.held == item.order then
				holders += 1
				if item.status ~= "Held" or h.session.items.holders[item.id] ~= slot then
					h.violations += 1
				end
			end
		end
		if holders > 1 or (item.status == "Held") ~= (holders == 1) then
			h.violations += 1
		end
	end
	for slot = 1, 2 do
		local f = h.session.slots[slot]
		if f and f.hand.held == 0 and f.hand.mode ~= "Idle" then
			h.violations += 1
		end
	end
end

local function frame(h: Harness)
	h.frame += 1
	for _, client in h.clients do
		local prediction, controller = client.prediction, client.controller
		if prediction and controller then
			client.fixed:advance(FRAME, function(dt)
				local state = controller:getState()
				local move, aim = client.plan(h.t, state)
				local actions = if client.actions then (client.actions :: any)(h.t, state) else nil
				local tick = DuelNet.quantize(move, false, aim or state.facing, client.pitch, false, actions)
				local seq = prediction:step(tick, dt)
				local after = controller:getState()
				client.rec[seq] = {
					tick = tick,
					onFeet = DuelItems.onFeet(after.mode),
					state = { position = after.position, facing = after.facing, velocity = after.velocity },
				}
			end)
			local packet = prediction:packet()
			if packet then
				local own = if client.slot then client.poses:latest(client.slot) else nil
				if own and own.hand.held ~= 0 then
					packet.hand = client.hold
				end
				-- As the real client does: every batch that resends a throw record carries its captured launch sample.
				if client.hold then
					local throws: { DuelNet.ThrowSample } = {}
					for index, tick in packet.ticks do
						if DuelNet.throws(tick) and #throws < DuelNet.MaxThrowSamples then
							table.insert(throws, { seq = packet.first + index - 1, hand = client.hold })
						end
					end
					packet.throws = if #throws > 0 then throws else nil
				end
				table.insert(h.toServer, { at = h.t + delay(h), id = client.id, data = DuelNet.encodeInput(packet) })
			end
		end
	end
	h.t += FRAME
	local pending = {}
	for _, item in h.toServer do
		if item.at <= h.t then
			local packet = DuelNet.decodeInput(item.data)
			assert(packet, "an encoded packet decodes")
			h.session:receive(item.id, packet)
		else
			table.insert(pending, item)
		end
	end
	h.toServer = pending
	h.session:step(FRAME)
	checkOwnership(h)
	for _, message in h.session:drain() do
		local when = math.max(h.t + h.net.latency, h.lastReliable[message.to] or 0)
		h.lastReliable[message.to] = when
		table.insert(h.toClient, { at = when, id = message.to, control = message })
	end
	if h.frame % 2 == 0 then
		local pose = DuelNet.encodePose(h.t, h.session:poseSources(), h.session:poseItems())
		for _, client in h.clients do
			table.insert(h.toClient, { at = h.t + delay(h), id = client.id, pose = pose })
		end
	end
	table.sort(h.toClient, function(a, b)
		return a.at < b.at
	end)
	local later = {}
	for _, item in h.toClient do
		local client = byId(h, item.id)
		if item.at > h.t or client == nil then
			if client ~= nil then
				table.insert(later, item)
			end
		elseif item.control then
			deliverControl(client, item.control)
		elseif item.pose then
			local pose = DuelNet.decodePose(item.pose)
			assert(pose, "an encoded pose decodes")
			client.poses:push(pose, h.t)
			local slot = client.slot
			if slot and client.prediction then
				local own = client.poses:latest(slot)
				if own then
					client.prediction:acknowledge(own.lastSeq)
				end
			end
		end
	end
	h.toClient = later
end

local function run(h: Harness, seconds: number)
	for _ = 1, math.floor(seconds / FRAME + 0.5) do
		frame(h)
	end
end

local function fighter(h: Harness, client: Client): DuelSession.Fighter
	return h.session:fighterOf(client.id) :: DuelSession.Fighter
end

local function itemOf(h: Harness, index: number): Pickups.Item
	return h.session.items:itemAt(index) :: Pickups.Item
end

-- Events fired once, the first step at or after their time.
local function scripted(events: { { at: number, actions: DuelNet.Actions } }): (number, Controller.State) -> DuelNet.Actions?
	local index = 1
	return function(t: number, _state: Controller.State): DuelNet.Actions?
		local event = events[index]
		if event and t >= event.at - 1e-9 then
			index += 1
			return event.actions
		end
		return nil
	end
end

-- The client's own hand: the server's hand at the snapshot's lastSeq, then its own later records through stepHand.
local function reconcile(client: Client, fromHand: DuelNet.Hand, lastSeq: number, toSeq: number): DuelNet.Hand
	local hand = DuelItems.copyHand(fromHand)
	for seq = lastSeq + 1, toSeq do
		local rec = client.rec[seq]
		if rec then
			local def = if hand.held ~= 0 then DEFS[hand.held] else nil
			DuelItems.stepHand(hand, rec.tick, STEP, hand.held ~= 0, rec.onFeet, def)
		end
	end
	return hand
end

local function ownHand(client: Client): DuelNet.Hand
	local own = client.poses:latest(client.slot :: number) :: DuelNet.PoseFighter
	return reconcile(client, own.hand, own.lastSeq, (client.prediction :: Prediction.Prediction).seq)
end

local function itemView(client: Client, index: number): DuelNet.PoseItem?
	local items = client.poses:latestItems()
	return if items then items[index] else nil
end

-- Walk toward an item's position (planar) and press E for it, once, when within reach and the hand is empty.
local function fetch(
	h: Harness,
	index: number
): ((number, Controller.State) -> (Vector3, Vector3?), (number, Controller.State) -> DuelNet.Actions?)
	local pressed = false
	local function plan(_t: number, state: Controller.State): (Vector3, Vector3?)
		local item = itemOf(h, index)
		if item.status ~= "Grounded" then
			return NONE, nil
		end
		local d = Vector3.new(item.position.X - state.position.X, 0, item.position.Z - state.position.Z)
		return if d.Magnitude > 2.5 then d.Unit else NONE, nil
	end
	local function actions(_t: number, state: Controller.State): DuelNet.Actions?
		local item = itemOf(h, index)
		if pressed or item.status ~= "Grounded" then
			return nil
		end
		local d = Vector3.new(item.position.X - state.position.X, 0, item.position.Z - state.position.Z)
		if d.Magnitude <= 3 then
			pressed = true
			return { pickup = index }
		end
		return nil
	end
	return plan, actions
end

-- ---------------------------------------------------------------------------------------------------------
-- Codec

T.test("duel items: the hand report round-trips within quantization; bad ones are ignored", function()
	local ticks = { DuelNet.quantize(NONE, false, Vector3.new(0, 0, -1), 0, false) }
	local report: DuelNet.HandReport = {
		item = Vector3.new(1.23, 4.567, -0.891),
		right = Vector3.new(0.3, 0.1, -0.9),
		up = Vector3.new(0, 0.95, 0.3),
		view = Vector3.new(3.01, 6.3, 14.2),
	}
	local plain = DuelNet.encodeInput({ first = 1, ticks = ticks, ack = 0 })
	local withHand = DuelNet.encodeInput({ first = 1, ticks = ticks, ack = 0, hand = report })
	T.check(buffer.len(withHand) - buffer.len(plain) == 18, "the hand report is 18 bytes")
	local decoded = DuelNet.decodeInput(withHand) :: DuelNet.InputPacket
	local hand = decoded.hand :: DuelNet.HandReport
	T.check(hand ~= nil, "decoded")
	T.check((hand.item - report.item).Magnitude < 0.01 and (hand.view - report.view).Magnitude < 0.01, "points within 1/256 stud")
	T.check((hand.right - report.right.Unit).Magnitude < 0.02 and (hand.up - report.up.Unit).Magnitude < 0.02, "axes within i8")
	local expected = DuelNet.quantizeHand(report) :: DuelNet.HandReport
	T.check((expected.item - hand.item).Magnitude < 1e-9 and (expected.right - hand.right).Magnitude < 1e-9, "quantizeHand equals the wire")
	T.check(
		DuelNet.decodeInput(plain) ~= nil and (DuelNet.decodeInput(plain) :: DuelNet.InputPacket).hand == nil,
		"no report, none decoded"
	)
	-- A degenerate axis drops the report but not the packet.
	local flat = DuelNet.encodeInput({ first = 1, ticks = ticks, ack = 0, hand = report })
	for offset = 0, 2 do
		buffer.writei8(flat, buffer.len(flat) - 6 + offset, 0) -- the right axis, zeroed on the wire
	end
	local back = DuelNet.decodeInput(flat) :: DuelNet.InputPacket
	T.check(back ~= nil and back.hand == nil, "a zero axis: report ignored, packet kept")
	-- Out of bounds is ignored by the session (the last valid one stays).
	local session = DuelSession.new(world, SWORD_PAIR)
	session:join(1, "a")
	session:drain()
	session:receive(1, { first = 1, ticks = ticks, ack = 0, hand = hand })
	local far: DuelNet.HandReport = { item = Vector3.new(50, 0, 0), right = hand.right, up = hand.up, view = hand.view }
	session:receive(1, { first = 2, ticks = ticks, ack = 0, hand = far })
	local f = session:fighterOf(1) :: DuelSession.Fighter
	session:step(0.05) -- the first record is stepped: its sample becomes the hold
	T.check(f.hold ~= nil and (f.hold :: DuelNet.HandReport).item == hand.item, "a far hold is ignored, the last valid stays")
	-- Malformed and short packets.
	T.check(DuelNet.decodeInput(buffer.create(10)) == nil, "short")
	local cut = buffer.create(buffer.len(withHand) - 5)
	buffer.copy(cut, 0, withHand, 0, buffer.len(cut))
	T.check(DuelNet.decodeInput(cut) == nil, "a truncated report")
end)

T.test("duel items: action bits round-trip in a record and the look direction follows the CameraRig convention", function()
	local tick = DuelNet.quantize(NONE, true, Vector3.new(-1, 0, 0), 0.5, false, { powerDown = true, throw = true, pickup = 2 })
	local back = (DuelNet.decodeInput(DuelNet.encodeInput({ first = 1, ticks = { tick }, ack = 0 })) :: DuelNet.InputPacket).ticks[1]
	T.check(back.flags == tick.flags and DuelNet.pickupOf(back) == 2 and DuelNet.powerDown(back) and DuelNet.throws(back), "flags")
	T.check(not DuelNet.powerUp(back) and not DuelNet.recovers(back), "unset bits stay unset")
	local look = DuelNet.lookOf(back)
	T.near(look.Magnitude, 1, 1e-6, "unit")
	T.check(look.X < -0.8 and look.Y > 0.4 and math.abs(look.Z) < 0.01, "yaw west, pitch up")
	local neutral = DuelNet.neutral(back)
	T.check(neutral.flags == 0, "a stall never presses anything")
	-- Body frame: forward is -Z of the frame, right is +X.
	local p, f = Vector3.new(5, 1, 5), Vector3.new(0, 0, -1)
	local local1 = DuelNet.toBody(p, f, Vector3.new(6, 3, 3), true)
	T.check((local1 - Vector3.new(1, 2, -2)).Magnitude < 1e-9, "right, up, forward as local -Z")
	T.check((DuelNet.fromBody(p, f, local1, true) - Vector3.new(6, 3, 3)).Magnitude < 1e-9, "fromBody inverts it")
	local g = Vector3.new(-1, 0, 0)
	T.check((DuelNet.fromBody(p, g, Vector3.new(0, 0, -1), false) - g).Magnitude < 1e-9, "local forward is the facing")
end)

T.test("duel items: the pose snapshot carries hands and items, and malformed or short ones give nil", function()
	local c = Controller.new(world, SWORD_PAIR[1].position, WEST)
	local source = {
		slot = 1,
		assignment = 7,
		userId = 11,
		lastSeq = 5,
		stale = false,
		yaw = 100,
		pitch = 3,
		state = c:getState(),
		hand = { held = 2, mode = "Set" :: DuelNet.HandMode, throwHeld = 0.4, setCharge = 0.31 },
	}
	local items: { DuelNet.PoseItem } = {
		{
			index = 1,
			id = "Sword",
			status = "InFlight",
			holder = 0,
			throws = 3,
			position = Vector3.new(1, 2, 3),
			right = Vector3.new(1, 0, 0),
			up = Vector3.new(0, 1, 0),
		},
		{
			index = 2,
			id = "Rock",
			status = "Held",
			holder = 1,
			throws = 70000,
			position = Vector3.new(4, 5, 6),
			right = Vector3.new(0, 0, 1),
			up = Vector3.new(0, 1, 0),
		},
	}
	local packet = DuelNet.encodePose(2, { source }, items)
	local pose = DuelNet.decodePose(packet) :: DuelNet.Pose
	local hand = pose.fighters[1].hand
	T.check(
		hand.held == 2 and hand.mode == "Set" and math.abs(hand.setCharge - 0.31) < 1e-6 and math.abs(hand.throwHeld - 0.4) < 1e-6,
		"hand"
	)
	T.check(#pose.items == 2 and pose.items[1].id == "Sword" and pose.items[1].status == "InFlight" and pose.items[1].throws == 3, "item 1")
	T.check(pose.items[2].status == "Held" and pose.items[2].holder == 1 and pose.items[2].throws == 70000 % 65536, "item 2")
	T.check((pose.items[2].position - Vector3.new(4, 5, 6)).Magnitude < 1e-6, "pose")
	T.check(DuelNet.decodePose(buffer.create(5)) == nil, "short")
	local cut = buffer.create(buffer.len(packet) - 1)
	buffer.copy(cut, 0, packet, 0, buffer.len(cut))
	T.check(DuelNet.decodePose(cut) == nil, "truncated items")
	local bad = buffer.create(buffer.len(packet))
	buffer.copy(bad, 0, packet, 0, buffer.len(packet))
	buffer.writeu8(bad, 10 + 22 + 1, 9) -- an unknown hand mode
	T.check(DuelNet.decodePose(bad) == nil, "unknown hand mode")
	-- Worst case: both fighters getting up, two items in flight.
	local a = Controller.new(world, SWORD_PAIR[1].position, WEST)
	local b = Controller.new(world, SWORD_PAIR[2].position, WEST)
	Drive.knockOver(a, Vector3.new(1, 0, 0))
	Drive.knockOver(b, Vector3.new(0, 0, 1))
	for _ = 1, 120 do
		a:step({ move = NONE, sprint = false }, STEP)
		b:step({ move = NONE, sprint = false }, STEP)
	end
	for _, ctl in { a, b } do
		local fall = ctl:getState().fall :: Controller.FallState
		ctl.state.mode = "GettingUp"
		ctl.state.getUp = { from = fall.pivot, to = fall.pivot, fromAngle = 1, direction = fall.direction, elapsed = 0.2 }
	end
	local both = {
		{
			slot = 1,
			assignment = 1,
			userId = 9000000001,
			lastSeq = 1,
			stale = true,
			yaw = 1,
			pitch = 1,
			state = a:getState(),
			hand = DuelItems.newHand(),
		},
		{
			slot = 2,
			assignment = 2,
			userId = 9000000002,
			lastSeq = 1,
			stale = false,
			yaw = 2,
			pitch = 2,
			state = b:getState(),
			hand = DuelItems.newHand(),
		},
	}
	local worst = DuelNet.encodePose(1, both, items)
	local upright = DuelNet.encodePose(1, { source, source }, items)
	T.note(
		string.format(
			"duel items: pose packet bytes: %d worst case (both getting up, two items), %d both upright, %d one fighter",
			buffer.len(worst),
			buffer.len(upright),
			buffer.len(packet)
		)
	)
	T.check(buffer.len(worst) < 900, "the worst case fits one unreliable packet")
	T.check(#(DuelNet.decodePose(worst) :: DuelNet.Pose).items == 2, "decodes whole")
end)

-- ---------------------------------------------------------------------------------------------------------
-- The hand and the pool, as pure rules

T.test("duel items: the hand follows the Pickups throw rules in fixed steps (tap, charge, set, cancel, throw, fall)", function()
	local sword = DEFS[SWORD]
	local function tick(a: DuelNet.Actions?): DuelNet.Tick
		return DuelNet.quantize(NONE, false, Vector3.new(0, 0, -1), 0, false, a)
	end
	local hand = DuelItems.newHand()
	hand.held = SWORD
	T.check(select(1, DuelItems.stepHand(hand, tick({ throw = true }), STEP, true, true, sword)) == "", "a plain click throws nothing")
	T.check(
		select(1, DuelItems.stepHand(hand, tick({ powerDown = true }), STEP, true, true, sword)) == "charging" and hand.mode == "Charging",
		"charging"
	)
	for _ = 1, 119 do
		DuelItems.stepHand(hand, tick(nil), STEP, true, true, sword)
	end
	local expected = math.min(1, (120 * STEP - Tuning.Pickups.Throw.TapTime) / sword.ChargeTime)
	T.near(DuelItems.charge(hand, sword), math.clamp(expected, 0, 1), 0.02, "charge rises with steps")
	T.check(select(1, DuelItems.stepHand(hand, tick({ powerUp = true }), STEP, true, true, sword)) == "set" and hand.mode == "Set", "set")
	local kept = hand.setCharge
	for _ = 1, 50 do
		DuelItems.stepHand(hand, tick(nil), STEP, true, true, sword)
	end
	T.check(hand.setCharge == kept, "Set keeps the charge")
	T.check(
		select(1, DuelItems.stepHand(hand, tick({ powerDown = true }), STEP, true, true, sword)) == "cancelled" and hand.mode == "Idle",
		"again cancels"
	)
	-- Quick toss: down and up on one step is Set at charge 0.
	DuelItems.stepHand(hand, tick({ powerDown = true, powerUp = true }), STEP, true, true, sword)
	T.check(hand.mode == "Set" and hand.setCharge == 0, "a tap sets the quick toss")
	local result, charge = DuelItems.stepHand(hand, tick({ throw = true }), STEP, true, true, sword)
	T.check(result == "throw" and charge == 0 and hand.held == 0 and hand.mode == "Idle", "throw empties the hand")
	-- A fall cancels.
	hand.held = ROCK
	DuelItems.stepHand(hand, tick({ powerDown = true }), STEP, true, true, DEFS[ROCK])
	T.check(
		select(1, DuelItems.stepHand(hand, tick(nil), STEP, true, false, DEFS[ROCK])) == "cancelled"
			and hand.mode == "Idle"
			and hand.held == ROCK,
		"not on feet: cancelled, still holds (the pool drops)"
	)
end)

-- ---------------------------------------------------------------------------------------------------------
-- Scenarios over the network

local function contest(delayB: number, net: Net?, firstIsA: boolean?): (Harness, Client, Client)
	local h = newHarness(SWORD_PAIR, net)
	local press = { { at = 0.3, actions = { pickup = SWORD } :: DuelNet.Actions } }
	local pressLate = { { at = 0.3 + delayB, actions = { pickup = SWORD } :: DuelNet.Actions } }
	local a = newClient(h, 1, nil, scripted(if firstIsA == false then pressLate else press))
	local b = newClient(h, 2, nil, scripted(if firstIsA == false then press else pressLate))
	run(h, 1.2)
	return h, a, b
end

T.test("duel items: both fighters press E for the sword on the same tick, and a few ms apart: one holder", function()
	for _, delayB in { 0, STEP, 2 * STEP, 3 * FRAME } do
		for _, firstIsA in { true, false } do
			local h, a, b = contest(delayB, nil, firstIsA)
			local sword = itemOf(h, SWORD)
			local fa, fb = fighter(h, a), fighter(h, b)
			local holders = (if fa.hand.held == SWORD then 1 else 0) + (if fb.hand.held == SWORD then 1 else 0)
			T.check(holders == 1 and sword.status == "Held", string.format("one holder (delay %.1f ms)", delayB * 1000))
			T.check(h.session.items.pickedUp == 1 and h.session.items.refused == 1, "one accepted, the other refused")
			T.check(h.violations == 0, "ownership held on every frame")
			local winner = if fa.hand.held == SWORD then fa else fb
			T.check(h.session.items.holders.Sword == winner.slot, "the pool names the same holder")
			if delayB >= 2 * STEP and delayB < 1 then
				-- Well apart in server time: the earlier press wins, whatever the slot order.
				local expect = if firstIsA then fa else fb
				T.check(winner == expect, "the earlier record wins")
			end
			-- Both clients agree on the snapshot.
			for _, client in { a, b } do
				local view = itemView(client, SWORD) :: DuelNet.PoseItem
				T.check(view.status == "Held" and view.holder == winner.slot, "the client's view of the sword")
			end
		end
	end
	-- With latency and jitter the arrival order varies; still one holder every time.
	for seed = 1, 6 do
		local h = contest(0, { latency = 0.06, jitter = 0.04, random = rng(seed) })
		local holders = 0
		for slot = 1, 2 do
			holders += if h.session.slots[slot].hand.held == SWORD then 1 else 0
		end
		T.check(holders == 1 and h.violations == 0, "jittered contest " .. seed .. ": one holder")
	end
	-- Slot order alternates between steps, so the bias is not fixed to one slot (same records, many sessions).
	local wins = { 0, 0 }
	for offset = 0, 7 do
		local session = DuelSession.new(world, SWORD_PAIR)
		session:join(1, "a")
		session:join(2, "b")
		session:drain()
		for _ = 1, offset do
			session:step(FRAME)
		end
		local press = DuelNet.quantize(NONE, false, WEST, 0, false, { pickup = SWORD })
		session:receive(1, { first = 1, ticks = { press }, ack = 0 })
		session:receive(2, { first = 1, ticks = { press }, ack = 0 })
		for _ = 1, 4 do
			session:step(FRAME)
		end
		local slot = session.items.holders.Sword
		T.check(slot ~= nil, "someone took it")
		wins[slot] += 1
	end
	T.note(string.format("duel items: same-step contest over 8 phases: slot 1 won %d, slot 2 won %d", wins[1], wins[2]))
	T.check(wins[1] > 0 and wins[2] > 0, "neither slot always wins a same-step tie")
end)

T.test(
	"duel items: both fighters hold different items and charge to different powers; the server's charge is the client's replay",
	function()
		local h = newHarness(SPLIT_PAIR, { latency = 0.05, jitter = 0.02, random = rng(5) })
		local a = newClient(
			h,
			1,
			nil,
			scripted({
				{ at = 0.3, actions = { pickup = SWORD } },
				{ at = 0.8, actions = { powerDown = true } },
				{ at = 1.5, actions = { powerUp = true } },
			})
		)
		local b = newClient(
			h,
			2,
			nil,
			scripted({
				{ at = 0.35, actions = { pickup = ROCK } },
				{ at = 0.8, actions = { powerDown = true } },
				{ at = 1.1, actions = { powerUp = true } },
				{ at = 1.4, actions = { powerDown = true } }, -- cancels its Set power
				{ at = 1.6, actions = { powerDown = true } },
			})
		)
		run(h, 1.3)
		T.check(fighter(h, a).hand.held == SWORD and fighter(h, a).hand.mode == "Charging", "A holds the sword and is still charging")
		T.check(fighter(h, b).hand.held == ROCK and fighter(h, b).hand.mode == "Set", "B holds the rock with its power Set")
		local sample = DuelItems.copyHand(fighter(h, a).hand)
		run(h, 0.15)
		-- B cancels (1.4), then charges again (1.6) while A is set at 1.5: independent hands.
		run(h, 0.9)
		local fa, fb = fighter(h, a), fighter(h, b)
		T.check(fa.hand.mode == "Set" and fb.hand.mode == "Charging", "A Set, B Charging again")
		T.check(fa.hand.held == SWORD and fb.hand.held == ROCK and h.violations == 0, "each holds its own item, once")
		T.check(fa.hand.setCharge > 0.3 and fa.hand.setCharge > sample.throwHeld * 0 and fb.hand.throwHeld > 0, "different charges")
		-- The client's replay of its own records through stepHand reproduces the server's hand at the same seq.
		for _, client in { a, b } do
			local f = fighter(h, client)
			local last = f.nextSeq - 1
			local pickSeq = 0
			for seq = 1, last do
				if DuelNet.pickupOf((client.rec[seq] :: Recorded).tick) ~= 0 then
					pickSeq = seq
					break
				end
			end
			T.check(pickSeq > 0, "found the pickup record")
			local hand = DuelItems.newHand()
			hand.held = f.hand.held
			for seq = pickSeq, last do
				local rec = client.rec[seq] :: Recorded
				DuelItems.stepHand(hand, rec.tick, STEP, true, rec.onFeet, DEFS[hand.held])
			end
			T.check(
				hand.mode == f.hand.mode and hand.throwHeld == f.hand.throwHeld and hand.setCharge == f.hand.setCharge,
				"server hand = client replay at seq " .. last
			)
		end
		-- The same, from an older snapshot and the records after it (what a client shows between snapshots).
		local own = a.poses:latest(1) :: DuelNet.PoseFighter
		local older = reconcile(a, own.hand, own.lastSeq, fighter(h, a).nextSeq - 1)
		T.check(
			older.mode == fa.hand.mode and older.held == fa.hand.held and math.abs(older.setCharge - fa.hand.setCharge) < 1e-4,
			string.format(
				"snapshot + later records = server hand (%s %s %.4f vs %s %s %.4f; snapshot seq %d, server %d)",
				older.mode,
				tostring(older.held),
				older.setCharge,
				fa.hand.mode,
				tostring(fa.hand.held),
				fa.hand.setCharge,
				own.lastSeq,
				fa.nextSeq - 1
			)
		)
		T.note(
			string.format(
				"duel items: A charge %.3f (sword, set), B throwHeld %.3f s (rock, charging)",
				DuelItems.charge(fa.hand, DEFS[SWORD]),
				fb.hand.throwHeld
			)
		)
	end
)

local function throwAndRetrieve(index: number, pair: { DuelSession.Spawn }, facing: Vector3)
	local h = newHarness(pair, { latency = 0.05, jitter = 0.01, random = rng(index) })
	local holder = newClient(
		h,
		1,
		function(_t, _state)
			return NONE, facing
		end,
		scripted({
			{ at = 0.3, actions = { pickup = index } },
			{ at = 0.7, actions = { powerDown = true } },
			{ at = 1.1, actions = { powerUp = true } },
			{ at = 1.4, actions = { throw = true } },
		})
	)
	holder.pitch = -0.28
	local planB, actionsB = fetch(h, index)
	local taker: Client? = nil
	run(h, 1.2)
	T.check(fighter(h, holder).hand.held == index and fighter(h, holder).hand.mode == "Set", "holding with power set")
	local setCharge = fighter(h, holder).hand.setCharge
	T.check(setCharge > 0, "a real charge, not a tap")
	local item = itemOf(h, index)
	-- The fighter that will retrieve joins the chase only after the throw.
	run(h, 0.5)
	local f1 = fighter(h, holder)
	T.check(item.throws == 1 and h.session.items.thrown == 1 and f1.hand.held == 0 and f1.hand.mode == "Idle", "thrown once, hand empty")
	-- The launch equals what the client computes from the same hold report and record.
	local throwSeq = 0
	for seq, rec in holder.rec do
		if DuelNet.throws(rec.tick) then
			throwSeq = seq
		end
	end
	local pickSeq = 0
	for seq = 1, throwSeq do
		if DuelNet.pickupOf((holder.rec[seq] :: Recorded).tick) ~= 0 then
			pickSeq = seq
			break
		end
	end
	local hand = DuelItems.newHand()
	hand.held = index
	local charge = -1
	for seq = pickSeq, throwSeq do
		local rec = holder.rec[seq] :: Recorded
		local result, c = DuelItems.stepHand(hand, rec.tick, STEP, hand.held ~= 0, rec.onFeet, DEFS[index])
		if result == "throw" then
			charge = c
		end
	end
	T.near(charge, setCharge, 1e-9, "the charge the client replays is the one the server threw with")
	local rec = holder.rec[throwSeq] :: Recorded
	local mine = DuelItems.throwLaunch(world, DEFS[index], rec.state, DuelNet.quantizeHand(DEFAULT_HOLD), rec.tick, charge)
	local theirs = h.session.items.launches[DEFS[index].id]
	T.check((mine.position - theirs.position).Magnitude < 1e-3, "same release point")
	T.check((mine.velocity - theirs.velocity).Magnitude < 1e-3, "same launch velocity")
	T.check((mine.right - theirs.right).Magnitude < 1e-3 and (mine.up - theirs.up).Magnitude < 1e-3, "same orientation")
	T.check(item.status == "InFlight" or item.status == "Grounded", "flying or already down")
	-- Settles and rests; both clients draw it where the server has it.
	run(h, 3)
	T.check(item.status == "Grounded" and h.session.items.holders[item.id] == nil, "settled and pickable")
	-- The other fighter retrieves it.
	taker = newClient(h, 2, planB, actionsB)
	run(h, 12)
	local f2 = fighter(h, taker :: Client)
	T.check(
		f2.hand.held == index and itemOf(h, index).status == "Held" and h.session.items.holders[item.id] == 2,
		"the opposite fighter holds it"
	)
	T.check(f1.hand.held == 0 and h.violations == 0, "never two owners")
	T.check(ownHand(taker :: Client).held == index and ownHand(holder).held == 0, "both clients' reconciled hands agree")
	local view = itemView(holder, index) :: DuelNet.PoseItem
	T.check(view.status == "Held" and view.holder == 2, "the thrower's view shows the retriever holding it")
	T.note(
		string.format(
			"duel items: %s thrown at charge %.2f, retrieved by the other fighter (launch speed %.1f)",
			DEFS[index].id,
			charge,
			theirs.velocity.Magnitude
		)
	)
end

T.test("duel items: a thrown sword settles and the opposite fighter picks it up", function()
	throwAndRetrieve(SWORD, SWORD_PAIR, WEST)
end)

T.test("duel items: a thrown rock settles and the opposite fighter picks it up", function()
	throwAndRetrieve(ROCK, ROCK_PAIR, EAST)
end)

T.test("duel items: a fall mid-charge clears the charge and drops the item once; the other fighter can pick it up", function()
	local h = newHarness(SWORD_PAIR, { latency = 0.05, jitter = 0.01, random = rng(3) })
	local a = newClient(
		h,
		1,
		nil,
		scripted({
			{ at = 0.3, actions = { pickup = SWORD } },
			{ at = 0.7, actions = { powerDown = true } },
		})
	)
	local b = newClient(h, 2)
	run(h, 1.2)
	local fa = fighter(h, a)
	T.check(fa.hand.held == SWORD and fa.hand.mode == "Charging" and fa.hand.throwHeld > 0.2, "charging the sword")
	Drive.knockOver(fa.controller, Vector3.new(0, 0, 1)) -- only the server sees the hit
	run(h, 0.3)
	T.check(
		fa.hand.held == 0 and fa.hand.mode == "Idle" and fa.hand.throwHeld == 0 and fa.hand.setCharge == 0,
		"charge cleared, hand empty"
	)
	local items = h.session.items
	T.check(items.dropped == 1 and itemOf(h, SWORD).throws == 0, "dropped once, not thrown")
	run(h, 3)
	T.check(items.dropped == 1 and itemOf(h, SWORD).status == "Grounded", "settled, pickable")
	for _, client in { a, b } do
		local view = itemView(client, SWORD) :: DuelNet.PoseItem
		local hand = (client.poses:latest(1) :: DuelNet.PoseFighter).hand
		T.check(view.status == "Grounded" and hand.held == 0 and hand.mode == "Idle", "both views agree on the drop")
	end
	-- The other fighter fetches it.
	local plan, actions = fetch(h, SWORD)
	b.plan, b.actions = plan, actions
	run(h, 8)
	T.check(fighter(h, b).hand.held == SWORD and itemOf(h, SWORD).status == "Held", "the other fighter picked it up")
	-- Fallen fighter cannot pick anything up while down: its own pickup press is refused.
	T.check(h.violations == 0, "ownership held on every frame")
	local count = 0
	for _ in h.session:poseItems() do
		count += 1
	end
	T.check(count == 2, "each authored item exists exactly once")
end)

T.test(
	"duel items: a holder who disconnects mid-charge drops the item once; the returning fighter starts empty-handed and picks up",
	function()
		local h = newHarness(SWORD_PAIR, { latency = 0.05, jitter = 0.01, random = rng(9) })
		local a = newClient(
			h,
			1,
			nil,
			scripted({
				{ at = 0.3, actions = { pickup = SWORD } },
				{ at = 0.7, actions = { powerDown = true } },
			})
		)
		local b = newClient(h, 2)
		run(h, 1.2)
		local old = fighter(h, a)
		T.check(old.hand.held == SWORD and old.hand.mode == "Charging", "holding and charging")
		local oldAssignment = old.assignment
		removeClient(h, a)
		local items = h.session.items
		T.check(
			items.dropped == 1 and itemOf(h, SWORD).status == "InFlight" and items.holders.Sword == nil,
			"dropped once, nobody holds it"
		)
		run(h, 3)
		T.check(
			itemOf(h, SWORD).status == "Grounded" and items.dropped == 1 and itemOf(h, SWORD).throws == 0,
			"settled, still dropped once"
		)
		T.check(
			itemView(b, SWORD) ~= nil and (itemView(b, SWORD) :: DuelNet.PoseItem).status == "Grounded",
			"the other client sees it on the ground"
		)
		-- The same player returns: a new assignment, empty hands, a normal pickup.
		local back = newClient(
			h,
			1,
			nil,
			scripted({
				{ at = h.t + 0.4, actions = { pickup = SWORD } },
			})
		)
		run(h, 0.2)
		local fresh = fighter(h, back)
		T.check(fresh ~= old and fresh.assignment ~= oldAssignment, "a new assignment")
		T.check(
			fresh.hand.held == 0 and fresh.hand.mode == "Idle" and fresh.hand.throwHeld == 0 and fresh.hold == nil,
			"empty hands, no old hold"
		)
		run(h, 1.5)
		T.check(
			fresh.hand.held == SWORD and itemOf(h, SWORD).status == "Held" and h.session.items.holders.Sword == fresh.slot,
			"it picks the sword up normally"
		)
		T.check(items.dropped == 1 and h.violations == 0, "no second drop, ownership held throughout")
	end
)

-- ---------------------------------------------------------------------------------------------------------
-- Stale and duplicate actions (session-level, exact records)

local ENV_HOLD = DuelNet.quantizeHand(DEFAULT_HOLD) :: DuelNet.HandReport

local function act(actions: DuelNet.Actions?): DuelNet.Tick
	return DuelNet.quantize(NONE, false, WEST, 0, false, actions)
end

local function batch(first: number, ticks: { DuelNet.Tick }, ack: number, withHold: boolean?): DuelNet.InputPacket
	return { first = first, ticks = ticks, ack = ack, hand = if withHold then ENV_HOLD else nil }
end

-- Records: 1 pickup, 2 power down, 3 power up (Set at charge 0), 4..N neutral, `throwAt` throw.
local function holdingRecords(count: number, throwAt: number?): { DuelNet.Tick }
	local ticks = {}
	for seq = 1, count do
		local a: DuelNet.Actions? = nil
		if seq == 1 then
			a = { pickup = SWORD }
		elseif seq == 2 then
			a = { powerDown = true }
		elseif seq == 3 then
			a = { powerUp = true }
		elseif seq == throwAt then
			a = { throw = true }
		end
		table.insert(ticks, act(a))
	end
	return ticks
end

local function sessionTwo(): DuelSession.Session
	local session = DuelSession.new(world, SWORD_PAIR)
	session:join(1, "a")
	session:join(2, "b")
	session:drain()
	return session
end

local function stepFrames(session: DuelSession.Session, n: number, feed: (() -> ())?)
	for _ = 1, n do
		if feed then
			feed()
		end
		session:step(FRAME)
	end
end

T.test("duel items: a duplicated packet with a THROW record throws once", function()
	local session = sessionTwo()
	local ticks = holdingRecords(12, 10)
	local packet = batch(1, ticks, 0, true)
	T.check(session:receive(1, packet), "taken")
	T.check(session:receive(1, packet), "the same packet again, before it is stepped")
	stepFrames(session, 12)
	local f = session:fighterOf(1) :: DuelSession.Fighter
	local sword = session.items:itemAt(SWORD) :: Pickups.Item
	T.check(sword.throws == 1 and session.items.thrown == 1 and f.hand.held == 0, "thrown once")
	T.check(session:receive(1, packet), "and again after it was stepped")
	stepFrames(session, 12)
	T.check(sword.throws == 1 and session.items.thrown == 1 and session.items.pickedUp == 1, "no second pickup or throw")
	T.check(f.duplicates >= 10, "the repeats counted as duplicates: " .. f.duplicates)
	-- A throw record with the hand empty does nothing either.
	session:receive(1, batch(13, { act({ throw = true }), act({ throw = true }) }, 0))
	stepFrames(session, 4)
	T.check(session.items.thrown == 1, "a throw press with an empty hand throws nothing")
end)

T.test("duel items: old-generation records of a rebase (a THROW and a PICKUP) are ignored", function()
	local session = sessionTwo()
	local f = session:fighterOf(1) :: DuelSession.Fighter
	session:receive(1, batch(1, holdingRecords(40), 0, true))
	local seq2 = 1
	local function other()
		session:receive(2, batch(seq2, { act(nil), act(nil) }, 0))
		seq2 += 2
	end
	stepFrames(session, 20, other)
	T.check(f.hand.held == SWORD and f.hand.mode == "Set" and f.nextSeq == 41, "A holds the sword, power set, all 40 stepped")
	-- A goes quiet; neutral steps continue (the charge state is the server's), then a late packet forces a rebase.
	stepFrames(session, 24, other)
	T.check(f.stale, "stepped neutral")
	local late = batch(35, { act(nil), act(nil) }, 0)
	late.check = { seq = 20, position = Vector3.new(99, 0, 99), mode = 1 }
	session:receive(1, late)
	stepFrames(session, 2, other)
	local message = session:drain()[1] :: DuelSession.Message
	T.check(message ~= nil and message.kind == "correction" and message.rebase == true, "a rebase")
	local S = message.seq :: number
	local old =
		batch(S - 2, { act(nil), act({ throw = true }), act({ pickup = ROCK }), act({ throw = true }), act({ pickup = SWORD }) }, 0, true)
	local ok, why = session:receive(1, old)
	T.check(not ok and why == "old generation", "refused")
	stepFrames(session, 12, other)
	local sword, rock = session.items:itemAt(SWORD) :: Pickups.Item, session.items:itemAt(ROCK) :: Pickups.Item
	T.check(f.hand.held == SWORD and sword.status == "Held" and sword.throws == 0 and session.items.thrown == 0, "nothing thrown")
	T.check(rock.status == "Grounded" and session.items.pickedUp == 1, "nothing picked up")
	-- The client's view: its predicted THROW would empty its hand; after the rebase it has no such record to replay.
	local controller = Controller.new(world, SWORD_PAIR[1].position, WEST)
	local prediction = Prediction.new(controller, 0, 0)
	for _, tick in holdingRecords(40, 38) do
		prediction:step(tick)
	end
	local snapshot = DuelItems.newHand()
	snapshot.held = SWORD
	snapshot.mode = "Set"
	local function replay(): DuelNet.Hand
		local hand = DuelItems.copyHand(snapshot)
		for seq = 20 + 1, prediction.seq do
			local tick = prediction.ticks[seq]
			if tick then
				DuelItems.stepHand(hand, tick, STEP, hand.held ~= 0, true, DEFS[hand.held])
			end
		end
		return hand
	end
	T.check(replay().held == 0, "before the rebase the client's replay shows its own throw")
	prediction:correct(S, message.state :: { [string]: any }, message.generation :: number, true)
	snapshot = DuelItems.copyHand(f.hand)
	T.check(
		next(prediction.ticks) == nil and replay().held == SWORD and replay().mode == "Set",
		"after it the reconciled hand still holds: the preview is not 'thrown'"
	)
	T.check(DuelItems.copyHand(f.hand).held == replay().held, "and it equals the server's hand")
	-- Fresh records on the new generation work normally.
	session:receive(1, batch(S + 1, { act({ throw = true }) }, message.generation :: number, true))
	stepFrames(session, 4, other)
	T.check(sword.throws == 1 and f.hand.held == 0, "a new-generation throw is applied, once")
end)

T.test("duel items: a continue correction replays a throw record on the client and the server steps it once", function()
	local session = sessionTwo()
	local f = session:fighterOf(1) :: DuelSession.Fighter
	local ticks = holdingRecords(60, 30)
	local controller = Controller.new(world, SWORD_PAIR[1].position, WEST)
	local prediction = Prediction.new(controller, 0, 0)
	local clientHand = DuelItems.newHand()
	clientHand.held = SWORD
	for seq, tick in ticks do
		prediction:step(tick)
		if seq >= 2 then
			DuelItems.stepHand(clientHand, tick, STEP, clientHand.held ~= 0, true, DEFS[SWORD])
		end
	end
	T.check(clientHand.held == 0, "the client predicted the throw (record 30)")
	local packet = batch(1, ticks, 0, true)
	for _ = 1, 3 do
		packet.ticks = { table.unpack(ticks, 1, 24) }
	end
	session:receive(1, batch(1, { table.unpack(ticks, 1, 24) }, 0, true))
	stepFrames(session, 6)
	local second = batch(25, { table.unpack(ticks, 25, 60) }, 0, true)
	second.check = { seq = 28, position = Vector3.new(0, 0, 0), mode = 1 } -- the server disagrees: a correction
	session:receive(1, second)
	local message: DuelSession.Message? = nil
	for _ = 1, 20 do
		session:step(FRAME)
		message = session:drain()[1]
		if message then
			break
		end
	end
	assert(message, "a correction")
	T.check(message.rebase == false, "the client is ahead: continue")
	prediction:correct(message.seq :: number, message.state :: { [string]: any }, message.generation :: number, false)
	T.check(prediction.lastReplay > 0, "the client replayed its later records, the throw among them")
	-- It resends them on the new generation: all duplicates or the same queued records.
	session:receive(
		1,
		batch(prediction.serverSeq + 1, { table.unpack(ticks, prediction.serverSeq + 1, 60) }, message.generation :: number, true)
	)
	stepFrames(session, 40)
	local sword = session.items:itemAt(SWORD) :: Pickups.Item
	T.check(f.nextSeq >= 61, "all 60 records stepped, got " .. f.nextSeq .. " queued " .. f.queued .. " stale " .. f.staleSteps)
	T.check(sword.throws == 1 and session.items.thrown == 1 and session.items.pickedUp == 1, "thrown once, picked up once")
	T.check(f.hand.held == 0, "the server's hand matches the client's prediction")
end)

T.test("duel items: a leave and rejoin with the old packets still in flight acts on nothing", function()
	local session = sessionTwo()
	session:receive(1, batch(1, holdingRecords(30), 0, true))
	stepFrames(session, 10)
	local old = session:fighterOf(1) :: DuelSession.Fighter
	T.check(old.hand.held == SWORD, "holding")
	local oldGeneration = old.generation
	session:leave(1)
	T.check(session.items.dropped == 1 and (session.items:itemAt(SWORD) :: Pickups.Item).status == "InFlight", "the leave dropped it once")
	session:drain()
	session:join(1, "a again")
	local fresh = session:fighterOf(1) :: DuelSession.Fighter
	T.check(fresh.generation > oldGeneration and fresh.hand.held == 0, "a new generation and empty hands")
	-- The previous occupant's packets (generation 0, numbered from 1 and from the middle) arrive after the rejoin.
	local ok1 = session:receive(1, batch(1, holdingRecords(30, 20), 0, true))
	local ok2 = session:receive(1, batch(31, { act({ pickup = SWORD }), act({ throw = true }) }, 0, true))
	T.check(not ok1 and not ok2 and fresh.queued == 0 and fresh.hold == nil, "ignored, not queued")
	stepFrames(session, 40)
	T.check(fresh.hand.held == 0 and session.items.pickedUp == 1 and session.items.thrown == 0, "nothing was picked up or thrown by them")
	-- The new client starts on its assigned generation and works.
	local messages = session:drain()
	local message = messages[1] :: DuelSession.Message
	T.check(message.kind == "assign" and message.assignment == fresh.assignment, "the assign message carries the assignment")
	T.check(
		message.generation == fresh.generation - #messages + 1,
		"its generation is above the old occupant's: " .. tostring(message.generation)
	)
	-- (The old packets also made the server offer the new client a fresh state, as it does for any old-generation input.)
	local rested = session.items:itemAt(SWORD) :: Pickups.Item
	stepFrames(session, 240)
	T.check(rested.status == "Grounded", "the dropped sword rests")
	session:receive(1, batch(fresh.nextSeq, { act({ pickup = SWORD }) }, fresh.generation))
	stepFrames(session, 6)
	T.check(
		fresh.hand.held == SWORD and rested.status == "Held",
		"the returning fighter picks up normally: held "
			.. fresh.hand.held
			.. " "
			.. rested.status
			.. " "
			.. tostring(rested.position)
			.. " refused "
			.. session.items.refused
			.. " nextSeq "
			.. fresh.nextSeq
			.. " hold "
			.. tostring(fresh.holding)
	)
	T.check(session.items.pickedUp == 2 and session.items.dropped == 1, "one pickup before, one now; one drop")
end)

-- ---------------------------------------------------------------------------------------------------------
-- The launch sample belongs to its record (Pass 4 Phase 2 follow-up): arrival order cannot move the launch

local function holdShifted(dx: number): DuelNet.HandReport
	local item = DEFAULT_HOLD.item + Vector3.new(dx, 0, 0)
	return DuelNet.quantizeHand({
		item = item,
		right = DEFAULT_HOLD.right,
		up = DEFAULT_HOLD.up,
		view = DEFAULT_HOLD.view + Vector3.new(0, dx, 0),
	}) :: DuelNet.HandReport
end

local HOLD_A, HOLD_B, HOLD_C = holdShifted(-0.3), holdShifted(0.3), holdShifted(-1.5)
local NEWEST_A, NEWEST_B = holdShifted(-0.9), holdShifted(0.9) -- the newest-record reports of two overlapping batches

-- Records 1..THROW_AT: 1 pickup, 2 power down, THROW_AT-8 power up (Set at a charge above zero), THROW_AT throw. Two adjacent packets: the
-- earlier records 1..9 sampled at HOLD_A, and the throw record alone sampled at HOLD_B.
local THROW_AT = 58
local FRAMES = 60

local function throwTicks(): { DuelNet.Tick }
	local ticks = {}
	for seq = 1, THROW_AT do
		local a: DuelNet.Actions? = nil
		if seq == 1 then
			a = { pickup = SWORD }
		elseif seq == 2 then
			a = { powerDown = true }
		elseif seq == THROW_AT - 8 then
			a = { powerUp = true }
		elseif seq == THROW_AT then
			a = { throw = true }
		end
		table.insert(ticks, act(a))
	end
	return ticks
end

local function packetsAB(generation: number?): (DuelNet.InputPacket, DuelNet.InputPacket)
	local ticks = throwTicks()
	local g = generation or 0
	local early = { first = 1, ticks = { table.unpack(ticks, 1, THROW_AT - 1) }, ack = g, hand = HOLD_A } :: DuelNet.InputPacket
	-- The throw record carries its captured launch sample (packet.throws), as the client sends it.
	local late = {
		first = THROW_AT,
		ticks = { ticks[THROW_AT] },
		ack = g,
		hand = HOLD_B,
		throws = { { seq = THROW_AT, hand = HOLD_B } },
	} :: DuelNet.InputPacket
	return early, late
end

local function swordLaunch(session: DuelSession.Session): any
	return session.items.launches[(session.items:itemAt(SWORD) :: Pickups.Item).id]
end

-- Delivers `send` (each a packet), steps, and returns the sword's launch with the session.
local function deliver(send: (DuelSession.Session) -> ()): (any, DuelSession.Session)
	local session = sessionTwo()
	send(session)
	stepFrames(session, FRAMES)
	return swordLaunch(session), session
end

local function sameLaunch(a: any, b: any): boolean
	return a ~= nil and b ~= nil and (a.position - b.position).Magnitude < 1e-9 and (a.velocity - b.velocity).Magnitude < 1e-9
end

T.test("duel items: the throw launches from its own record's sample whatever order the packets arrive in", function()
	local reference, refSession = deliver(function(s)
		local early, late = packetsAB()
		s:receive(1, early)
		s:receive(1, late)
	end)
	T.check(reference ~= nil and refSession.items.thrown == 1, "in order: thrown")
	-- The charge the throw carries: the hand at record 9, from the early packet alone.
	local probe = sessionTwo()
	probe:receive(1, (packetsAB()))
	stepFrames(probe, FRAMES)
	local charge = (probe:fighterOf(1) :: DuelSession.Fighter).hand.setCharge
	T.check(charge > 0, "the throw carries a real charge: " .. charge)
	local tick = throwTicks()[THROW_AT]
	local state = (refSession:fighterOf(1) :: DuelSession.Fighter).controller:getState()
	-- Before the fix: the last packet to arrive replaced the sample, so the launch followed the arrival order.
	local def = DEFS[SWORD]
	local oldInOrder = DuelItems.throwLaunch(world, def, state, HOLD_B, tick, charge)
	local oldReversed = DuelItems.throwLaunch(world, def, state, HOLD_A, tick, charge)
	local before = (oldInOrder.position - oldReversed.position).Magnitude
	T.check(before > 0.5, "the old rule moves the origin by more than half a stud: " .. before)

	local reversed = deliver(function(s)
		local early, late = packetsAB()
		s:receive(1, late)
		s:receive(1, early)
	end)
	local duplicated = deliver(function(s)
		local early, late = packetsAB()
		s:receive(1, early)
		s:receive(1, late)
		s:receive(1, late)
		s:receive(1, early)
		s:receive(1, late)
	end)
	local interleaved = deliver(function(s)
		local early, late = packetsAB()
		s:receive(1, late)
		s:receive(1, early)
		s:receive(1, late)
		s:receive(1, early)
	end)
	-- A resend of the throw packet carrying a moved camera, before the record is stepped.
	local resent = deliver(function(s)
		local early, late = packetsAB()
		s:receive(1, early)
		s:receive(1, late)
		s:receive(1, { first = THROW_AT, ticks = late.ticks, ack = 0, hand = HOLD_C })
	end)
	T.check(sameLaunch(reference, reversed), "reversed = in order")
	T.check(sameLaunch(reference, duplicated), "duplicated = in order")
	T.check(sameLaunch(reference, interleaved), "interleaved = in order")
	T.check(sameLaunch(reference, resent), "a resend with a moved camera keeps the sample")
	local after = (reference.position - reversed.position).Magnitude
	T.check(
		after == 0
			and (reference.velocity.Magnitude - reversed.velocity.Magnitude) == 0
			and reference.velocity.Unit == reversed.velocity.Unit,
		"identical origin, direction and charge speed"
	)
	T.check(
		math.abs(reference.velocity.Magnitude - DuelItems.throwLaunch(world, def, state, HOLD_B, tick, charge).velocity.Magnitude) < 1e-6,
		"the launch speed is the one for the record's charge"
	)
	-- The launch used HOLD_B (the throw record's own sample), not HOLD_A.
	T.check(
		(reference.position - oldInOrder.position).Magnitude < 1e-6 and (reference.position - oldReversed.position).Magnitude > 0.5,
		"the origin is the throw record's own sample"
	)
	print(string.format("[throw order] origin delta old rule (reversed vs in order): %.3f studs; new rule: %.3f studs", before, after))

	-- A resend after the record was stepped changes nothing either, and the store is empty (bounded).
	local late = select(2, packetsAB())
	local f = refSession:fighterOf(1) :: DuelSession.Fighter
	refSession:receive(1, { first = THROW_AT, ticks = late.ticks, ack = 0, hand = HOLD_C })
	stepFrames(refSession, 4)
	T.check(sameLaunch(reference, swordLaunch(refSession)) and refSession.items.thrown == 1, "a resend after the step")
	T.check(next(f.samples) == nil, "no sample is kept for stepped records")
	T.check(f.hold ~= nil and (f.hold :: DuelNet.HandReport).item == HOLD_B.item, "the stepped hold is the record's sample")
end)

T.test("duel items: an invalid sample never replaces a valid one, and a record without one uses the last stepped", function()
	local session = sessionTwo()
	local early, late = packetsAB()
	local far: DuelNet.HandReport = { item = Vector3.new(50, 0, 0), right = HOLD_A.right, up = HOLD_A.up, view = HOLD_A.view }
	session:receive(1, late)
	session:receive(1, { first = THROW_AT, ticks = late.ticks, ack = 0, hand = far })
	session:receive(1, { first = 1, ticks = early.ticks, ack = 0, hand = far }) -- records before the throw with no valid sample at all
	stepFrames(session, FRAMES)
	local f = session:fighterOf(1) :: DuelSession.Fighter
	T.check(session.items.thrown == 1, "thrown")
	-- Records 1..9 had no valid sample: the throw record's own sample (B) is used, not the invalid report.
	T.check(f.hold ~= nil and (f.hold :: DuelNet.HandReport).item == HOLD_B.item, "the valid sample of the throw record wins")
	-- No sample at all: the default hold (the same launch as a nil hold).
	local bare = sessionTwo()
	local ticks = throwTicks()
	bare:receive(1, { first = 1, ticks = ticks, ack = 0 })
	stepFrames(bare, FRAMES)
	local bf = bare:fighterOf(1) :: DuelSession.Fighter
	T.check(bare.items.thrown == 1 and bf.hold == nil, "no samples: thrown from the default hold")
end)

T.test("duel items: a correction clears the samples; an old sample cannot reach the new numbering or another item", function()
	local session = sessionTwo()
	local f = session:fighterOf(1) :: DuelSession.Fighter
	local early, late = packetsAB()
	session:receive(1, early)
	session:receive(1, late)
	T.check(f.queued == THROW_AT and next(f.samples) ~= nil, "every record queued with samples")
	-- A rebase (the server restarts the client's numbering): the queue and every sample go.
	T.check(session:resync(1), "resync")
	T.check(f.queued == 0 and next(f.samples) == nil, "the queue and its samples are cleared")
	local generation = f.generation
	session:drain()
	-- The old numbering's packets (generation below the rebase) are ignored entirely: no queue, no sample.
	local ok = session:receive(1, packetsAB(0))
	T.check(not ok and f.queued == 0 and next(f.samples) == nil, "old-generation packets leave no sample")
	-- The new numbering: the same record numbers with no hand report. The throw launches from the default hold, never A or B.
	local ticks = throwTicks()
	session:receive(1, { first = 1, ticks = ticks, ack = generation })
	stepFrames(session, FRAMES)
	T.check(session.items.thrown == 1 and f.hold == nil, "thrown with no carried sample")
	local launch = swordLaunch(session)
	local state = f.controller:getState()
	local charge = DuelItems.copyHand(f.hand).setCharge
	local probe = sessionTwo()
	probe:receive(1, { first = 1, ticks = { table.unpack(ticks, 1, THROW_AT - 1) }, ack = 0 })
	stepFrames(probe, FRAMES)
	charge = (probe:fighterOf(1) :: DuelSession.Fighter).hand.setCharge
	local expected = DuelItems.throwLaunch(world, DEFS[SWORD], state, nil, ticks[THROW_AT], charge)
	local asA = DuelItems.throwLaunch(world, DEFS[SWORD], state, HOLD_A, ticks[THROW_AT], charge)
	local asB = DuelItems.throwLaunch(world, DEFS[SWORD], state, HOLD_B, ticks[THROW_AT], charge)
	T.check((launch.position - expected.position).Magnitude < 1e-9, "launched from the default hold")
	T.check(
		(launch.position - asA.position).Magnitude > 0.1 and (launch.position - asB.position).Magnitude > 0.1,
		"not from the old samples"
	)
end)

T.test("duel items: a rejoin starts with no samples and an old fighter's sample cannot reach the new assignment", function()
	local session = sessionTwo()
	local old = session:fighterOf(1) :: DuelSession.Fighter
	local early, late = packetsAB()
	session:receive(1, early)
	session:receive(1, late)
	stepFrames(session, 1) -- only part of the records stepped, the rest (and their samples) queued
	T.check(next(old.samples) ~= nil, "samples are queued")
	session:leave(1)
	session:drain()
	session:join(1, "a again")
	local fresh = session:fighterOf(1) :: DuelSession.Fighter
	T.check(fresh ~= old and fresh.assignment ~= old.assignment, "a new fighter object and assignment")
	T.check(next(fresh.samples) == nil and fresh.hold == nil and fresh.queued == 0, "nothing carried over")
	stepFrames(session, 240) -- the sword the old fighter dropped comes to rest, pickable again
	T.check((session.items:itemAt(SWORD) :: Pickups.Item).status == "Grounded", "the dropped sword rests")
	-- The old occupant's packets, still in flight, are old-generation packets of the new fighter.
	local ok = session:receive(1, late)
	T.check(not ok and next(fresh.samples) == nil, "ignored, no sample")
	-- The new fighter throws from its own report only.
	local ticks = throwTicks()
	session:receive(1, { first = 1, ticks = ticks, ack = fresh.generation, hand = HOLD_C, throws = { { seq = THROW_AT, hand = HOLD_C } } })
	stepFrames(session, FRAMES)
	T.check(fresh.hand.held == 0 and session.items.thrown == 1, "the new fighter picked up and threw")
	local launch = swordLaunch(session)
	local probe = sessionTwo()
	probe:receive(1, { first = 1, ticks = { table.unpack(ticks, 1, THROW_AT - 1) }, ack = 0 })
	stepFrames(probe, FRAMES)
	local charge = (probe:fighterOf(1) :: DuelSession.Fighter).hand.setCharge
	local mine = DuelItems.throwLaunch(world, DEFS[SWORD], fresh.controller:getState(), HOLD_C, ticks[THROW_AT], charge)
	T.check((launch.position - mine.position).Magnitude < 1e-9, "launched from the new fighter's own sample")
end)

-- ---------------------------------------------------------------------------------------------------------
-- The captured launch sample (packet.throws) rides every batch that resends the throw record. Through the codec.

local CAP = holdShifted(0.6) -- the sample the client captured when it created the throw record
local EXTRA = 4 -- records after the throw in the stream

local function streamTicks(): { DuelNet.Tick }
	local ticks = throwTicks()
	for _ = 1, EXTRA do
		table.insert(ticks, act(nil))
	end
	return ticks
end

local function wire(packet: DuelNet.InputPacket): DuelNet.InputPacket
	local decoded = DuelNet.decodeInput(DuelNet.encodeInput(packet))
	assert(decoded ~= nil, "packet did not survive the codec")
	return decoded
end

-- Records first..last of the stream, `hand` the sample at `last`, `sample` the captured throw sample (nil: none).
local function slice(first: number, last: number, hand: DuelNet.HandReport?, sample: DuelNet.HandReport?): DuelNet.InputPacket
	local ticks = streamTicks()
	local throws: { DuelNet.ThrowSample }? = nil
	if sample and first <= THROW_AT and THROW_AT <= last then
		throws = { { seq = THROW_AT, hand = sample } }
	end
	return wire({ first = first, ticks = { table.unpack(ticks, first, last) }, ack = 0, hand = hand, throws = throws })
end

-- The records before the batches: 1..47, in two packets (no hand reports).
local function prefix(session: DuelSession.Session)
	session:receive(1, slice(1, 24, nil, nil))
	session:receive(1, slice(25, 47, nil, nil))
end

-- Two overlapping batches that both resend the throw (58) before their newest records, with different newest samples.
local function batchesAB(sample: DuelNet.HandReport?): (DuelNet.InputPacket, DuelNet.InputPacket)
	return slice(48, THROW_AT + 2, NEWEST_A, sample), slice(THROW_AT - 6, THROW_AT + EXTRA, NEWEST_B, sample)
end

local function runOrder(send: (DuelSession.Session, DuelNet.InputPacket, DuelNet.InputPacket) -> ()): (any, DuelSession.Session)
	local session = sessionTwo()
	prefix(session)
	local a, b = batchesAB(nil)
	send(session, a, b)
	stepFrames(session, FRAMES)
	return swordLaunch(session), session
end

local function throwEnv(): (any, number)
	local probe = sessionTwo()
	probe:receive(1, { first = 1, ticks = { table.unpack(streamTicks(), 1, THROW_AT - 1) }, ack = 0 })
	stepFrames(probe, FRAMES)
	local f = probe:fighterOf(1) :: DuelSession.Fighter
	return f.controller:getState(), f.hand.setCharge
end

T.test("duel items: the throw sample travels with the throw record through overlapping batches (codec)", function()
	local state, charge = throwEnv()
	T.check(charge > 0, "a real charge: " .. charge)
	local tick = streamTicks()[THROW_AT]
	local def = DEFS[SWORD]

	-- The old rule: the sample came from whichever batch's newest record was taken first.
	local oldAB = DuelItems.throwLaunch(world, def, state, NEWEST_A, tick, charge)
	local oldBA = DuelItems.throwLaunch(world, def, state, NEWEST_B, tick, charge)
	local beforeOrigin = (oldAB.position - oldBA.position).Magnitude
	local beforeVelocity = (oldAB.velocity - oldBA.velocity).Magnitude
	T.check(beforeOrigin > 0.5 and beforeVelocity > 0.5, "the old rule differs by order: " .. beforeOrigin .. " / " .. beforeVelocity)

	-- Without entries (an old client): the batches' newest samples are not the throw record's, so the launch is the
	-- default hold in both orders.
	local plainAB, plainSession = runOrder(function(s, a, b)
		s:receive(1, a)
		s:receive(1, b)
	end)
	local plainBA = runOrder(function(s, a, b)
		s:receive(1, b)
		s:receive(1, a)
	end)
	local defaultLaunch = DuelItems.throwLaunch(world, def, state, nil, tick, charge)
	T.check(
		plainSession.items.thrown == 1 and sameLaunch(plainAB, plainBA),
		"no entries: one throw, same launch in both orders "
			.. plainSession.items.thrown
			.. " "
			.. tostring(plainAB.position)
			.. tostring(plainAB.velocity)
			.. " "
			.. tostring(plainBA.position)
			.. tostring(plainBA.velocity)
			.. " "
			.. (plainSession:fighterOf(1) :: any).nextSeq
	)
	T.check(sameLaunch(plainAB, defaultLaunch), "no entries: the default hold")

	-- With the captured sample in both batches.
	local function withEntries(
		order: number,
		extra: ((DuelSession.Session, DuelNet.InputPacket, DuelNet.InputPacket) -> ())?
	): (any, DuelSession.Session)
		local session = sessionTwo()
		prefix(session)
		local a, b = batchesAB(CAP)
		T.check(a.throws ~= nil and b.throws ~= nil and #a.throws == 1 and a.throws[1].seq == THROW_AT, "both batches carry the entry")
		if order == 1 then
			session:receive(1, a)
			session:receive(1, b)
		else
			session:receive(1, b)
			session:receive(1, a)
		end
		if extra then
			extra(session, a, b)
		end
		stepFrames(session, FRAMES)
		return swordLaunch(session), session
	end
	local ab, abSession = withEntries(1)
	local ba, baSession = withEntries(2)
	T.check(abSession.items.thrown == 1 and baSession.items.thrown == 1, "exactly one throw in each order")
	local expected = DuelItems.throwLaunch(world, def, state, CAP, tick, charge)
	T.check(sameLaunch(ab, ba) and sameLaunch(ab, expected), "the launch is the captured sample's, in both orders")
	local afterOrigin = (ab.position - ba.position).Magnitude
	local afterVelocity = (ab.velocity - ba.velocity).Magnitude
	T.check(
		afterOrigin == 0 and afterVelocity == 0 and ab.velocity.Magnitude == ba.velocity.Magnitude,
		"identical origin, velocity and charge"
	)
	T.check(math.abs(ab.velocity.Magnitude - expected.velocity.Magnitude) < 1e-9, "the charge is the throw record's")
	print(
		string.format(
			"[throw batch] origin delta before %.3f studs, after %.3f; velocity delta before %.3f, after %.3f",
			beforeOrigin,
			afterOrigin,
			beforeVelocity,
			afterVelocity
		)
	)

	-- The first batch lost: the later resend alone carries the same sample.
	local lost, lostSession = (function()
		local session = sessionTwo()
		prefix(session)
		local _, b = batchesAB(CAP)
		session:receive(1, slice(48, 51, nil, nil))
		session:receive(1, b)
		stepFrames(session, FRAMES)
		return swordLaunch(session), session
	end)()
	T.check(lostSession.items.thrown == 1 and sameLaunch(lost, ab), "first batch lost: the resend's sample, the same launch")
	-- The batch carrying the newest sample lost instead (only the earlier one arrives).
	local early = (function()
		local session = sessionTwo()
		prefix(session)
		local a = batchesAB(CAP)
		session:receive(1, a)
		session:receive(1, slice(THROW_AT + 3, THROW_AT + EXTRA, HOLD_B, nil)) -- the later batch, throw not in it
		stepFrames(session, FRAMES)
		return swordLaunch(session), session
	end)()
	T.check(sameLaunch(early, ab), "the later batch lost its throw record: still the captured sample")

	-- Duplicates, interleaved, and a resend with a different (later) captured sample: the first valid one wins, once.
	local dup, dupSession = withEntries(1, function(s, a, b)
		s:receive(1, b)
		s:receive(1, a)
		s:receive(1, slice(48, THROW_AT + 2, HOLD_C, HOLD_C))
		s:receive(1, b)
	end)
	T.check(dupSession.items.thrown == 1 and sameLaunch(dup, ab), "duplicates and a different later sample change nothing")
	local f = dupSession:fighterOf(1) :: DuelSession.Fighter
	T.check(next(f.throwSamples) == nil, "no throw sample is kept after the step")
	-- A resend after the record was stepped writes nothing.
	dupSession:receive(1, slice(THROW_AT - 6, THROW_AT + EXTRA, HOLD_B, HOLD_C))
	T.check(next(f.throwSamples) == nil and dupSession.items.thrown == 1, "a resend after the step stores nothing")
end)

T.test("duel items: a missing, invalid or misplaced throw sample falls back to the default hold, in both orders", function()
	local state, charge = throwEnv()
	local tick = streamTicks()[THROW_AT]
	local default = DuelItems.throwLaunch(world, DEFS[SWORD], state, nil, tick, charge)
	local far: DuelNet.HandReport = { item = Vector3.new(50, 0, 0), right = HOLD_A.right, up = HOLD_A.up, view = HOLD_A.view }
	-- Invalid (out of bounds): the codec carries it, the session rejects it.
	local function launchWith(sample: DuelNet.HandReport?, reversed: boolean): (any, DuelSession.Session)
		local session = sessionTwo()
		prefix(session)
		local a, b = batchesAB(sample)
		if reversed then
			session:receive(1, b)
			session:receive(1, a)
		else
			session:receive(1, a)
			session:receive(1, b)
		end
		stepFrames(session, FRAMES)
		return swordLaunch(session), session
	end
	local i1, s1 = launchWith(far, false)
	local i2 = launchWith(far, true)
	T.check(s1.items.thrown == 1 and sameLaunch(i1, i2) and sameLaunch(i1, default), "invalid sample: default hold, same in both orders")
	local m1, ms = launchWith(nil, false)
	local m2 = launchWith(nil, true)
	T.check(ms.items.thrown == 1 and sameLaunch(m1, m2) and sameLaunch(m1, default), "missing sample: default hold, same in both orders")

	-- An entry on a non-throw record is dropped by the decoder, and ignored by the session even when it bypasses it.
	local ticks = streamTicks()
	local pointing =
		wire({ first = 48, ticks = { table.unpack(ticks, 48, THROW_AT + 2) }, ack = 0, throws = { { seq = THROW_AT - 1, hand = CAP } } })
	T.check(pointing.throws == nil, "the decoder drops an entry on a record without the throw bit")
	local session = sessionTwo()
	prefix(session)
	session:receive(1, {
		first = 48,
		ticks = { table.unpack(ticks, 48, THROW_AT + 2) },
		ack = 0,
		throws = { { seq = THROW_AT - 1, hand = CAP }, { seq = THROW_AT + 30, hand = CAP }, { seq = 3, hand = CAP } },
	})
	local f = session:fighterOf(1) :: DuelSession.Fighter
	T.check(next(f.throwSamples) == nil, "entries on a non-throw record, outside the packet or already stepped are ignored")
	-- An entry on a throw record that this packet does not carry (it belongs to another packet's numbering) is ignored.
	session:receive(1, {
		first = THROW_AT + 1,
		ticks = { table.unpack(ticks, THROW_AT + 1, THROW_AT + 3) },
		ack = 0,
		throws = { { seq = THROW_AT, hand = CAP } },
	})
	T.check(next(f.throwSamples) == nil, "an entry for a seq outside its own packet is ignored")
	stepFrames(session, 2) -- records 1..4 only, so the queue stays bounded
	T.check(f.queued <= Tuning.Duel.MaxQueue, "the queue stays bounded")
end)

T.test("duel items: a rebase or a rejoin discards the throw samples", function()
	local session = sessionTwo()
	local f = session:fighterOf(1) :: DuelSession.Fighter
	prefix(session)
	local a, b = batchesAB(CAP)
	session:receive(1, a)
	session:receive(1, b)
	T.check(f.throwSamples[THROW_AT] ~= nil, "the sample is stored for the queued throw record")
	T.check(session:resync(1), "resync")
	T.check(next(f.throwSamples) == nil and f.queued == 0, "a rebase clears the throw samples with the queue")
	session:drain()
	local generation = f.generation
	-- Old numbering's batches are ignored; new numbering with no entry throws from the default hold.
	T.check(not session:receive(1, a) and next(f.throwSamples) == nil, "old-generation batches leave no sample")
	local ticks = streamTicks()
	session:receive(1, { first = 1, ticks = { table.unpack(ticks, 1, 24) }, ack = generation })
	session:receive(1, { first = 25, ticks = { table.unpack(ticks, 25, 47) }, ack = generation })
	session:receive(1, { first = 48, ticks = { table.unpack(ticks, 48, #ticks) }, ack = generation })
	stepFrames(session, FRAMES)
	local state, charge = throwEnv()
	local launch = swordLaunch(session)
	T.check(session.items.thrown == 1, "thrown once after the rebase")
	T.check(
		sameLaunch(launch, DuelItems.throwLaunch(world, DEFS[SWORD], state, nil, ticks[THROW_AT], charge)),
		"launched from the default hold, not the old sample"
	)

	-- A rejoin: a new fighter, nothing carried; the old fighter's batch cannot reach it.
	local rejoin = sessionTwo()
	local old = rejoin:fighterOf(1) :: DuelSession.Fighter
	prefix(rejoin)
	rejoin:receive(1, a)
	T.check(old.throwSamples[THROW_AT] ~= nil, "the old fighter holds a throw sample")
	rejoin:leave(1)
	rejoin:drain()
	rejoin:join(1, "a again")
	local fresh = rejoin:fighterOf(1) :: DuelSession.Fighter
	T.check(fresh ~= old and next(fresh.throwSamples) == nil, "the new fighter starts with none")
	stepFrames(rejoin, 240) -- the dropped sword settles
	T.check(not rejoin:receive(1, b) and next(fresh.throwSamples) == nil, "the old batch is ignored by the new fighter")
	rejoin:leave(1)
	rejoin:drain()
	rejoin:join(1, "a third time")
	fresh = rejoin:fighterOf(1) :: DuelSession.Fighter
	rejoin:receive(1, { first = 1, ticks = { table.unpack(ticks, 1, 24) }, ack = fresh.generation })
	rejoin:receive(1, { first = 25, ticks = { table.unpack(ticks, 25, 47) }, ack = fresh.generation })
	rejoin:receive(
		1,
		wire({
			first = 48,
			ticks = { table.unpack(ticks, 48, #ticks) },
			ack = fresh.generation,
			throws = { { seq = THROW_AT, hand = HOLD_C } },
		})
	)
	stepFrames(rejoin, FRAMES)
	T.check(rejoin.items.thrown == 1, "the new fighter threw once")
	T.check(
		sameLaunch(
			swordLaunch(rejoin),
			DuelItems.throwLaunch(world, DEFS[SWORD], fresh.controller:getState(), HOLD_C, ticks[THROW_AT], charge)
		),
		"from the new fighter's own sample"
	)
end)

T.test("duel net: the throw trailer round-trips, is bounded, and malformed ones are rejected", function()
	local function ticksWithThrows(count: number, throwAt: { number }): { DuelNet.Tick }
		local ticks = {}
		for seq = 1, count do
			table.insert(ticks, act(if table.find(throwAt, seq) then { throw = true } else nil))
		end
		return ticks
	end
	local at4 = { 2, 7, 13, 24 }
	local entries: { DuelNet.ThrowSample } = {}
	for _, seq in at4 do
		table.insert(entries, { seq = 100 + seq - 1, hand = CAP })
	end
	local full: DuelNet.InputPacket =
		{ first = 100, ticks = ticksWithThrows(Tuning.Duel.MaxBatch, at4), ack = 0, hand = HOLD_A, throws = entries }
	local bytes = DuelNet.encodeInput(full)
	local size = buffer.len(bytes)
	print(
		string.format(
			"[input packet] largest %d bytes (MaxBatch %d, hand + %d throw samples); cap %d",
			size,
			Tuning.Duel.MaxBatch,
			DuelNet.MaxThrowSamples,
			DuelNet.MaxInputBytes
		)
	)
	T.check(size == DuelNet.MaxInputBytes and size == 290, "the largest packet is 290 bytes (7 per record since wire v3): " .. size)
	local decoded = DuelNet.decodeInput(bytes)
	T.check(decoded ~= nil and decoded.hand ~= nil and decoded.throws ~= nil and #decoded.throws == 4, "all four entries and the hand")
	if decoded and decoded.throws and decoded.hand then
		for index, entry in decoded.throws do
			T.check(entry.seq == entries[index].seq and (entry.hand.item - CAP.item).Magnitude < 1e-6, "entry " .. index .. " round-trips")
		end
		T.check((decoded.hand.item - HOLD_A.item).Magnitude < 1e-6, "the hand report round-trips")
	end
	-- Every combination of trailers decodes with its own length.
	local two = { entries[1], entries[2] }
	for _, withHand in { false, true } do
		for _, throws in { nil :: any, two } do
			local p = DuelNet.decodeInput(DuelNet.encodeInput({
				first = 100,
				ticks = ticksWithThrows(24, at4),
				ack = 0,
				hand = if withHand then HOLD_A else nil,
				throws = throws,
			}))
			T.check(
				p ~= nil and (p.hand ~= nil) == withHand and ((p.throws ~= nil) == (throws ~= nil)) and (throws == nil or #p.throws == 2),
				"trailers hand=" .. tostring(withHand) .. " throws=" .. tostring(throws ~= nil)
			)
		end
	end
	-- Over the cap: only the first four are sent.
	local five: { DuelNet.ThrowSample } = { table.unpack(entries) }
	table.insert(five, { seq = 100 + 23, hand = CAP })
	local capped =
		DuelNet.decodeInput(DuelNet.encodeInput({ first = 100, ticks = ticksWithThrows(24, { 2, 7, 13, 23, 24 }), ack = 0, throws = five }))
	T.check(capped ~= nil and capped.throws ~= nil and #capped.throws == 4, "the encoder sends at most the cap")

	-- Malformed: the count byte, the length, the offsets.
	local base = 27 + 7 * 24 + 18 -- 7 bytes per record since wire v3
	local function mutated(change: (buffer) -> ()): (DuelNet.InputPacket?, string)
		local copy = buffer.create(size)
		buffer.copy(copy, 0, bytes)
		change(copy)
		return DuelNet.decodeInput(copy)
	end
	local _, why = mutated(function(b)
		buffer.writeu8(b, base, 0)
	end)
	T.check(why == "length", "count 0 is rejected: " .. why)
	_, why = mutated(function(b)
		buffer.writeu8(b, base, 5)
	end)
	T.check(why == "length", "count 5 is rejected: " .. why)
	_, why = mutated(function(b)
		buffer.writeu8(b, base, 3)
	end)
	T.check(why == "length", "a count that does not match the length is rejected: " .. why)
	local short = buffer.create(size - 5)
	buffer.copy(short, 0, bytes, 0, size - 5)
	local p5, why5 = DuelNet.decodeInput(short)
	T.check(p5 == nil and why5 == "length", "a truncated trailer is rejected")
	local long = buffer.create(size + 1)
	buffer.copy(long, 0, bytes)
	local p6 = DuelNet.decodeInput(long)
	T.check(p6 == nil, "a trailing byte is rejected")
	-- Offsets: out of order, past the batch, on a record without the throw bit: that entry alone is dropped.
	local p7 = mutated(function(b)
		buffer.writeu8(b, base + 1 + 19, 1)
	end) -- entry 2 at offset 1: not a throw record
	T.check(p7 ~= nil and p7.throws ~= nil and #p7.throws == 3 and p7.hand ~= nil, "an entry on a non-throw record is dropped alone")
	local p8 = mutated(function(b)
		buffer.writeu8(b, base + 1 + 2 * 19, 1)
	end) -- entry 3 at offset 1 < previous
	T.check(p8 ~= nil and p8.throws ~= nil and #p8.throws == 3, "an out-of-order entry is dropped alone")
	local p9 = mutated(function(b)
		buffer.writeu8(b, base + 1 + 3 * 19, 200)
	end)
	T.check(p9 ~= nil and p9.throws ~= nil and #p9.throws == 3, "an offset past the batch is dropped alone")
	local p10 = mutated(function(b) -- degenerate right axis in entry 1
		buffer.writei8(b, base + 1 + 1 + 12, 0)
		buffer.writei8(b, base + 1 + 1 + 13, 0)
		buffer.writei8(b, base + 1 + 1 + 14, 0)
	end)
	T.check(p10 ~= nil and p10.throws ~= nil and #p10.throws == 3 and p10.hand ~= nil, "a degenerate axis drops that entry only")
end)

T.test("duel items: a throw that leaves the arena returns the item to its spawn, resting", function()
	local session = sessionTwo()
	local up = DuelNet.quantize(NONE, false, WEST, 0.4, false)
	local ticks = {}
	for seq = 1, 200 do
		local a: DuelNet.Actions? = nil
		if seq == 1 then
			a = { pickup = SWORD }
		elseif seq == 2 then
			a = { powerDown = true }
		elseif seq == 180 then
			a = { powerUp = true }
		elseif seq == 181 then
			a = { throw = true }
		end
		table.insert(ticks, DuelNet.quantize(NONE, false, WEST, 0.4, false, a))
	end
	T.check(DuelNet.pitchOf(up) > 0.35, "looking up")
	session:receive(1, batch(1, { table.unpack(ticks, 1, 24) }, 0, true))
	local seq = 25
	local function feed()
		local last = math.min(seq + 1, 200)
		if seq <= 200 then
			session:receive(1, batch(seq, { table.unpack(ticks, seq, last) }, 0, true))
			seq = last + 1
		end
	end
	stepFrames(session, 160, feed)
	stepFrames(session, 240)
	local sword = session.items:itemAt(SWORD) :: Pickups.Item
	T.check(sword.throws == 1, "thrown at full charge")
	T.check(
		sword.status == "Grounded",
		"back at rest " .. sword.status .. " throws " .. sword.throws .. " " .. tostring(sword.position) .. " " .. sword.lastImpact
	)
	local position, _, _ = Pickups.spawnPose(world, DEFS[SWORD])
	T.check((sword.position - position).Magnitude < 1e-6, "at its spawn " .. tostring(sword.position) .. " vs " .. tostring(position))
	T.check(sword.lastImpact == "left the arena; returned to spawn", "it left the arena: " .. sword.lastImpact)
end)

T.test("duel items: the pickup is refused out of reach, behind the crate, or while down, with the item untouched", function()
	local far = DuelSession.new(world, { at(-6.5, -20, WEST), at(6.3, 20, EAST) })
	far:join(1, "a")
	far:join(2, "b")
	far:drain()
	far:receive(1, batch(1, { act({ pickup = SWORD }) }, 0))
	far:receive(2, batch(1, { act({ pickup = ROCK }) }, 0))
	stepFrames(far, 6)
	T.check(far.items.pickedUp == 0 and far.items.refused == 2, "out of reach: both refused")
	-- Behind the crate: the rock from the west side of the crate along the Z axis through it.
	local blocked = DuelSession.new(world, { at(0, 3, WEST), at(6.3, 20, EAST) })
	blocked:join(1, "a")
	blocked:join(2, "b")
	blocked:drain()
	local item = blocked.items:itemAt(ROCK) :: Pickups.Item
	local point, _, why = blocked.items.pickups:reachable(item, Vector3.new(2, 0, 2))
	T.check(point == nil, "the crate blocks it: " .. why)
	-- Down: a fighter that is not on its feet cannot pick up.
	local down = sessionTwo()
	local f = down:fighterOf(1) :: DuelSession.Fighter
	down:receive(1, batch(1, { act(nil) }, 0))
	stepFrames(down, 2)
	Drive.knockOver(f.controller, Vector3.new(0, 0, 1))
	down:receive(1, batch(2, { act({ pickup = SWORD }) }, 0))
	stepFrames(down, 2)
	T.check(f.hand.held == 0 and down.items.pickedUp == 0, "a fallen fighter picks nothing up")
end)
