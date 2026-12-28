--!strict
-- Pass 4: what the duel sends over the network, and how. Pure (buffers, Vector3 and numbers), so the client, the
-- server and the offline specs share one definition.
--
--   Tick       one fixed step of a fighter's intent, quantized: planar move, sprint, aim yaw and pitch, the Space
--              press. The client quantizes before it predicts, so its own robot and the server's run the same input.
--   Input      client -> server, unreliable: the records not yet consumed (newest last, at most Duel.MaxBatch), the
--              generation of the last correction the client applied, and a check (the predicted position and mode
--              after the newest record).
--   Pose       server -> every client, unreliable: each fighter's pose fields for drawing it, at Duel.PoseRate.
--   capture    a deep copy of a Controller state (no event log or counters) for a correction, sent reliably;
--              `restore` puts one into a Controller.

local Tuning = require(script.Parent.Tuning)
local Controller = require(script.Parent.Controller)
local PracticeTarget = require(script.Parent.PracticeTarget)
local Swing = require(script.Parent.Swing)
local Shove = require(script.Parent.Shove)

local Duel = Tuning.Duel

local DuelNet = {}

-- The wire layout's number: the first byte of every input packet and pose snapshot. A decoder rejects any other value
-- (decodeInput returns nil, "version"; decodePose returns nil), and nothing is read past it.
--   8  the pose layout grew after 7: two swing bytes (u16 interrupts; the interrupted-recovery bit uses a spare bit of
--      the item byte) and a 5-byte shove section per fighter (shoves, shoved, result, cooldown ticks, recovery ticks).
--      The input packet's layout is unchanged; SHOVE_BIT uses a spare bit of flags2.
-- Client and server must be deployed together: across versions the server drops every input and the client every pose.
-- The reliable correction messages are Lua tables and carry no version.
DuelNet.VERSION = 8
DuelNet.MODES = { "Upright", "Stumble", "Fallen", "GettingUp" } :: { Controller.Mode }
local MODE_CODE: { [string]: number } = {}
for code, mode in DuelNet.MODES do
	MODE_CODE[mode] = code
end

local TWO_PI = 2 * math.pi
local PITCH_RANGE = math.pi / 2
local SPRINT_BIT = 1
local RECOVER_BIT = 2
local POWER_DOWN_BIT = 4 -- the power key (right mouse) went down on this step
local POWER_UP_BIT = 8 -- the power key came up on this step
local THROW_BIT = 16 -- the throw key (left mouse) was pressed on this step
local PICKUP_SHIFT = 32 -- bits 32 and 64: the item index (0 none, 1..3) E was pressed for on this step
local PICKUP_MASK = 3
local FLAG_MASK = 127
-- flags2 (Pass 4 Phase 3): the left button's release, a cancelled swing, and two bits reserved for Phase C.
local PRIMARY_UP_BIT = 1 -- the left button came up on this step
local SWING_CANCEL_BIT = 2 -- call off a swing still Held (focus lost, cursor freed, or Throw Prep pressed: a feint); ignored in any other phase
local SHOVE_BIT = 4 -- F or the touch Shove button went down (Phase 10)
local DODGE_BIT = 8 -- reserved (Phase C): Space while upright, dodge
local FLAG2_MASK = 15
local UP = Vector3.new(0, 1, 0)

DuelNet.SPRINT_BIT = SPRINT_BIT
DuelNet.RECOVER_BIT = RECOVER_BIT
DuelNet.POWER_DOWN_BIT = POWER_DOWN_BIT
DuelNet.POWER_UP_BIT = POWER_UP_BIT
DuelNet.THROW_BIT = THROW_BIT
DuelNet.PRIMARY_DOWN_BIT = THROW_BIT -- Phase 3: the left button went down (a throw if one is pending, else a sword press)
DuelNet.PRIMARY_UP_BIT = PRIMARY_UP_BIT
DuelNet.SWING_CANCEL_BIT = SWING_CANCEL_BIT
DuelNet.SHOVE_BIT = SHOVE_BIT
DuelNet.DODGE_BIT = DODGE_BIT

export type Tick = {
	mx: number, -- planar move X, -127..127 (world space, camera-relative input already resolved)
	mz: number, -- planar move Z
	yaw: number, -- aim yaw, 0..65535 over a full turn (the CameraRig convention: forward = (-sin, 0, -cos))
	pitch: number, -- aim pitch, -127..127 over +-90 degrees (unused by movement; later phases aim with it)
	flags: number, -- SPRINT_BIT, RECOVER_BIT, POWER_DOWN_BIT, POWER_UP_BIT, THROW_BIT (= PRIMARY_DOWN_BIT), the pickup index in bits 32 and 64
	flags2: number, -- PRIMARY_UP_BIT, SWING_CANCEL_BIT, SHOVE_BIT (DODGE_BIT is reserved)
}

-- The edges one step carries besides movement (all optional): the power key went down or up, the primary (left) button
-- went down (`throw`: a throw if one is pending, else a sword press) or came up (`primaryUp`), a drawn swing was
-- called off while still Held (`swingCancel`: a feint, ignored in any later phase), and E was pressed aimed at item `pickup` (1..3, the position in Tuning.Pickups.Items; 0 or nil: none).
export type Actions = {
	powerDown: boolean?,
	powerUp: boolean?,
	throw: boolean?,
	primaryUp: boolean?,
	swingCancel: boolean?,
	pickup: number?,
	shove: boolean?, -- F or the Shove button was pressed (Phase 10)
}

-- A held item's pose and the camera, in the fighter's BODY frame (see DuelNet.toBody): what the server needs to launch
-- or drop the item from where the client's hand holds it.
export type HandReport = { item: Vector3, right: Vector3, up: Vector3, view: Vector3 }

export type HandMode = "Idle" | "Charging" | "Set"
-- One fighter's item hand (DuelItems steps it): `held` is 0 or the item's index in Tuning.Pickups.Items.
export type Hand = { held: number, mode: HandMode, throwHeld: number, setCharge: number }

export type ItemStatus = "Grounded" | "Held" | "InFlight"
-- A flying item struck a fighter or the arena (Pass 4 Task 2 Phase 4). `serial` rises per item for the whole session and
-- never resets on a throw: a client shows the cue when the serial changes (a first snapshot only records it). `target` is
-- the slot struck (0: the arena), `region` the FighterBody region (nil for the arena), `speed` the speed into the surface.
-- assignment: the hit fighter's assignment id (PoseFighter.assignment), 0 for an arena impact (target 0)
export type ItemImpact = { serial: number, target: number, assignment: number, region: string?, point: Vector3, speed: number }
export type PoseItem = {
	index: number,
	id: string,
	status: ItemStatus,
	holder: number, -- the slot holding it (0 when not Held)
	throws: number,
	position: Vector3,
	right: Vector3,
	up: Vector3,
	impact: ItemImpact?, -- the item's newest impact (nil before its first); == impacts[#impacts]
	impacts: { ItemImpact }?, -- its recent impacts, oldest first, consecutive serials, at most Duel.ImpactHistory (nil before the first)
}

