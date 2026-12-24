--!strict
-- Pass 4 Phase 1: two fighters, server-owned movement, client prediction and the opponent's smoothing.
--
-- The duel harness below runs DuelSession (the server) and two or three simulated clients (Prediction, PoseBuffer)
-- over a simulated network with latency, jitter and loss. Packets are really encoded and decoded (DuelNet); the
-- reliable control messages (assign, correction) are passed as the tables the server builds (in Roblox they are
-- copied by the remote). Server and clients step at 60 frames per second with the 120 Hz fixed step.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local Controller = require(Shared.Controller)
local FixedStep = require(Shared.FixedStep)
local DuelNet = require(Shared.DuelNet)
local DuelSession = require(Shared.DuelSession)
local Prediction = require(Shared.Prediction)
local PoseBuffer = require(Shared.PoseBuffer)

local Duel = Tuning.Duel
local FRAME = 1 / 60
local STEP = 1 / Tuning.Simulation.StepRate
local NONE = Vector3.new(0, 0, 0)
local world = World.fromLayout(Tuning.Arena.Boxes)
local CRATE = Vector3.new(0, 0.5, 0)

local function spawns()
	return DuelSession.spawnsFor(Tuning.Arena.SpawnPosition, Tuning.Arena.SpawnFacing, CRATE)
end

-- Deterministic pseudo-random numbers (a small LCG), so every run of a lossy scenario is the same.
local function rng(seed: number): () -> number
	local state = seed
	return function()
		state = (state * 1103515245 + 12345) % 2147483648
		return state / 2147483648
	end
end

type Plan = (t: number, state: Controller.State) -> (Vector3, boolean, Vector3?, boolean?)

type Client = {
	id: number,
	plan: Plan,
	slot: number?,
	controller: Controller.Controller?,
	prediction: Prediction.Prediction?,
	fixed: FixedStep.FixedStep,
	poses: PoseBuffer.PoseBuffer,
	positions: { [number]: Vector3 }, -- predicted position after each seq (not rewritten by replays)
	silent: (t: number) -> boolean, -- true while this client's packets are lost (it keeps predicting)
	frozen: (t: number) -> boolean, -- true while this client does not run at all (a long hitch)
	waiting: boolean,
	sent: number,
}

type Net = { latency: number, jitter: number, loss: number, random: () -> number }

type Harness = {
	session: DuelSession.Session,
	clients: { Client },
	t: number,
	toServer: { { at: number, id: number, data: buffer } },
	toClient: { { at: number, id: number, control: DuelSession.Message?, pose: buffer? } },
	lastReliable: { [number]: number },
	net: Net,
	frame: number,
}

local function newHarness(net: Net?): Harness
	return {
		session = DuelSession.new(world, spawns()),
		clients = {},
		t = 0,
		toServer = {},
		toClient = {},
		lastReliable = {},
		net = net or { latency = 0.05, jitter = 0, loss = 0, random = rng(1) },
		frame = 0,
	}
end

local function never(_t: number): boolean
	return false
end

local function newClient(h: Harness, id: number, plan: Plan, silent: ((number) -> boolean)?, frozen: ((number) -> boolean)?): Client
	local client: Client = {
		id = id,
		plan = plan,
		slot = nil,
		controller = nil,
		prediction = nil,
		fixed = FixedStep.new(),
		poses = PoseBuffer.new(),
		positions = {},
		silent = silent or never,
		frozen = frozen or never,
		waiting = false,
		sent = 0,
	}
	table.insert(h.clients, client)
	h.session:join(id, "player" .. id)
	return client
end

local function delay(h: Harness): number
	return h.net.latency + h.net.jitter * h.net.random()
end

local function deliverControl(client: Client, message: DuelSession.Message)
	if message.kind == "assign" then
		local controller = Controller.new(world, message.spawn :: Vector3, message.facing :: Vector3)
		DuelNet.restore(controller, message.state :: { [string]: any })
		client.controller = controller
		client.prediction = Prediction.new(controller, message.seq)
		client.slot = message.slot
		client.waiting = false
		client.fixed:reset()
	elseif message.kind == "correction" then
		local prediction = client.prediction
		if prediction then
			prediction:correct(message.seq :: number, message.state :: { [string]: any })
		end
	elseif message.kind == "waiting" then
		client.waiting = true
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

