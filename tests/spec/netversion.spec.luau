--!strict
-- Wire version 8 (the layout grew after 7: two swing bytes and a 5-byte shove section per fighter): both codecs
-- round-trip, any other version and every truncation is rejected without an error. Offline only.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local DuelNet = require(Shared.DuelNet)
local DuelSession = require(Shared.DuelSession)
local Shove = require(Shared.Shove)

local world = World.fromLayout(Tuning.Arena.Boxes)
local NORTH, SOUTH = Vector3.new(0, 0, -1), Vector3.new(0, 0, 1)

local HOLD: DuelNet.HandReport = DuelNet.quantizeHand({
	item = Vector3.new(1.2, 4.2, -1.0),
	right = Vector3.new(1, 0, 0),
	up = Vector3.new(0, 1, 0),
	view = Vector3.new(3, 6.3, 14),
}) :: DuelNet.HandReport

local function inputPacket(throws: boolean): buffer
	local plain = DuelNet.quantize(NORTH, true, NORTH, 1.2, true, { shove = true, swingCancel = true, primaryUp = true })
	local thrown = DuelNet.quantize(NORTH, false, SOUTH, -1.2, false, { throw = true, powerDown = true, pickup = 3 })
	return DuelNet.encodeInput({
		first = 7,
		ticks = { plain, thrown },
		ack = 9,
		check = { seq = 8, position = Vector3.new(1, 2, 3), mode = 2 },
		hand = HOLD,
		throws = if throws then { { seq = 8, hand = HOLD } } else nil,
	})
end

-- Two fighters; slot 1 carries the fields version 8 added, at their edge values; slot 2 is idle with zeros.
local function sources(): ({ DuelNet.PoseSource }, { DuelNet.PoseItem })
	local session = DuelSession.new(world, {
		{ position = Vector3.new(0, 0, 0), facing = NORTH },
		{ position = Vector3.new(0, 0, -6), facing = SOUTH },
	})
	session:join(1, "a")
	session:join(2, "b")
	session:drain()
	local list = session:poseSources()
	local swing = table.clone(list[1].swing :: DuelNet.SwingState)
	swing.phase = "Recovery"
	swing.kind = "Committed"
	swing.locked = false
	swing.interrupted = true
	swing.interrupts = 65535
	swing.swings, swing.hits = 65535, 1
	swing.side = -1
	list[1].swing = swing
	list[1].shove = { shoves = 255, shoved = 255, result = 4, cooldown = Shove.fromTicks(255), recovery = Shove.fromTicks(255) }
	list[2].shove = { shoves = 0, shoved = 0, result = 0, cooldown = 0, recovery = 0 }
	return list, session:poseItems()
end

local function posePacket(): buffer
	local list, items = sources()
	return DuelNet.encodePose(12.5, list, items)
end

local function copy(b: buffer, length: number): buffer
	local out = buffer.create(length)
	buffer.copy(out, 0, b, 0, math.min(length, buffer.len(b)))
	return out
end

-- Decoding must never error: a rejected packet is a nil, in the server's handler as in the client's.
local function input(data: any): (DuelNet.InputPacket?, string)
	local ok, packet, why = pcall(DuelNet.decodeInput, data)
	T.check(ok, "decodeInput errored: " .. tostring(packet))
	return packet, why
end

local function pose(data: any): DuelNet.Pose?
	local ok, result = pcall(DuelNet.decodePose, data)
	T.check(ok, "decodePose errored: " .. tostring(result))
	return result
end

T.test("netversion: version 8, and both codecs write it first", function()
	T.check(DuelNet.VERSION == 8, "wire version 8")
	T.check(buffer.readu8(inputPacket(true), 0) == 8, "input")
	T.check(buffer.readu8(posePacket(), 0) == 8, "pose")
end)