export type ThrowSample = { seq: number, hand: HandReport }

export type Check = { seq: number, position: Vector3, mode: number }

export type InputPacket = {
	first: number, -- seq of ticks[1]
	ticks: { Tick },
	ack: number, -- generation of the last correction (or assignment) the client applied
	check: Check?, -- the client's predicted state after the newest tick
	hand: HandReport?, -- while holding an item: where the hand holds it and where the camera is (body frame)
	-- The launch sample captured when each throw record was created, in the same body frame as `hand`. Ascending seq,
	-- each within [first, first + #ticks - 1] and on a record with THROW_BIT. The client sends the identical entry for a
	-- seq in every batch that resends it. At most DuelNet.MaxThrowSamples; nil or empty means none.
	throws: { ThrowSample }?,
}

function DuelNet.modeCode(mode: string): number
	return MODE_CODE[mode] or 0
end

local function finite(x: number): boolean
	return x == x and math.abs(x) < 1e6
end

local function round(x: number): number
	return math.floor(x + 0.5)
end

-- Quantize one fixed step of intent. `move` is planar and at most 1 long; `aim` is a planar direction.
function DuelNet.quantize(move: Vector3, sprint: boolean, aim: Vector3, pitch: number, recover: boolean, actions: Actions?): Tick
	local yaw = math.atan2(-aim.X, -aim.Z) % TWO_PI
	return {
		mx = math.clamp(round(move.X * 127), -127, 127),
		mz = math.clamp(round(move.Z * 127), -127, 127),
		yaw = round(yaw / TWO_PI * 65536) % 65536,
		pitch = math.clamp(round(pitch / PITCH_RANGE * 127), -127, 127),
		flags = (if sprint then SPRINT_BIT else 0)
			+ (if recover then RECOVER_BIT else 0)
			+ (if actions and actions.powerDown then POWER_DOWN_BIT else 0)
			+ (if actions and actions.powerUp then POWER_UP_BIT else 0)
			+ (if actions and actions.throw then THROW_BIT else 0)
			+ (if actions and actions.pickup then math.clamp(math.floor(actions.pickup), 0, PICKUP_MASK) * PICKUP_SHIFT else 0),
		flags2 = (if actions and actions.primaryUp then PRIMARY_UP_BIT else 0) + (if actions and actions.swingCancel
			then SWING_CANCEL_BIT
			else 0) + (if actions and actions.shove then SHOVE_BIT else 0),
	}
end

-- No move, no sprint, no press; the last aim held. What the server steps when a fighter's input is stale.
function DuelNet.neutral(last: Tick?): Tick
	return { mx = 0, mz = 0, yaw = if last then last.yaw else 0, pitch = if last then last.pitch else 0, flags = 0, flags2 = 0 }
end

-- A neutral record aimed along `facing` (planar), pitch level: where a new fighter's aim starts.
function DuelNet.aimed(facing: Vector3): Tick
	return DuelNet.quantize(Vector3.new(0, 0, 0), false, facing, 0, false)
end

-- Aim yaw in radians [0, 2pi) from the quantized u16 (the CameraRig convention: forward = (-sin, 0, -cos)).
function DuelNet.yawRadians(yaw: number): number
	return yaw / 65536 * TWO_PI
end

-- Aim pitch in radians (+-PITCH_RANGE) from the quantized i8.
function DuelNet.pitchRadians(pitch: number): number
	return pitch / 127 * PITCH_RANGE
end

function DuelNet.aimOf(tick: Tick): Vector3
	local yaw = DuelNet.yawRadians(tick.yaw)
	return Vector3.new(-math.sin(yaw), 0, -math.cos(yaw))
end

function DuelNet.pitchOf(tick: Tick): number
	return DuelNet.pitchRadians(tick.pitch)
end

function DuelNet.recovers(tick: Tick): boolean
	return bit32.band(tick.flags, RECOVER_BIT) ~= 0
end

function DuelNet.powerDown(tick: Tick): boolean
	return bit32.band(tick.flags, POWER_DOWN_BIT) ~= 0
end

function DuelNet.powerUp(tick: Tick): boolean
	return bit32.band(tick.flags, POWER_UP_BIT) ~= 0
end

function DuelNet.throws(tick: Tick): boolean
	return bit32.band(tick.flags, THROW_BIT) ~= 0
end

-- The left button went down on this step (the same bit as `throws`).
function DuelNet.primaryDown(tick: Tick): boolean
	return bit32.band(tick.flags, THROW_BIT) ~= 0
end

function DuelNet.primaryUp(tick: Tick): boolean
	return bit32.band(tick.flags2, PRIMARY_UP_BIT) ~= 0
end

function DuelNet.swingCancel(tick: Tick): boolean
	return bit32.band(tick.flags2, SWING_CANCEL_BIT) ~= 0
end

-- F (or the touch Shove button) was pressed on this step.
function DuelNet.shoves(tick: Tick): boolean
	return bit32.band(tick.flags2, SHOVE_BIT) ~= 0
end

-- The item index (0..3) E was pressed for on this step; 0 when there was no press.
function DuelNet.pickupOf(tick: Tick): number
	return bit32.band(bit32.rshift(tick.flags, 5), PICKUP_MASK)
end

-- The 3D look direction the record's quantized yaw and pitch stand for (unit): the CameraRig convention, camera
-- rotation = Angles(0, yaw, 0) * Angles(pitch, 0, 0), so positive pitch looks up and forward = (-sin yaw, 0, -cos yaw).
function DuelNet.lookOf(tick: Tick): Vector3
	local yaw = DuelNet.yawRadians(tick.yaw)
	local pitch = DuelNet.pitchOf(tick)
	local flat = math.cos(pitch)
	return Vector3.new(-math.sin(yaw) * flat, math.sin(pitch), -math.cos(yaw) * flat)
end

-- ---------------------------------------------------------------------------------------------------------
-- The body frame: origin = the fighter's position, local -Z = its planar facing, local Y = up, local X = right
-- (like a CFrame looking along its facing). Hand reports travel in it so they stay valid as the body moves.

local function bodyAxes(facing: Vector3): (Vector3, Vector3)
	local flat = Vector3.new(facing.X, 0, facing.Z)
	local forward = if flat.Magnitude > 1e-6 then flat.Unit else Vector3.new(0, 0, -1)
	return forward, forward:Cross(UP)
end

function DuelNet.toBody(position: Vector3, facing: Vector3, v: Vector3, isPoint: boolean): Vector3
	local forward, right = bodyAxes(facing)
	local d = if isPoint then v - position else v
	return Vector3.new(d:Dot(right), d.Y, -d:Dot(forward))
end

function DuelNet.fromBody(position: Vector3, facing: Vector3, v: Vector3, isPoint: boolean): Vector3
	local forward, right = bodyAxes(facing)
	local world = right * v.X + UP * v.Y - forward * v.Z
	return if isPoint then position + world else world
end

-- Quantization of a hand report (the wire's): points at 1/256 stud, axes as i8 and renormalized. Returns nil for a
-- non-finite, out-of-range or degenerate report. The client uses this to compute with exactly what the server decodes.
local function quantPoint(v: Vector3): Vector3?
	if not (finite(v.X) and finite(v.Y) and finite(v.Z)) then
		return nil
	end
	local function q(x: number): number
		return math.clamp(math.floor(x * 256 + 0.5), -32767, 32767) / 256
	end
	return Vector3.new(q(v.X), q(v.Y), q(v.Z))
end

local function quantAxis(v: Vector3): Vector3?
	if not (finite(v.X) and finite(v.Y) and finite(v.Z)) or v.Magnitude < 1e-6 then
		return nil
	end
	local u = v.Unit
	local function q(x: number): number
		return math.clamp(math.floor(x * 127 + 0.5), -127, 127)
	end
	local out = Vector3.new(q(u.X), q(u.Y), q(u.Z))
	if out.Magnitude < 64 then
		return nil
	end
	return out.Unit
end

function DuelNet.quantizeHand(report: HandReport): HandReport?
	local item, view = quantPoint(report.item), quantPoint(report.view)
	local right, up = quantAxis(report.right), quantAxis(report.up)
	if item == nil or view == nil or right == nil or up == nil then
		return nil
	end
	return { item = item, right = right, up = up, view = view }
end

-- The Controller input one tick stands for (bounded again here: the server never trusts the record's range).
function DuelNet.toInput(tick: Tick, moveScale: number?): Controller.Input
	local move = Vector3.new(math.clamp(tick.mx, -127, 127) / 127, 0, math.clamp(tick.mz, -127, 127) / 127)
	if move.Magnitude > 1 then
		move = move.Unit
	end
	if moveScale ~= nil then
		move *= moveScale -- a shove's recovery slows the attacker (Shove.moveScale)
	end
	return { move = move, sprint = bit32.band(tick.flags, SPRINT_BIT) ~= 0, aim = DuelNet.aimOf(tick) }
end

-- Step a controller by one tick: the Space press is a request the same step consumes.
function DuelNet.apply(controller: Controller.Controller, tick: Tick, dt: number, moveScale: number?)
	if DuelNet.recovers(tick) then
		controller:requestRecover()
	end
	controller:step(DuelNet.toInput(tick, moveScale), dt)
end

-- ---------------------------------------------------------------------------------------------------------
-- Input packets

local INPUT_HEADER = 27 -- u8 version, u32 first, u8 count, u32 ack, u32 check seq, 3 x f32 check position, u8 mode
local TICK_BYTES = 7 -- i8 mx, i8 mz, u16 yaw, i8 pitch, u8 flags, u8 flags2
-- Optional trailers after the ticks (their presence is the packet's length). First the hand report: 3 x i16 item and
-- 3 x i16 view at 1/256 stud, then the item's right and up axes as 3 x i8 each (HAND_BYTES). Then the throw samples:
-- u8 count n (1..MaxThrowSamples), then n x (u8 offset from `first`, a hand in the same 18-byte layout). With r the bytes
-- after the ticks: r = 0 none, r = 18 hand, r = 1 + 19n throws, r = 19 + 19n hand and throws (r mod 19 = 0 for n >= 1), so
-- the length alone says which trailers are present. The cap: a throw needs a pickup, a charge and a release, and only one
-- item is held at a time, so a 24-record batch (0.2 s) holds at most a couple of throw records; 4 is slack. The largest
-- packet is INPUT_HEADER + 24 x 7 + 18 + 1 + 4 x 19 = 290 bytes.
local HAND_BYTES = 18
local THROW_ENTRY_BYTES = 1 + HAND_BYTES
DuelNet.MaxThrowSamples = 4
DuelNet.MaxInputBytes = 27 + TICK_BYTES * Duel.MaxBatch + HAND_BYTES + 1 + THROW_ENTRY_BYTES * DuelNet.MaxThrowSamples

local function writeHand(b: buffer, at: number, hand: HandReport)
	local function point(offset: number, v: Vector3)
		buffer.writei16(b, offset, math.clamp(round(v.X * 256), -32767, 32767))
		buffer.writei16(b, offset + 2, math.clamp(round(v.Y * 256), -32767, 32767))
		buffer.writei16(b, offset + 4, math.clamp(round(v.Z * 256), -32767, 32767))
	end
	local function axis(offset: number, v: Vector3)
		local u = if v.Magnitude > 1e-6 then v.Unit else Vector3.new(0, 1, 0)
		buffer.writei8(b, offset, math.clamp(round(u.X * 127), -127, 127))
		buffer.writei8(b, offset + 1, math.clamp(round(u.Y * 127), -127, 127))
		buffer.writei8(b, offset + 2, math.clamp(round(u.Z * 127), -127, 127))
	end
	point(at, hand.item)
	point(at + 6, hand.view)
	axis(at + 12, hand.right)
	axis(at + 15, hand.up)
end

function DuelNet.encodeInput(packet: InputPacket): buffer
	local count = #packet.ticks
	local hand = packet.hand
	-- Entries that cannot ride the wire (outside the batch, unordered, over the cap) are not sent.
	local throws: { ThrowSample } = {}
	local previous = -1
	local requested: { ThrowSample } = packet.throws or {}
	for _, entry in requested do
		local offset = entry.seq - packet.first
		if #throws < DuelNet.MaxThrowSamples and offset > previous and offset < count then
			table.insert(throws, entry)
			previous = offset
		end
	end
	local trailer = (if hand then HAND_BYTES else 0) + (if #throws > 0 then 1 + THROW_ENTRY_BYTES * #throws else 0)
	local b = buffer.create(INPUT_HEADER + TICK_BYTES * count + trailer)
	buffer.writeu8(b, 0, DuelNet.VERSION)
	buffer.writeu32(b, 1, packet.first)
	buffer.writeu8(b, 5, count)
	buffer.writeu32(b, 6, packet.ack)
	local check = packet.check
	buffer.writeu32(b, 10, if check then check.seq else 0)
	local position = if check then check.position else Vector3.new(0, 0, 0)
	buffer.writef32(b, 14, position.X)
	buffer.writef32(b, 18, position.Y)
	buffer.writef32(b, 22, position.Z)
	buffer.writeu8(b, 26, if check then check.mode else 0)
	for index, tick in packet.ticks do
		local at = INPUT_HEADER + (index - 1) * TICK_BYTES
		buffer.writei8(b, at, tick.mx)
		buffer.writei8(b, at + 1, tick.mz)
		buffer.writeu16(b, at + 2, tick.yaw)
		buffer.writei8(b, at + 4, tick.pitch)
		buffer.writeu8(b, at + 5, tick.flags)
		buffer.writeu8(b, at + 6, tick.flags2)
	end
	local at = INPUT_HEADER + TICK_BYTES * count
	if hand then
		writeHand(b, at, hand)
		at += HAND_BYTES
	end
	if #throws > 0 then
		buffer.writeu8(b, at, #throws)
		at += 1
		for _, entry in throws do
			buffer.writeu8(b, at, entry.seq - packet.first)
			writeHand(b, at + 1, entry.hand)
			at += THROW_ENTRY_BYTES
		end
	end
	return b
end

-- Decode and bound a packet from a client. Returns nil and the reason for anything malformed.
function DuelNet.decodeInput(data: any): (InputPacket?, string)
	if typeof(data) ~= "buffer" then
		return nil, "not a buffer"
	end
	local b = data :: buffer
	local length = buffer.len(b)
	if length < INPUT_HEADER then
		return nil, "short"
	end
	if buffer.readu8(b, 0) ~= DuelNet.VERSION then
		return nil, "version"
	end
	local count = buffer.readu8(b, 5)
	if count < 1 or count > Duel.MaxBatch then
		return nil, "batch size"
	end
	local base = INPUT_HEADER + TICK_BYTES * count
	local rest = length - base
	local hasHand = rest == HAND_BYTES or (rest >= 2 * THROW_ENTRY_BYTES and rest % THROW_ENTRY_BYTES == 0)
	local throwsAt = base + (if hasHand then HAND_BYTES else 0)
	local throwCount = 0
	if rest ~= 0 and rest ~= HAND_BYTES then
		if length <= throwsAt then
			return nil, "length"
		end
		throwCount = buffer.readu8(b, throwsAt)
		if throwCount < 1 or throwCount > DuelNet.MaxThrowSamples or length ~= throwsAt + 1 + THROW_ENTRY_BYTES * throwCount then
			return nil, "length"
		end
	end
	local first = buffer.readu32(b, 1)
	if first < 1 then
		return nil, "seq"
	end
	local ticks = table.create(count)
	for index = 1, count do
		local at = INPUT_HEADER + (index - 1) * TICK_BYTES
		ticks[index] = {
			mx = math.clamp(buffer.readi8(b, at), -127, 127),
			mz = math.clamp(buffer.readi8(b, at + 1), -127, 127),
			yaw = buffer.readu16(b, at + 2),
			pitch = math.clamp(buffer.readi8(b, at + 4), -127, 127),
			flags = bit32.band(buffer.readu8(b, at + 5), FLAG_MASK),
			flags2 = bit32.band(buffer.readu8(b, at + 6), FLAG2_MASK),
		}
	end
	local check: Check? = nil
	local checkSeq = buffer.readu32(b, 10)
	if checkSeq > 0 then
		local x, y, z = buffer.readf32(b, 14), buffer.readf32(b, 18), buffer.readf32(b, 22)
		local mode = buffer.readu8(b, 26)
		if not (finite(x) and finite(y) and finite(z)) or mode < 1 or mode > #DuelNet.MODES then
			return nil, "check"
		end
		check = { seq = checkSeq, position = Vector3.new(x, y, z), mode = mode }
	end
	-- A hand report with a degenerate axis is ignored (the packet's movement still counts).
	local function readHand(at: number): HandReport?
		local function point(offset: number): Vector3
			return Vector3.new(buffer.readi16(b, offset) / 256, buffer.readi16(b, offset + 2) / 256, buffer.readi16(b, offset + 4) / 256)
		end
		local function axis(offset: number): Vector3?
			local v = Vector3.new(buffer.readi8(b, offset), buffer.readi8(b, offset + 1), buffer.readi8(b, offset + 2))
			if v.Magnitude < 64 then
				return nil
			end
			return v.Unit
		end
		local right, up = axis(at + 12), axis(at + 15)
		if right ~= nil and up ~= nil then
			return { item = point(at), view = point(at + 6), right = right, up = up }
		end
		return nil
	end
	local hand: HandReport? = if hasHand then readHand(base) else nil
	-- A throw entry that is out of order, outside the batch, on a record without THROW_BIT or with a degenerate axis is
	-- dropped alone; the packet's movement and its other entries still count.
	local throws: { ThrowSample }? = nil
	if throwCount > 0 then
		local list: { ThrowSample } = {}
		local previous = -1
		for index = 1, throwCount do
			local at = throwsAt + 1 + (index - 1) * THROW_ENTRY_BYTES
			local offset = buffer.readu8(b, at)
			if offset > previous and offset < count and DuelNet.throws(ticks[offset + 1]) then
				previous = offset
				local sample = readHand(at + 1)
				if sample then
					table.insert(list, { seq = first + offset, hand = sample })
				end
			end
		end
		if #list > 0 then
			throws = list
		end
	end
	return { first = first, ticks = ticks, ack = buffer.readu32(b, 6), check = check, hand = hand, throws = throws }, ""
end

-- ---------------------------------------------------------------------------------------------------------
-- Pose snapshots (everything RobotView reads to draw a fighter)

export type PoseFall = {
	pivot: Vector3,
	direction: Vector3,
	angle: number,
	entryTilt: number,
	entryStumble: boolean,
	footOffsets: { Vector3 },
	angularVelocity: Vector3,
}

export type SwingState = Swing.SwingState

-- A sword contact as the attacker's pose carries it (Phase 3). `serial` counts the attacker's hits and only rises: a
-- client shows the cue when the newest serial changes, so a lost snapshot cannot lose it. `target` is the slot hit
-- (0: arena geometry), `region` nil for the arena.
export type HitCue = {
	serial: number,
	swing: number,
	target: number,
	region: string?,
	part: string,
	result: string, -- "clean" | "glance" | "hilt" (near-grip fighter contact: no damage; wire bit 2)
	cut: string, -- "Quick" | "Committed"
	point: Vector3,
}

-- Phase 10-11: a fighter's shove as its pose carries it. `shoves` counts this fighter's shove records and `shoved` the
-- shoves that took effect on it (both u8, rising, wrapping at 256): a client cues when one changes. `result` is the newest
-- shove this fighter made: 0 none, 1 hit, 2 blocked by cover, 3 out of range or off its facing, 4 refused (busy, cooldown,
-- not upright, or the target was down). `cooldown` and `recovery` are the attacker's Shove timers in seconds, carried on the wire as whole fixed ticks (the owner's
-- prediction restores them exactly).
export type PoseShove = { shoves: number, shoved: number, result: number, cooldown: number, recovery: number }

export type PoseGetUp = { from: Vector3, to: Vector3, direction: Vector3, fromAngle: number, elapsed: number }

export type PoseFighter = {
	slot: number,
	assignment: number, -- server-issued identity of the slot assignment (u32); a new one means a new fighter
	userId: number,
	lastSeq: number, -- the newest input seq the server has consumed for this fighter
	stale: boolean, -- the server is stepping neutral input for it (its input is late)
	mode: Controller.Mode,
	position: Vector3,
	velocity: Vector3,
	facing: Vector3, -- body facing (not the aim)
	aimYaw: number, -- the last accepted aim, radians in [0, 2pi) (forward = (-sin, 0, -cos)); see DuelNet.aimOf
	aimPitch: number, -- radians, +-90 degrees (DuelNet.pitchOf)
	lean: Vector3,
	accel: Vector3,
	feet: { { position: Vector3, facing: Vector3 } },
	stumbleBlend: number,
	turnRate: number,
	bank: number,
	crouch: number,
	legMissing: { boolean },
	destroyed: boolean,
	damage: { number }, -- Pass 4 Task 1: component damage in PracticeTarget.REGIONS order (u8 each, 0 = intact)
	fall: PoseFall?,
	getUp: PoseGetUp?,
	hand: Hand, -- the server's item hand after `lastSeq`
	swing: SwingState, -- the server's sword swing after `lastSeq` (Swing.restore puts it into a client's Swing)
	lastHit: HitCue?, -- the fighter's newest sword contact (nil before its first)
	shove: PoseShove, -- Phase 10-11
}

export type Pose = { time: number, fighters: { PoseFighter }, items: { PoseItem } }

-- `yaw` and `pitch` are the quantized Tick units of the last accepted record (u16 and i8).
export type PoseSource = {
	slot: number,
	assignment: number,
	userId: number,
	lastSeq: number,
	stale: boolean,
	yaw: number,
	pitch: number,
	state: Controller.State,
	hand: Hand?, -- the fighter's item hand (empty when omitted)
	swing: SwingState?, -- the fighter's swing (idle when omitted)
	shove: PoseShove?, -- the fighter's shove counters and timers (zeros when omitted)
	lastHit: HitCue?,
	damage: { number }?, -- six component damages (zeros when omitted)
}

-- slot, userId, lastSeq, mode, flags, u16 aim yaw, i8 aim pitch, u32 assignment, u8 held, u8 hand mode, f32 throwHeld,
-- f32 setCharge, 9 vectors, 4 numbers
local FIGHTER_BASE = 1 + 8 + 4 + 1 + 1 + 2 + 1 + 4 + 1 + 1 + 4 + 4 + 9 * 12 + 4 * 4 + 6 -- + 6 u8 component damages
-- After the fighters: u8 count, then per item u8 index, u8 status, u8 holder slot, u16 throws, position, right, up.
local ITEM_BYTES = 1 + 1 + 1 + 2 + 3 * 12
-- Version 7: status byte bit 7 says impacts follow the item: u8 count k (1..Duel.ImpactHistory), then k records, oldest
-- first, each u32 serial, u8 target slot, u8 region code (0 none, else PracticeTarget.REGIONS), u16 speed in 1/8 stud/s,
-- point 3 x f32, u32 assignment of the hit fighter (0 arena) = 24 bytes. 41 per item without, 42 + 24k with (138 at most).
-- Encoding keeps the newest k.
local IMPACT_BIT = 128
local IMPACT_BYTES = 4 + 1 + 1 + 2 + 12 + 4
local SPEED_UNIT = 8
local HAND_MODES = { "Idle", "Charging", "Set" } :: { HandMode }
local STATUSES = { "Grounded", "Held", "InFlight" } :: { ItemStatus }
local FALL_BYTES = 5 * 12 + 2 * 4
local GETUP_BYTES = 3 * 12 + 2 * 4

local STALE_BIT, LEFT_BIT, RIGHT_BIT, FALL_BIT, GETUP_BIT, STUMBLE_BIT, DESTROYED_BIT = 1, 2, 4, 8, 16, 32, 64
local SHOVE_BYTES = 5 -- after the swing section: u8 shoves, u8 shoved, u8 result, u8 cooldown, u8 recovery (fixed ticks, 1/StepRate s)
local HIT_BIT = 128 -- a HitCue follows the fighter's other sections

-- The swing section (always present): u8 phase (bits 0-2) | kind (3-4: 0 none, 1 Quick, 2 Committed) | locked (5) | hit
-- (6) | left hand (7); u8 item index (bits 0-3) | allowCommitted (4) | enabled (5) | interrupted recovery (6); u16 swings;
-- u16 hits; u16 interrupts (Phase 9). Past Idle,
-- 11 f32: pressTime, engaged, time, the draw's from, to, duration and elapsed, activeFrom, recoverFrom, aim yaw, aim pitch.
-- 8 bytes idle, 52 in a swing.
local SWING_IDLE_BYTES = 8
local SWING_FULL_BYTES = SWING_IDLE_BYTES + 11 * 4
-- The hit cue: u32 serial, u16 swing, u8 target slot, u8 region code (0 none, else PracticeTarget.REGIONS), u8 part code,
-- u8 (bit 0 glance, bit 1 committed, bit 2 hilt), 3 x f32 point. 22 bytes.
local HIT_BYTES = 4 + 2 + 1 + 1 + 1 + 1 + 12
local PHASES = { "Idle", "Held", "Windup", "Active", "Recovery" } :: { Swing.Phase }
local KINDS = { "Quick", "Committed" } :: { Swing.Kind }
-- Part names the cue can carry: the body's parts, then the arena's boxes (a code of 0 reads back as "Arena").
local PART_NAMES: { string } = {}
do
	local body = {}
	for name in PracticeTarget.REGION_OF do
		table.insert(body, name)
	end
	table.sort(body)
	for _, name in body do
		table.insert(PART_NAMES, name)
	end
	for _, box in Tuning.Arena.Boxes do
		table.insert(PART_NAMES, box.name)
	end
end

local function idleSwing(): SwingState
	return Swing.capture(Swing.new())
end

local function writeVector(b: buffer, at: number, v: Vector3): number
	buffer.writef32(b, at, v.X)
	buffer.writef32(b, at + 4, v.Y)
	buffer.writef32(b, at + 8, v.Z)
	return at + 12
end

local function readVector(b: buffer, at: number): (Vector3, number)
	return Vector3.new(buffer.readf32(b, at), buffer.readf32(b, at + 4), buffer.readf32(b, at + 8)), at + 12
end

local function writeNumber(b: buffer, at: number, x: number): number
	buffer.writef32(b, at, x)
	return at + 4
end

local function writeSwing(b: buffer, at: number, swing: SwingState): number
	local phase = (table.find(PHASES, swing.phase) or 1) - 1
	local kind = if swing.kind == nil then 0 else table.find(KINDS, swing.kind) :: number
	buffer.writeu8(
		b,
		at,
		phase + kind * 8 + (if swing.locked then 32 else 0) + (if swing.hit then 64 else 0) + (if swing.side < 0 then 128 else 0)
	)
	buffer.writeu8(
		b,
		at + 1,
		math.clamp(swing.item, 0, 15)
			+ (if swing.allowCommitted then 16 else 0)
			+ (if swing.enabled then 32 else 0)
			+ (if swing.interrupted then 64 else 0)
	)
	buffer.writeu16(b, at + 2, swing.swings % 65536)
	buffer.writeu16(b, at + 4, swing.hits % 65536)
	buffer.writeu16(b, at + 6, swing.interrupts % 65536)
	at += SWING_IDLE_BYTES
	if swing.phase ~= "Idle" then
		for _, x in
			{
				swing.pressTime,
				swing.engaged,
				swing.time,
				swing.drawFrom,
				swing.drawTo,
				swing.drawDuration,
				swing.drawElapsed,
				swing.activeFrom,
				swing.recoverFrom,
				swing.yaw,
				swing.pitch,
			}
		do
			at = writeNumber(b, at, x)
		end
	end
	return at
end

local function writeHit(b: buffer, at: number, hit: HitCue): number
	buffer.writeu32(b, at, hit.serial % 4294967296)
	buffer.writeu16(b, at + 4, hit.swing % 65536)
	buffer.writeu8(b, at + 6, hit.target)
	buffer.writeu8(b, at + 7, if hit.region then (table.find(PracticeTarget.REGIONS, hit.region) or 0) else 0)
	buffer.writeu8(b, at + 8, table.find(PART_NAMES, hit.part) or 0)
	buffer.writeu8(
		b,
		at + 9,
		(if hit.result == "clean" then 0 else 1) + (if hit.cut == "Committed" then 2 else 0) + (if hit.result == "hilt" then 4 else 0)
	)
	writeVector(b, at + 10, hit.point)
	return at + HIT_BYTES
end

local function hasFall(state: Controller.State): boolean
	return state.fall ~= nil and (state.mode == "Fallen" or state.mode == "GettingUp")
end

-- The impacts an item carries on the wire: its history (or just its newest impact), the newest ImpactHistory of them.
local function impactList(item: PoseItem): { ItemImpact }
	local source = item.impacts
	if source == nil or #source == 0 then
		source = if item.impact ~= nil then { item.impact } else {}
	end
	local count = math.min(#source :: { ItemImpact }, Duel.ImpactHistory)
	local out: { ItemImpact } = {}
	for index = #source :: { ItemImpact } - count + 1, #source :: { ItemImpact } do
		table.insert(out, (source :: { ItemImpact })[index])
	end
	return out
end

function DuelNet.encodePose(time: number, sources: { PoseSource }, items: { PoseItem }?): buffer
	local itemList: { PoseItem } = items or {}
	local size = 1 + 8 + 1 + 1 + ITEM_BYTES * #itemList
	for _, item in itemList do
		local list = impactList(item)
		if #list > 0 then
			size += 1 + IMPACT_BYTES * #list
		end
	end
	for _, source in sources do
		size += FIGHTER_BASE
		local swing = source.swing
		size += if swing ~= nil and swing.phase ~= "Idle" then SWING_FULL_BYTES else SWING_IDLE_BYTES
		size += SHOVE_BYTES
		if source.lastHit ~= nil then
			size += HIT_BYTES
		end
		if hasFall(source.state) then
			size += FALL_BYTES
		end
		if source.state.mode == "GettingUp" and source.state.getUp ~= nil then
			size += GETUP_BYTES
		end
	end
	local b = buffer.create(size)
	buffer.writeu8(b, 0, DuelNet.VERSION)
	buffer.writef64(b, 1, time)
	buffer.writeu8(b, 9, #sources)
	local at = 10
	for _, source in sources do
		local state = source.state
		local fall = if hasFall(state) then state.fall else nil
		local getUp = if state.mode == "GettingUp" then state.getUp else nil
		local hit = source.lastHit
		local flags = (if source.stale then STALE_BIT else 0)
			+ (if hit then HIT_BIT else 0)
			+ (if state.legMissing[1] then LEFT_BIT else 0)
			+ (if state.legMissing[2] then RIGHT_BIT else 0)
			+ (if fall then FALL_BIT else 0)
			+ (if getUp then GETUP_BIT else 0)
			+ (if fall and fall.entryStumble then STUMBLE_BIT else 0)
			+ (if state.destroyed then DESTROYED_BIT else 0)
		buffer.writeu8(b, at, source.slot)
		buffer.writef64(b, at + 1, source.userId)
		buffer.writeu32(b, at + 9, source.lastSeq)
		buffer.writeu8(b, at + 13, DuelNet.modeCode(state.mode))
		buffer.writeu8(b, at + 14, flags)
		buffer.writeu16(b, at + 15, source.yaw % 65536)
		buffer.writei8(b, at + 17, math.clamp(source.pitch, -127, 127))
		buffer.writeu32(b, at + 18, source.assignment % 4294967296)
		local hand = source.hand
		buffer.writeu8(b, at + 22, if hand then hand.held else 0)
		buffer.writeu8(b, at + 23, if hand then (table.find(HAND_MODES, hand.mode) or 1) - 1 else 0)
		buffer.writef32(b, at + 24, if hand then hand.throwHeld else 0)
		buffer.writef32(b, at + 28, if hand then hand.setCharge else 0)
		at += 32
		for _, v in { state.position, state.velocity, state.facing, state.lean, state.accel } do
			at = writeVector(b, at, v)
		end
		for index = 1, 2 do
			local foot = state.feet[index]
			at = writeVector(b, at, foot.position)
			at = writeVector(b, at, foot.facing)
		end
		for _, x in { state.stumbleBlend, state.turnRate, state.bank, state.crouch } do
			at = writeNumber(b, at, x)
		end
		local damage = source.damage
		for index = 1, 6 do
			buffer.writeu8(b, at, if damage then math.clamp(math.floor((damage[index] or 0) + 0.5), 0, 255) else 0)
			at += 1
		end
		if fall then
			for _, v in { fall.pivot, fall.direction, fall.footOffsets[1], fall.footOffsets[2], fall.angularVelocity } do
				at = writeVector(b, at, v)
			end
			at = writeNumber(b, at, fall.angle)
			at = writeNumber(b, at, fall.entryTilt)
		end
		if getUp then
			for _, v in { getUp.from, getUp.to, getUp.direction } do
				at = writeVector(b, at, v)
			end
			at = writeNumber(b, at, getUp.fromAngle)
			at = writeNumber(b, at, getUp.elapsed)
		end
		at = writeSwing(b, at, source.swing or idleSwing())
		local shove = source.shove
		buffer.writeu8(b, at, if shove then shove.shoves % 256 else 0)
		buffer.writeu8(b, at + 1, if shove then shove.shoved % 256 else 0)
		buffer.writeu8(b, at + 2, if shove then math.clamp(shove.result, 0, 4) else 0)
		buffer.writeu8(b, at + 3, if shove then Shove.toTicks(shove.cooldown) else 0)
		buffer.writeu8(b, at + 4, if shove then Shove.toTicks(shove.recovery) else 0)
		at += SHOVE_BYTES
		if hit then
			at = writeHit(b, at, hit)
		end
	end
	buffer.writeu8(b, at, #itemList)
	at += 1
	for _, item in itemList do
		buffer.writeu8(b, at, item.index)
		local list = impactList(item)
		buffer.writeu8(b, at + 1, (table.find(STATUSES, item.status) or 1) - 1 + (if #list > 0 then IMPACT_BIT else 0))
		buffer.writeu8(b, at + 2, item.holder)
		buffer.writeu16(b, at + 3, item.throws % 65536)
		at += 5
		at = writeVector(b, at, item.position)
		at = writeVector(b, at, item.right)
		at = writeVector(b, at, item.up)
		if #list > 0 then
			buffer.writeu8(b, at, #list)
			at += 1
			for _, impact in list do
				buffer.writeu32(b, at, impact.serial % 4294967296)
				buffer.writeu8(b, at + 4, impact.target)
				buffer.writeu8(b, at + 5, if impact.region then (table.find(PracticeTarget.REGIONS, impact.region) or 0) else 0)
				buffer.writeu16(b, at + 6, math.clamp(math.floor(impact.speed * SPEED_UNIT + 0.5), 0, 65535))
				writeVector(b, at + 8, impact.point)
				buffer.writeu32(b, at + 20, (impact.assignment or 0) % 4294967296)
				at += IMPACT_BYTES
			end
		end
	end
	return b
end

-- Decode a pose snapshot from the server. Returns nil for anything malformed (an unreliable packet is just dropped).
function DuelNet.decodePose(data: any): Pose?
	if typeof(data) ~= "buffer" then
		return nil
	end
	local b = data :: buffer
	local length = buffer.len(b)
	if length < 10 or buffer.readu8(b, 0) ~= DuelNet.VERSION then
		return nil
	end
	local time = buffer.readf64(b, 1)
	local count = buffer.readu8(b, 9)
	local fighters = {}
	local at = 10
	for _ = 1, count do
		if at + FIGHTER_BASE > length then
			return nil
		end
		local slot = buffer.readu8(b, at)
		local userId = buffer.readf64(b, at + 1)
		local lastSeq = buffer.readu32(b, at + 9)
		local mode: Controller.Mode? = DuelNet.MODES[buffer.readu8(b, at + 13)]
		local flags = buffer.readu8(b, at + 14)
		if mode == nil then
			return nil
		end
		local aimYaw = DuelNet.yawRadians(buffer.readu16(b, at + 15))
		local aimPitch = DuelNet.pitchRadians(math.clamp(buffer.readi8(b, at + 17), -127, 127))
		local assignment = buffer.readu32(b, at + 18)
		local held = buffer.readu8(b, at + 22)
		local handMode: HandMode? = HAND_MODES[buffer.readu8(b, at + 23) + 1]
		if handMode == nil or held > #Tuning.Pickups.Items then
			return nil
		end
		local throwHeld, setCharge = buffer.readf32(b, at + 24), buffer.readf32(b, at + 28)
		at += 32
		local v = {}
		for index = 1, 9 do
			v[index], at = readVector(b, at)
		end
		local n = {}
		for index = 1, 4 do
			n[index] = buffer.readf32(b, at)
			at += 4
		end
		local damage = {}
		for index = 1, 6 do
			damage[index] = buffer.readu8(b, at)
			at += 1
		end
		local fighter: PoseFighter = {
			slot = slot,
			assignment = assignment,
			userId = userId,
			lastSeq = lastSeq,
			stale = bit32.band(flags, STALE_BIT) ~= 0,
			mode = mode :: Controller.Mode,
			position = v[1],
			velocity = v[2],
			facing = v[3],
			aimYaw = aimYaw,
			aimPitch = aimPitch,
			lean = v[4],
			accel = v[5],
			feet = { { position = v[6], facing = v[7] }, { position = v[8], facing = v[9] } },
			stumbleBlend = n[1],
			turnRate = n[2],
			bank = n[3],
			crouch = n[4],
			legMissing = { bit32.band(flags, LEFT_BIT) ~= 0, bit32.band(flags, RIGHT_BIT) ~= 0 },
			destroyed = bit32.band(flags, DESTROYED_BIT) ~= 0,
			damage = damage,
			fall = nil,
			getUp = nil,
			hand = { held = held, mode = handMode :: HandMode, throwHeld = throwHeld, setCharge = setCharge },
			swing = idleSwing(),
			shove = { shoves = 0, shoved = 0, result = 0, cooldown = 0, recovery = 0 },
			lastHit = nil,
		}
		if bit32.band(flags, FALL_BIT) ~= 0 then
			if at + FALL_BYTES > length then
				return nil
			end
			local f = {}
			for index = 1, 5 do
				f[index], at = readVector(b, at)
			end
			local angle = buffer.readf32(b, at)
			local entryTilt = buffer.readf32(b, at + 4)
			at += 8
			fighter.fall = {
				pivot = f[1],
				direction = f[2],
				footOffsets = { f[3], f[4] },
				angularVelocity = f[5],
				angle = angle,
				entryTilt = entryTilt,
				entryStumble = bit32.band(flags, STUMBLE_BIT) ~= 0,
			}
		end
		if bit32.band(flags, GETUP_BIT) ~= 0 then
			if at + GETUP_BYTES > length then
				return nil
			end
			local g = {}
			for index = 1, 3 do
				g[index], at = readVector(b, at)
			end
			local fromAngle = buffer.readf32(b, at)
			local elapsed = buffer.readf32(b, at + 4)
			at += 8
			fighter.getUp = { from = g[1], to = g[2], direction = g[3], fromAngle = fromAngle, elapsed = elapsed }
		end
		if at + SWING_IDLE_BYTES > length then
			return nil
		end
		local head, itemByte = buffer.readu8(b, at), buffer.readu8(b, at + 1)
		local phaseCode, kindCode = bit32.band(head, 7), bit32.band(bit32.rshift(head, 3), 3)
		local item = bit32.band(itemByte, 15)
		if phaseCode > 4 or kindCode > 2 or item > #Tuning.Pickups.Items then
			return nil
		end
		local swing = idleSwing()
		swing.phase = PHASES[phaseCode + 1]
		swing.kind = if kindCode == 0 then nil else KINDS[kindCode]
		swing.item = item
		swing.locked = bit32.band(head, 32) ~= 0
		swing.hit = bit32.band(head, 64) ~= 0
		swing.side = if bit32.band(head, 128) ~= 0 then -1 else 1
		swing.allowCommitted = bit32.band(itemByte, 16) ~= 0
		swing.enabled = bit32.band(itemByte, 32) ~= 0
		swing.interrupted = bit32.band(itemByte, 64) ~= 0
		swing.swings, swing.hits = buffer.readu16(b, at + 2), buffer.readu16(b, at + 4)
		swing.interrupts = buffer.readu16(b, at + 6)
		at += SWING_IDLE_BYTES
		if phaseCode ~= 0 then
			if at + 44 > length then
				return nil
			end
			local w = {}
			for index = 1, 11 do
				w[index] = buffer.readf32(b, at)
				at += 4
			end
			swing.pressTime, swing.engaged, swing.time = w[1], w[2], w[3]
			swing.drawFrom, swing.drawTo, swing.drawDuration, swing.drawElapsed = w[4], w[5], w[6], w[7]
			swing.activeFrom, swing.recoverFrom, swing.yaw, swing.pitch = w[8], w[9], w[10], w[11]
		end
		fighter.swing = swing
		if at + SHOVE_BYTES > length then
			return nil
		end
		local shoveResult = buffer.readu8(b, at + 2)
		if shoveResult > 4 then
			return nil
		end
		fighter.shove = {
			shoves = buffer.readu8(b, at),
			shoved = buffer.readu8(b, at + 1),
			result = shoveResult,
			cooldown = Shove.fromTicks(buffer.readu8(b, at + 3)),
			recovery = Shove.fromTicks(buffer.readu8(b, at + 4)),
		}
		at += SHOVE_BYTES
		if bit32.band(flags, HIT_BIT) ~= 0 then
			if at + HIT_BYTES > length then
				return nil
			end
			local regionCode, partCode, bits = buffer.readu8(b, at + 7), buffer.readu8(b, at + 8), buffer.readu8(b, at + 9)
			if regionCode > #PracticeTarget.REGIONS then
				return nil
			end
			local region: string? = if regionCode == 0 then nil else PracticeTarget.REGIONS[regionCode]
			fighter.lastHit = {
				serial = buffer.readu32(b, at),
				swing = buffer.readu16(b, at + 4),
				target = buffer.readu8(b, at + 6),
				region = region,
				part = PART_NAMES[partCode] or "Arena",
				result = if bit32.band(bits, 4) ~= 0 then "hilt" elseif bit32.band(bits, 1) ~= 0 then "glance" else "clean",
				cut = if bit32.band(bits, 2) ~= 0 then "Committed" else "Quick",
				point = (readVector(b, at + 10)),
			}
			at += HIT_BYTES
		end
		table.insert(fighters, fighter)
	end
	if at + 1 > length then
		return nil
	end
	local itemCount = buffer.readu8(b, at)
	at += 1
	local items: { PoseItem } = {}
	for _ = 1, itemCount do
		if at + ITEM_BYTES > length then
			return nil
		end
		local index = buffer.readu8(b, at)
		local def = Tuning.Pickups.Items[index]
		local statusByte = buffer.readu8(b, at + 1)
		local hasImpact = statusByte >= IMPACT_BIT
		local status: ItemStatus? = STATUSES[(statusByte % IMPACT_BIT) + 1]
		if def == nil or status == nil then
			return nil
		end
		local holder, throws = buffer.readu8(b, at + 2), buffer.readu16(b, at + 3)
		at += 5
		local position, right, up
		position, at = readVector(b, at)
		right, at = readVector(b, at)
		up, at = readVector(b, at)
		local impacts: { ItemImpact }? = nil
		if hasImpact then
			if at + 1 > length then
				return nil
			end
			local impactCount = buffer.readu8(b, at)
			at += 1
			if impactCount < 1 or impactCount > Duel.ImpactHistory or at + IMPACT_BYTES * impactCount > length then
				return nil
			end
			impacts = {}
			for _ = 1, impactCount do
				local regionCode = buffer.readu8(b, at + 5)
				if regionCode > #PracticeTarget.REGIONS then
					return nil
				end
				local region: string? = if regionCode == 0 then nil else PracticeTarget.REGIONS[regionCode]
				table.insert(impacts :: { ItemImpact }, {
					serial = buffer.readu32(b, at),
					target = buffer.readu8(b, at + 4),
					assignment = buffer.readu32(b, at + 20),
					region = region,
					speed = buffer.readu16(b, at + 6) / SPEED_UNIT,
					point = (readVector(b, at + 8)),
				})
				at += IMPACT_BYTES
			end
		end
		local impact: ItemImpact? = if impacts then impacts[#impacts] else nil
		table.insert(items, {
			index = index,
			id = def.id,
			status = status :: ItemStatus,
			holder = holder,
			throws = throws,
			position = position,
			right = right,
			up = up,
			impact = impact,
			impacts = impacts,
		})
	end
	if at ~= length then
		return nil
	end
	return { time = time, fighters = fighters, items = items }
end

-- ---------------------------------------------------------------------------------------------------------
-- Full state, for corrections

local function copy(value: any): any
	-- Vector3 (and the offline shim's vectors, tables with a metatable) are immutable values: share them.
	if type(value) ~= "table" or getmetatable(value) ~= nil then
		return value
	end
	local out = {}
	for key, inner in value do
		out[key] = copy(inner)
	end
	return out
end

-- A deep copy of everything that decides how the controller moves next. The event log and the counters are left out:
-- they only explain, and each side keeps its own.
function DuelNet.capture(state: Controller.State): { [string]: any }
	local out = {}
	for key, value in state :: any do
		if key ~= "events" and key ~= "counters" then
			out[key] = copy(value)
		end
	end
	return out
end

-- Put a captured state into `controller` (its own event log and counters stay). No pending Space press or ragdoll.
function DuelNet.restore(controller: Controller.Controller, snapshot: { [string]: any })
	local previous = controller.state
	local state = copy(snapshot)
	state.events = if previous then previous.events else {}
	state.counters = if previous then previous.counters else controller.state.counters
	controller.state = state :: Controller.State
	controller.recoverRequested = false
	controller.ragdollSample = nil
end

return DuelNet