-- One 60 fps frame of everything: clients predict and send, the server takes what has arrived, steps, replies and
-- (every other frame) broadcasts poses, and the clients take what has arrived.
local function frame(h: Harness)
	h.frame += 1
	for _, client in h.clients do
		local prediction = client.prediction
		local controller = client.controller
		if prediction and controller and not client.frozen(h.t) then
			client.fixed:advance(FRAME, function(dt)
				local state = controller:getState()
				local move, sprint, aim, recover = client.plan(h.t, state)
				local tick = DuelNet.quantize(move, sprint, aim or state.facing, 0, recover == true)
				local seq = prediction:step(tick, dt)
				client.positions[seq] = controller:getState().position
			end)
			local packet = prediction:packet()
			if packet and not client.silent(h.t) then
				client.sent += 1
				if h.net.random() >= h.net.loss then
					table.insert(h.toServer, { at = h.t + delay(h), id = client.id, data = DuelNet.encodeInput(packet) })
				end
			end
		end
	end
	h.t += FRAME
	-- Server: packets that have arrived, then a Heartbeat.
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
	for _, message in h.session:drain() do
		-- Reliable and ordered: never lost, never ahead of an earlier message to the same client.
		local at = math.max(h.t + h.net.latency, h.lastReliable[message.to] or 0)
		h.lastReliable[message.to] = at
		table.insert(h.toClient, { at = at, id = message.to, control = message })
	end
	if h.frame % 2 == 0 then
		local pose = DuelNet.encodePose(h.t, h.session:poseSources())
		for _, client in h.clients do
			if h.net.random() >= h.net.loss then
				table.insert(h.toClient, { at = h.t + delay(h), id = client.id, pose = pose })
			end
		end
	end
	-- Clients: what has arrived (reliable messages in order).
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

-- Every seq the server still has in its history: the client's prediction for the same seq, and the worst gap.
local function worstGap(h: Harness, client: Client): (number, number)
	local f = fighter(h, client)
	local worst, compared = 0, 0
	for _, entry in f.history do
		if entry then
			local predicted = client.positions[entry.seq]
			if predicted then
				worst = math.max(worst, (predicted - entry.position).Magnitude)
				compared += 1
			end
		end
	end
	return worst, compared
end

local function still(): Plan
	return function()
		return NONE, false, nil, false
	end
end

local function forward(sprint: boolean, after: number?): Plan
	return function(t, state)
		if after and t < after then
			return NONE, false, nil, false
		end
		return state.facing.Magnitude > 0 and Vector3.new(state.facing.X, 0, state.facing.Z).Unit or NONE, sprint, nil, false
	end
end

-- -----------------------------------------------------------------------------------------------------------
-- Codecs

T.test("duel: a record quantizes the move and aim, and the server bounds it again", function()
	local tick = DuelNet.quantize(Vector3.new(0.7071, 0, -0.7071), true, Vector3.new(0, 0, -1), 0.3, true)
	local input = DuelNet.toInput(tick)
	T.check(input.move.Magnitude <= 1 + 1e-9, "move stays at most 1 long")
	T.near(input.move.X, 0.7071, 0.01, "move X")
	T.check(input.sprint and DuelNet.recovers(tick), "sprint and the Space press survive")
	local aim = input.aim :: Vector3
	T.near(aim.Z, -1, 1e-6, "aim forward")
	for _, angle in { 0.1, 1.7, 3.1, -2.4 } do
		local direction = Vector3.new(-math.sin(angle), 0, -math.cos(angle))
		local back = DuelNet.aimOf(DuelNet.quantize(NONE, false, direction, 0, false))
		T.check((back - direction).Magnitude < 1e-4, "aim round trip within 0.006 degrees")
	end
	-- A forged record (out of range) is clamped back to a unit move.
	local forged = DuelNet.toInput({ mx = 127, mz = 127, yaw = 0, pitch = 0, flags = 0 })
	T.near(forged.move.Magnitude, 1, 1e-9, "diagonal clamped to 1")
end)