T.test("netversion: the input codec round-trips (shove, cancel, release, throw sample)", function()
	local packet = input(inputPacket(true)) :: DuelNet.InputPacket
	T.check(packet ~= nil and packet.first == 7 and packet.ack == 9 and #packet.ticks == 2, "header")
	local a, b = packet.ticks[1], packet.ticks[2]
	T.check(DuelNet.shoves(a) and DuelNet.swingCancel(a) and DuelNet.primaryUp(a) and DuelNet.recovers(a), "first tick's edges")
	T.check(DuelNet.throws(b) and DuelNet.powerDown(b) and DuelNet.pickupOf(b) == 3 and not DuelNet.shoves(b), "second tick's")
	T.check(packet.check ~= nil and packet.check.seq == 8 and packet.check.mode == 2, "check")
	T.check(packet.hand ~= nil and packet.throws ~= nil and #packet.throws == 1 and packet.throws[1].seq == 8, "trailers")
end)

T.test("netversion: the pose round-trips the swing's interrupt fields and all five shove bytes, at 0 and 255", function()
	local decoded = pose(posePacket()) :: DuelNet.Pose
	T.check(decoded ~= nil and #decoded.fighters == 2 and decoded.time == 12.5, "two fighters")
	local a, b = decoded.fighters[1], decoded.fighters[2]
	T.check(a.swing.interrupts == 65535 and a.swing.interrupted == true and a.swing.swings == 65535, "interrupts")
	T.check(a.swing.phase == "Recovery" and a.swing.kind == "Committed" and a.swing.side == -1 and not a.swing.locked, "swing")
	T.check(a.shove.shoves == 255 and a.shove.shoved == 255 and a.shove.result == 4, "counters and result")
	T.check(Shove.toTicks(a.shove.cooldown) == 255 and Shove.toTicks(a.shove.recovery) == 255, "255 ticks")
	T.check(b.shove.shoves == 0 and b.shove.shoved == 0 and b.shove.result == 0, "zero counters")
	T.check(b.shove.cooldown == 0 and b.shove.recovery == 0, "0 ticks")
	T.check(b.swing.interrupts == 0 and b.swing.interrupted == false and b.swing.phase == "Idle", "idle swing")
end)

T.test("netversion: every other version byte is rejected by both decoders", function()
	local sent, snapshot = inputPacket(true), posePacket()
	for version = 0, 255 do
		if version ~= DuelNet.VERSION then
			local a, b = copy(sent, buffer.len(sent)), copy(snapshot, buffer.len(snapshot))
			buffer.writeu8(a, 0, version)
			buffer.writeu8(b, 0, version)
			local packet, why = input(a)
			T.check(packet == nil and why == "version", "input version " .. version .. ": " .. why)
			T.check(pose(b) == nil, "pose version " .. version)
		end
	end
end)

T.test("netversion: truncated packets are rejected without an error", function()
	local snapshot = posePacket()
	for length = 0, buffer.len(snapshot) - 1 do
		T.check(pose(copy(snapshot, length)) == nil, "pose cut to " .. length)
	end
	-- An input packet's trailers are told apart by length, so a cut exactly at a trailer's edge is a valid shorter packet.
	local full = inputPacket(true)
	local base = 27 + 7 * 2
	local valid = { [base] = true, [base + 18] = true }
	for length = 0, buffer.len(full) - 1 do
		local packet = input(copy(full, length))
		T.check((packet ~= nil) == (valid[length] == true), "input cut to " .. length)
	end
end)

T.test("netversion: non-buffers and random bytes under the current version never error", function()
	for _, data in { 1, "x", true, {} } :: { any } do
		T.check(input(data) == nil and pose(data) == nil, "not a buffer")
	end
	T.check(input(nil) == nil and pose(nil) == nil, "nil")
	local seed = 1
	for _ = 1, 3000 do
		seed = (seed * 48271) % 2147483647
		local length = 1 + seed % 420
		local b = buffer.create(length)
		for at = 0, length - 1 do
			seed = (seed * 48271) % 2147483647
			buffer.writeu8(b, at, seed % 256)
		end
		buffer.writeu8(b, 0, DuelNet.VERSION)
		input(b)
		pose(b)
	end
end)