T.test("duel: input packets round-trip and malformed ones are refused", function()
	local ticks = {}
	for i = 1, 5 do
		table.insert(ticks, DuelNet.quantize(Vector3.new(i / 10, 0, 0), i % 2 == 0, Vector3.new(1, 0, 0), -0.2, i == 3))
	end
	local packet = {
		first = 41,
		ticks = ticks,
		ack = 7,
		check = { seq = 45, position = Vector3.new(1.5, 14.4, -3.25), mode = 2 },
	}
	local decoded = DuelNet.decodeInput(DuelNet.encodeInput(packet)) :: DuelNet.InputPacket
	T.check(decoded ~= nil, "decodes")
	T.check(decoded.first == 41 and #decoded.ticks == 5 and decoded.ack == 7, "header")
	local check = decoded.check :: DuelNet.Check
	T.check(check.seq == 45 and check.mode == 2 and (check.position - packet.check.position).Magnitude < 1e-5, "check")
	for i, tick in ticks do
		local back = decoded.ticks[i]
		T.check(back.mx == tick.mx and back.mz == tick.mz and back.yaw == tick.yaw and back.flags == tick.flags, "tick " .. i)
	end
	T.check(DuelNet.decodeInput("hello") == nil, "not a buffer")
	T.check(DuelNet.decodeInput(buffer.create(5)) == nil, "short")
	local long = DuelNet.encodeInput(packet)
	local truncated = buffer.create(buffer.len(long) - 1)
	buffer.copy(truncated, 0, long, 0, buffer.len(truncated))
	T.check(DuelNet.decodeInput(truncated) == nil, "length mismatch")
	local many = {}
	for _ = 1, Duel.MaxBatch + 1 do
		table.insert(many, ticks[1])
	end
	T.check(DuelNet.decodeInput(DuelNet.encodeInput({ first = 1, ticks = many, ack = 0 })) == nil, "too many records")
	local nan = DuelNet.encodeInput({
		first = 1,
		ticks = { ticks[1] },
		ack = 0,
		check = { seq = 1, position = Vector3.new(0 / 0, 0, 0), mode = 1 },
	})
	T.check(DuelNet.decodeInput(nan) == nil, "a NaN check")
	local unknownFlags = DuelNet.encodeInput({ first = 1, ticks = { { mx = 0, mz = 0, yaw = 0, pitch = 0, flags = 255 } }, ack = 0 })
	T.check((DuelNet.decodeInput(unknownFlags) :: DuelNet.InputPacket).ticks[1].flags == 3, "unknown flag bits dropped")
end)

T.test("duel: pose snapshots round-trip, a fall and a get-up included, inside one unreliable packet", function()
	local a = Controller.new(world, spawns()[1].position, spawns()[1].facing)
	local b = Controller.new(world, spawns()[2].position, spawns()[2].facing)
	Drive.knockOver(b, Vector3.new(1, 0, 0))
	for _ = 1, 120 do
		b:step({ move = NONE, sprint = false }, STEP)
	end
	T.check(b:getState().mode == "Fallen", "b is down")
	local sources = {
		{ slot = 1, userId = 9000000001, lastSeq = 1234, stale = false, state = a:getState() },
		{ slot = 2, userId = -2, lastSeq = 77, stale = true, state = b:getState() },
	}
	local data = DuelNet.encodePose(1234.5, sources)
	local pose = DuelNet.decodePose(data) :: DuelNet.Pose
	T.check(pose ~= nil and #pose.fighters == 2, "decodes")
	T.near(pose.time, 1234.5, 1e-9, "server time")
	local fa, fb = pose.fighters[1], pose.fighters[2]
	T.check(fa.userId == 9000000001 and fa.lastSeq == 1234 and not fa.stale and fa.mode == "Upright", "fighter 1")
	T.check(fb.userId == -2 and fb.stale and fb.mode == "Fallen" and fb.fall ~= nil, "fighter 2 is down")
	T.check((fa.position - a:getState().position).Magnitude < 1e-4, "position")
	local fall = fb.fall :: DuelNet.PoseFall
	T.near(fall.angle, (b:getState().fall :: Controller.FallState).angle, 1e-5, "fall angle")
	-- A get-up adds its block too; the worst case still fits Roblox's unreliable payload (about 900 bytes).
	b.state.fall = b.state.fall :: Controller.FallState
	b.state.mode = "GettingUp"
	b.state.getUp = { from = fall.pivot, to = fall.pivot, fromAngle = 1, direction = fall.direction, elapsed = 0.2 }
	local worst = DuelNet.encodePose(1, sources)
	local decoded = DuelNet.decodePose(worst) :: DuelNet.Pose
	T.check(decoded.fighters[2].getUp ~= nil and decoded.fighters[2].fall ~= nil, "get-up and fall both carried")
	T.note(string.format("duel: pose packet %d bytes standing, %d with a get-up", buffer.len(data), buffer.len(worst)))
	T.check(buffer.len(worst) < 900, "two fighters fit one unreliable packet")
	local broken = buffer.create(buffer.len(data) - 3)
	buffer.copy(broken, 0, data, 0, buffer.len(broken))
	T.check(DuelNet.decodePose(broken) == nil, "a truncated snapshot is dropped")
end)

T.test("duel: a captured state restores into a controller that then moves exactly like the original", function()
	local original = Controller.new(world, Tuning.Arena.SpawnPosition, Tuning.Arena.SpawnFacing)
	for i = 1, 90 do
		original:step({ move = Vector3.new(0.3, 0, -0.95).Unit, sprint = i > 30 }, STEP)
	end
	local copy = Controller.new(world, Vector3.new(10, 0, 10), Vector3.new(1, 0, 0))
	DuelNet.restore(copy, DuelNet.capture(original:getState()))
	for i = 1, 240 do
		local input = { move = if i < 120 then Vector3.new(-1, 0, 0) else NONE, sprint = i < 60 }
		original:step(input, STEP)
		copy:step(input, STEP)
	end
	T.check(original:getState().position == copy:getState().position, "identical positions")
	T.check(original:getState().feet[1].position == copy:getState().feet[1].position, "identical feet")
	T.check(original:getState().events ~= copy:getState().events, "event logs stay separate")
end)

-- -----------------------------------------------------------------------------------------------------------
-- Slots and spawns

T.test("duel: two server-assigned slots with opposing spawns; a third player waits", function()
	local h = newHarness()
	local a = newClient(h, 101, still())
	local b = newClient(h, 102, still())
	local c = newClient(h, 103, still())
	run(h, 0.2)
	T.check(a.slot == 1 and b.slot == 2 and c.slot == nil and c.waiting, "join order decides the slot")
	local sa, sb = fighter(h, a).controller:getState(), fighter(h, b).controller:getState()
	T.near(sa.position.Z, 30, 1e-6, "slot 1 on the spawn pad")
	T.near(sb.position.Z, -30, 1e-6, "slot 2 mirrored through the crate")
	T.check(sa.facing:Dot(Vector3.new(0, 0, -1)) > 0.999 and sb.facing:Dot(Vector3.new(0, 0, 1)) > 0.999, "both face the crate")
	T.check(h.session:count() == 2, "two fighters")
end)

-- -----------------------------------------------------------------------------------------------------------
-- Movement parity and independence

T.test("duel: each fighter's server movement is its own prediction, and neither affects the other", function()
	local h = newHarness({ latency = 0.06, jitter = 0.03, loss = 0, random = rng(7) })
	-- A sprints straight at the crate and trips over it; B circles at a walk, strafing round it.
	local a = newClient(h, 1, forward(true, 0.1))
	local b = newClient(h, 2, function(t, state)
		local toCrate = Vector3.new(-state.position.X, 0, -state.position.Z)
		local aim = if toCrate.Magnitude > 0.5 then toCrate.Unit else state.facing
		local side = Vector3.new(-aim.Z, 0, aim.X)
		return if t < 1.5 then aim else side, false, aim, false
	end)
	run(h, 4)
	local gapA, nA = worstGap(h, a)
	local gapB, nB = worstGap(h, b)
	T.note(string.format("duel: worst predicted-vs-server gap A %.6f (%d seqs), B %.6f (%d seqs)", gapA, nA, gapB, nB))
	T.check(nA > 30 and nB > 30, "compared")
	T.check(gapA == 0 and gapB == 0, "prediction equals the server, step for step")
	T.check(fighter(h, a).corrections == 0 and fighter(h, b).corrections == 0, "no corrections")
	T.check(fighter(h, a).staleSteps == 0 and fighter(h, b).staleSteps == 0, "no neutral steps with 30 ms jitter")
	local sa = fighter(h, a).controller:getState()
	T.check(sa.counters.trips + sa.counters.scuffs >= 1, "A met the crate")
	-- B alone, the same records: the same result (A's presence changes nothing).
	local solo = newHarness({ latency = 0.06, jitter = 0.03, loss = 0, random = rng(7) })
	newClient(solo, 1, still())
	local b2 = newClient(solo, 2, b.plan)
	run(solo, 4)
	local soloB = fighter(solo, b2).controller:getState()
	local duelB = fighter(h, b).controller:getState()
	T.note(string.format("duel: B with A sprinting vs B alone: %.6f studs apart", (soloB.position - duelB.position).Magnitude))
	T.check(fighter(solo, b2).nextSeq == fighter(h, b).nextSeq, "same records stepped")
	T.check(soloB.position == duelB.position, "independent fighters")
end)

T.test("duel: both sprint into the crate from opposite sides, pass through each other's space, and agree", function()
	local h = newHarness({ latency = 0.04, jitter = 0.02, loss = 0, random = rng(3) })
	local a = newClient(h, 1, forward(true, 0.05))
	local b = newClient(h, 2, forward(true, 0.05))
	local minGap = math.huge
	for _ = 1, 150 do
		frame(h)
		local pa = fighter(h, a).controller:getState().position
		local pb = fighter(h, b).controller:getState().position
		minGap = math.min(minGap, Vector3.new(pa.X - pb.X, 0, pa.Z - pb.Z).Magnitude)
	end
	local sa, sb = fighter(h, a).controller:getState(), fighter(h, b).controller:getState()
	T.note(
		string.format(
			"duel: A trips %d scuffs %d stumbles %d at z %.1f; B trips %d scuffs %d stumbles %d at z %.1f; closest %.2f studs",
			sa.counters.trips,
			sa.counters.scuffs,
			sa.counters.stumbles,
			sa.position.Z,
			sb.counters.trips,
			sb.counters.scuffs,
			sb.counters.stumbles,
			sb.position.Z,
			minGap
		)
	)
	T.check(sa.counters.trips >= 1 and sb.counters.trips >= 1, "each trips on its own face of the crate")
	T.check(worstGap(h, a) == 0 and worstGap(h, b) == 0, "both predictions exact")
end)

T.test("duel: 20% loss and jitter: resends cover it, no corrections, the opponent's view tracks the server", function()
	local h = newHarness({ latency = 0.05, jitter = 0.04, loss = 0.2, random = rng(11) })
	local a = newClient(h, 1, function(t, _state)
		local phase = math.floor(t / 0.7) % 4
		local dirs = { Vector3.new(0, 0, -1), Vector3.new(1, 0, 0), Vector3.new(0, 0, 1), Vector3.new(-1, 0, 0) }
		return dirs[phase + 1], phase % 2 == 0, nil, false
	end)
	local b = newClient(h, 2, still())
	local worstView = 0
	local held, drawn = 0, 0
	for i = 1, 240 do
		frame(h)
		if i > 30 then
			-- B draws A InterpDelay behind the newest snapshot it can expect; compare with the newest it has.
			local renderTime = b.poses:renderTime(h.t)
			drawn += 1
			if renderTime >= b.poses.newest then
				held += 1 -- nothing newer to blend toward: the pose is held this frame
			end
			local sampled = b.poses:sample(1, renderTime)
			if sampled then
				local lagged = b.poses:sample(1, b.poses.newest)
				if lagged then
					worstView = math.max(worstView, (sampled.position - lagged.position).Magnitude)
				end
			end
		end
	end
	local f = fighter(h, a)
	T.note(
		string.format(
			"duel: 20%% loss: %d packets sent, %d arrived, %d duplicates, %d stale steps, %d corrections; B's view of A trails by up to %.2f studs, held on %d of %d frames",
			a.sent,
			f.packets,
			f.duplicates,
			f.staleSteps,
			f.corrections,
			worstView,
			held,
			drawn
		)
	)
	T.check(held <= drawn * 0.1, "the opponent is nearly always blended between two snapshots")
	T.check(f.staleSteps == 0 and f.corrections == 0, "redundant records cover 20% loss")
	T.check(worstGap(h, a) == 0, "prediction exact")
	T.check(worstView < 25 * (Duel.InterpDelay + 0.04), "the opponent is drawn about InterpDelay behind, no more")
end)

-- -----------------------------------------------------------------------------------------------------------
-- Stale input, corrections and server-side events

T.test("duel: input that goes stale is cleared on the server, and the client is corrected when it returns", function()
	local h = newHarness({ latency = 0.05, jitter = 0, loss = 0, random = rng(5) })
	-- B sprints, then its packets are lost for 1 s while it keeps sprinting locally.
	local b = newClient(h, 2, forward(true, 0.05), function(t)
		return t >= 1.0 and t < 2.0
	end)
	local a = newClient(h, 1, still())
	run(h, 1.4)
	local f = fighter(h, b)
	local during = f.controller:getState()
	T.check(f.stale and f.staleSteps > 0, "stepping neutral while stale")
	run(h, 0.55) -- still inside the stall
	local stopped = f.controller:getState().velocity.Magnitude
	T.note(string.format("duel: stalled sprinter stopped to %.2f studs/s on the server (%d neutral steps)", stopped, f.staleSteps))
	T.check(stopped < 0.5, "a stale sprinter stops: its input was cleared")
	T.check(during.mode == "Upright" or during.mode == "Stumble", "still on its feet")
	run(h, 1.0)
	local prediction = b.prediction :: Prediction.Prediction
	T.check(f.corrections >= 1 and prediction.corrections >= 1, "corrected after the stall")
	T.check(not f.stale, "fresh input again")
	-- After the correction the prediction matches the server again.
	local fresh = 0
	local worst = 0
	for _, entry in f.history do
		if entry and entry.seq > prediction.ack then
			local predicted = b.positions[entry.seq]
			if predicted then
				fresh += 1
				worst = math.max(worst, (predicted - entry.position).Magnitude)
			end
		end
	end
	T.note(string.format("duel: after the correction %d seqs compared, worst gap %.6f", fresh, worst))
	T.check(fresh > 10 and worst <= Duel.CheckTolerance, "back in step")
	T.check(fighter(h, a).corrections == 0, "the other fighter is untouched")
end)

T.test("duel: after a 1 s client hitch the client falls behind the server's numbering and catches up once", function()
	local h = newHarness({ latency = 0.08, jitter = 0.02, loss = 0, random = rng(13) })
	local b = newClient(
		h,
		2,
		function(t, state)
			local phase = math.floor(t / 0.8) % 2
			return if phase == 0 then Vector3.new(1, 0, 0) else Vector3.new(-1, 0, 0), false, state.facing, false
		end,
		nil,
		function(t)
			return t >= 1.0 and t < 2.0
		end
	)
	newClient(h, 1, still())
	run(h, 4.0)
	local f = fighter(h, b)
	local prediction = b.prediction :: Prediction.Prediction
	local fresh, worst = 0, 0
	for _, entry in f.history do
		if entry and entry.seq > prediction.ack then
			local predicted = b.positions[entry.seq]
			if predicted then
				fresh += 1
				worst = math.max(worst, (predicted - entry.position).Magnitude)
			end
		end
	end
	T.note(
		string.format(
			"duel: 1 s hitch: %d neutral steps, %d corrections, then %d seqs compared, worst gap %.6f, stale now %s",
			f.staleSteps,
			f.corrections,
			fresh,
			worst,
			tostring(f.stale)
		)
	)
	T.check(f.staleSteps > 0 and f.corrections >= 1 and f.corrections <= 3, "one catch-up, not a correction loop")
	T.check(not f.stale and fresh > 10 and worst <= Duel.CheckTolerance, "back in step")
end)

T.test("duel: a fall decided on the server reaches the client, Space gets it up, and both agree", function()
	local h = newHarness({ latency = 0.05, jitter = 0.01, loss = 0, random = rng(9) })
	local downAt: number? = nil
	local a = newClient(h, 1, function(t, state)
		if state.mode == "Fallen" then
			downAt = downAt or t
			-- Space every 0.25 s once it has been down a while.
			return NONE, false, nil, (t - (downAt :: number)) > 1.2 and math.floor(t * 4) ~= math.floor((t - FRAME) * 4)
		end
		return if t < 0.6 then Vector3.new(0, 0, -1) else NONE, false, nil, false
	end)
	local b = newClient(h, 2, still())
	run(h, 0.8)
	-- A hard hit on the server only (the stand-in for a later phase's shove): the client never saw it coming.
	Drive.knockOver(fighter(h, a).controller, Vector3.new(1, 0, 0))
	local sawFall = false
	local bSawFall = false
	local stoodUp = false
	for _ = 1, 60 * 6 do
		frame(h)
		local state = (a.controller :: Controller.Controller):getState()
		sawFall = sawFall or state.mode == "Fallen"
		local seen = b.poses:latest(1)
		bSawFall = bSawFall or (seen ~= nil and seen.mode == "Fallen")
		if sawFall and fighter(h, a).controller:getState().mode == "Upright" and state.mode == "Upright" then
			stoodUp = true
		end
	end
	local server = fighter(h, a).controller:getState()
	local client = (a.controller :: Controller.Controller):getState()
	T.note(
		string.format(
			"duel: fall corrected %d time(s); server %s at %s, client %s, %.4f studs apart",
			fighter(h, a).corrections,
			server.mode,
			tostring(server.position),
			client.mode,
			(server.position - client.position).Magnitude
		)
	)
	T.check(sawFall and bSawFall, "the fall shows on both clients")
	T.check(stoodUp and server.counters.getUps >= 1, "Space got it up on the server")
	T.check(server.mode == client.mode and (server.position - client.position).Magnitude <= Duel.CheckTolerance, "agree")
	T.check(fighter(h, b).corrections == 0, "the opponent was not disturbed")
end)

-- -----------------------------------------------------------------------------------------------------------
-- Bounds: duplicates, the future, speed-ups

T.test("duel: duplicate, stale and far-future records are ignored; a fast client cannot outrun server time", function()
	local session = DuelSession.new(world, spawns())
	session:join(1, "fast")
	session:drain()
	local tick = DuelNet.quantize(Vector3.new(0, 0, -1), true, Vector3.new(0, 0, -1), 0, false)
	local function batch(first: number, count: number): DuelNet.InputPacket
		local ticks = {}
		for _ = 1, count do
			table.insert(ticks, tick)
		end
		return { first = first, ticks = ticks, ack = 0 }
	end
	session:receive(1, batch(1, 10))
	session:step(10 / 120)
	local f = session:fighterOf(1) :: DuelSession.Fighter
	T.check(f.nextSeq == 11, "ten records stepped")
	session:receive(1, batch(5, 10)) -- 5..10 already stepped, 11..14 new
	T.check(f.duplicates == 6, "already-stepped records are duplicates")
	session:receive(1, batch(11 + Duel.MaxQueue, 3))
	T.check(f.dropped == 3, "records beyond the queue are dropped")
	-- A client sending records twice as fast as real time, for 2 s of server time.
	local seq = 15
	for _ = 1, 120 do
		session:receive(1, batch(seq, 4))
		seq += 4
		session:step(1 / 60)
	end
	local stepped = f.nextSeq - 15
	T.note(string.format("duel: a client sending 240 records/s got %d steps in 2 s of server time", stepped))
	T.check(stepped <= 2 * 120 + 12, "never more than server time allows")
	-- Packet rate limit: a flood in one frame is cut off.
	local before = f.limited
	for _ = 1, Duel.MaxPacketsPerSecond * 2 do
		session:receive(1, batch(seq, 1))
	end
	T.check(f.limited > before, "packet flood limited")
end)

-- -----------------------------------------------------------------------------------------------------------
-- Disconnect and cleanup

T.test("duel: a disconnect frees the slot and its input; the waiting player gets a fresh fighter there", function()
	local h = newHarness()
	local a = newClient(h, 1, forward(true, 0.05))
	local b = newClient(h, 2, still())
	local c = newClient(h, 3, still())
	run(h, 1.0)
	local old = fighter(h, a)
	T.check(next(old.queue) ~= nil or old.nextSeq > 1, "A was running")
	h.session:leave(a.id)
	table.remove(h.clients, 1)
	T.check(next(old.queue) == nil and next(old.checks) == nil, "A's queued input and checks are cleared")
	run(h, 0.3)
	T.check(c.slot == 1, "the waiting player takes slot 1")
	local fresh = fighter(h, c)
	local state = fresh.controller:getState()
	T.near(state.position.Z, 30, 1e-6, "at slot 1's spawn")
	T.check(state.velocity.Magnitude == 0 and state.mode == "Upright", "a fresh stance, not A's sprint")
	T.check(fresh ~= old and fresh.nextSeq <= 40 and fresh.correctionSeq == 0, "new numbering from 1")
	-- B saw A's slot empty out, then the newcomer: never a blend between them.
	run(h, 0.3)
	local seen = b.poses:latest(1)
	T.check(seen ~= nil and seen.userId == 3, "B's slot 1 is the newcomer")
	local sampled = b.poses:sample(1, b.poses.newest - Duel.InterpDelay)
	T.check(sampled ~= nil and (sampled.position - state.position).Magnitude < 0.5, "drawn at the newcomer's spawn")
	T.check(fighter(h, b).corrections == 0, "B untouched")
	-- Leaving with nobody waiting: the slot stays empty; an unknown player's packet is refused.
	h.session:leave(c.id)
	T.check(h.session:count() == 1 and h.session.slots[1] == nil, "slot 1 empty")
	local ok, why = h.session:receive(3, { first = 1, ticks = { DuelNet.neutral(nil) }, ack = 0 })
	T.check(not ok and why == "no slot", "a gone player's input is refused")
end)

T.test("duel: a restarted client resyncs from the server's current state", function()
	local h = newHarness()
	local a = newClient(h, 1, forward(false, 0.05))
	newClient(h, 2, still())
	run(h, 1.0)
	-- The client script restarts: a new prediction knows nothing until it asks.
	a.controller, a.prediction = nil, nil
	run(h, 0.1)
	h.session:resync(1)
	run(h, 0.5)
	local prediction = a.prediction :: Prediction.Prediction
	T.check(prediction ~= nil, "assigned again")
	local f = fighter(h, a)
	local server = f.controller:getState()
	local client = (a.controller :: Controller.Controller):getState()
	T.check((server.position - client.position).Magnitude < 2, "the client picked up where the server is")
	T.check(f.corrections == 0 or prediction.corrections >= 1, "any later correction was applied")
end)

-- -----------------------------------------------------------------------------------------------------------
-- The opponent's smoothing

T.test("duel: the opponent is interpolated between snapshots and a fall starts on the snapshot that has it", function()
	local poses = PoseBuffer.new()
	local c = Controller.new(world, Tuning.Arena.SpawnPosition, Tuning.Arena.SpawnFacing)
	local function snapshot(time: number)
		poses:push(
			DuelNet.decodePose(DuelNet.encodePose(time, { { slot = 2, userId = 5, lastSeq = 1, stale = false, state = c:getState() } })) :: DuelNet.Pose
		)
	end
	snapshot(10)
	local p0 = c:getState().position
	for _ = 1, 4 do
		c:step({ move = Vector3.new(1, 0, 0), sprint = false }, STEP)
	end
	snapshot(10.1)
	local p1 = c:getState().position
	local mid = poses:sample(2, 10.05) :: Controller.State
	T.check(((p0 + p1) * 0.5 - mid.position).Magnitude < 1e-4, "halfway between snapshots")
	T.check(((poses:sample(2, 99) :: Controller.State).position - p1).Magnitude < 1e-4, "past the newest: held, not guessed")
	poses:push({ time = 10.05, fighters = {} })
	T.check(poses.late == 1, "an out-of-order snapshot is dropped")
	Drive.knockOver(c, Vector3.new(0, 0, 1))
	c:step({ move = NONE, sprint = false }, STEP)
	snapshot(10.2)
	local between = poses:sample(2, 10.15) :: Controller.State
	T.check(between.mode == "Fallen" and between.fall ~= nil, "a mode change uses the newer snapshot")
	-- The slot empties when the fighter leaves.
	poses:push({ time = 10.3, fighters = {} })
	T.check(poses:sample(2, 10.3) == nil, "gone")
end)
