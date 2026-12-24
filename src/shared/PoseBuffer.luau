--!strict
-- Pass 4: the opponent as every client draws it. Pure, so the offline specs check the smoothing.
--
-- Pose snapshots (DuelNet.Pose, Duel.PoseRate a second) are kept per slot by server time. A client draws a fighter
-- Duel.InterpDelay behind the newest server time it can expect to have (`renderTime`: the local clock plus the
-- offset of the quickest recent arrival, so network latency does not use up the delay), blending the two snapshots either side of that moment: positions,
-- feet, lean and the fall's pivot and angle are interpolated, facings blended and renormalized, and the aim (yaw the short way round 0/2pi, pitch linear). When the mode changes
-- between two snapshots the newer one is used outright (a fall or a get-up starts on the snapshot that has it). Past
-- the newest snapshot the newest is held (no guessing ahead). `sample` returns a table shaped like Controller.State
-- with the fields RobotView reads, so the opponent is drawn by the same view code as the player's own robot.

local Tuning = require(script.Parent.Tuning)
local Controller = require(script.Parent.Controller)
local DuelNet = require(script.Parent.DuelNet)

local Duel = Tuning.Duel
local ZERO = Vector3.new(0, 0, 0)

local PoseBuffer = {}
PoseBuffer.__index = PoseBuffer

export type Entry = { time: number, fighter: DuelNet.PoseFighter }
-- The items of one snapshot, by item index (the position in Tuning.Pickups.Items).
export type ItemEntry = { time: number, byIndex: { [number]: DuelNet.PoseItem } }

export type PoseBuffer = typeof(setmetatable(
	{} :: {
		slots: { [number]: { Entry } },
		items: { ItemEntry }, -- the shared items per snapshot, oldest first (Duel.PoseBuffer kept)
		newest: number, -- newest snapshot time seen
		offset: number?, -- server time minus local arrival time of the quickest recent snapshot
		received: number,
		late: number, -- snapshots older than the newest (dropped)
	},
	PoseBuffer
))

function PoseBuffer.new(): PoseBuffer
	return setmetatable({ slots = {}, items = {}, newest = -math.huge, offset = nil, received = 0, late = 0 }, PoseBuffer)
end

-- Add a snapshot that arrived at local time `arrival` (optional). A fighter missing from it has left: its slot is
-- cleared.
function PoseBuffer.push(self: PoseBuffer, pose: DuelNet.Pose, arrival: number?)
	if arrival ~= nil then
		-- The quickest arrival sets the offset at once; a slower network (or clock drift) pulls it back gradually.
		local offset = pose.time - arrival
		local current = self.offset
		self.offset = if current == nil or offset > current then offset else current + (offset - current) * 0.02
	end
	if pose.time <= self.newest then
		self.late += 1
		return
	end
	self.newest = pose.time
	self.received += 1
	local byIndex: { [number]: DuelNet.PoseItem } = {}
	for _, item in pose.items do
		byIndex[item.index] = item
	end
	table.insert(self.items, { time = pose.time, byIndex = byIndex })
	while #self.items > Duel.PoseBuffer do
		table.remove(self.items, 1)
	end
	local present: { [number]: boolean } = {}
	for _, fighter in pose.fighters do
		present[fighter.slot] = true
		local entries = self.slots[fighter.slot]
		local last = if entries ~= nil and #entries > 0 then entries[#entries].fighter else nil
		if entries == nil or (last ~= nil and (last.assignment ~= fighter.assignment or last.userId ~= fighter.userId)) then
			-- A new slot assignment (another player, or the same one reconnecting, even if the empty slot was never seen):
			-- never blend from the fighter before. The same assignment keeps its entries through corrections and rebases.
			entries = {}
			self.slots[fighter.slot] = entries
		end
		table.insert(entries, { time = pose.time, fighter = fighter })
		while #entries > Duel.PoseBuffer do
			table.remove(entries, 1)
		end
	end
	for slot in self.slots do
		if not present[slot] then
			self.slots[slot] = nil
		end
	end
end

-- The server time to draw at, local time `now`: Duel.InterpDelay behind the newest snapshot expected by now.
function PoseBuffer.renderTime(self: PoseBuffer, now: number): number
	local offset = self.offset
	return if offset ~= nil then now + offset - Duel.InterpDelay else self.newest - Duel.InterpDelay
end

function PoseBuffer.latest(self: PoseBuffer, slot: number): DuelNet.PoseFighter?
	local entries = self.slots[slot]
	return if entries and #entries > 0 then entries[#entries].fighter else nil
end

local function blendDirection(a: Vector3, b: Vector3, u: number): Vector3
	local v = a:Lerp(b, u)
	return if v.Magnitude > 1e-4 then v.Unit else b
end

local function number(a: number, b: number, u: number): number
	return a + (b - a) * u
end

-- The aim as RobotView.Aim reads it (a unit planar direction and a pitch), defined here so shared code need not
-- require the client view.
export type Aim = { direction: Vector3, pitch: number }

local TAU = 2 * math.pi

-- The aim between two snapshots of the same fighter (same u and pair as viewState). Yaw takes the short way round
-- the 0/2pi wrap; pitch is linear. Like the pose, a mode change between the snapshots uses the newer one outright.
local function aimOf(a: DuelNet.PoseFighter, b: DuelNet.PoseFighter, u: number): Aim
	if a.mode ~= b.mode then
		a, u = b, 1
	end
	local delta = (b.aimYaw - a.aimYaw + math.pi) % TAU - math.pi
	local yaw = a.aimYaw + delta * u
	return { direction = Vector3.new(-math.sin(yaw), 0, -math.cos(yaw)), pitch = number(a.aimPitch, b.aimPitch, u) }
end

-- The view state for one pose (or the blend of two), shaped like Controller.State.
local function viewState(a: DuelNet.PoseFighter, b: DuelNet.PoseFighter, u: number): Controller.State
	if a.mode ~= b.mode then
		a, u = b, 1
	end
	local feet = {}
	for index = 1, 2 do
		local fa, fb = a.feet[index], b.feet[index]
		feet[index] = {
			side = if index == 1 then "Left" else "Right",
			sideSign = if index == 1 then -1 else 1,
			state = "Planted",
			position = fa.position:Lerp(fb.position, u),
			facing = blendDirection(fa.facing, fb.facing, u),
		}
	end
	local fall: any = nil
	local pf = b.fall
	if pf then
		local fa = a.fall or pf
		fall = {
			pivot = fa.pivot:Lerp(pf.pivot, u),
			direction = blendDirection(fa.direction, pf.direction, u),
			angle = number(fa.angle, pf.angle, u),
			restAngle = pf.angle,
			entryTilt = pf.entryTilt,
			entryStumble = pf.entryStumble,
			footOffsets = pf.footOffsets,
			external = false,
			stillTime = 0,
			externalTime = 0,
			angularSpeed = 0,
			linearVelocity = b.velocity,
			angularVelocity = pf.angularVelocity,
			slide = ZERO,
			settled = false,
			timeDown = 0,
		}
	end
	local getUp: any = nil
	local pg = b.getUp
	if pg then
		local ga = a.getUp or pg
		getUp = {
			from = pg.from,
			to = pg.to,
			fromAngle = pg.fromAngle,
			direction = pg.direction,
			elapsed = number(ga.elapsed, pg.elapsed, u),
		}
	end
	local state: any = {
		mode = b.mode,
		position = a.position:Lerp(b.position, u),
		velocity = a.velocity:Lerp(b.velocity, u),
		facing = blendDirection(a.facing, b.facing, u),
		lean = a.lean:Lerp(b.lean, u),
		accel = a.accel:Lerp(b.accel, u),
		stumbleBlend = number(a.stumbleBlend, b.stumbleBlend, u),
		turnRate = number(a.turnRate, b.turnRate, u),
		bank = number(a.bank, b.bank, u),
		crouch = number(a.crouch, b.crouch, u),
		feet = feet,
		fall = fall,
		getUp = getUp,
		legMissing = b.legMissing,
		destroyed = if b.destroyed then "destroyed" else nil,
	}
	return state :: Controller.State
end

-- The fighter in `slot` as drawn at server time `time` (normally the newest server time minus Duel.InterpDelay), the
-- snapshot it came from last, and its aim (interpolated with the same snapshot pair and u as the pose). nil while
-- nothing has arrived for the slot.
function PoseBuffer.sample(self: PoseBuffer, slot: number, time: number): (Controller.State?, DuelNet.PoseFighter?, Aim?)
	local entries = self.slots[slot]
	if entries == nil or #entries == 0 then
		return nil, nil, nil
	end
	local newest = entries[#entries]
	if time >= newest.time then
		return viewState(newest.fighter, newest.fighter, 1), newest.fighter, aimOf(newest.fighter, newest.fighter, 1)
	end
	local first = entries[1]
	if time <= first.time then
		return viewState(first.fighter, first.fighter, 1), first.fighter, aimOf(first.fighter, first.fighter, 1)
	end
	for index = #entries - 1, 1, -1 do
		local a = entries[index]
		if a.time <= time then
			local b = entries[index + 1]
			local u = (time - a.time) / math.max(b.time - a.time, 1e-6)
			return viewState(a.fighter, b.fighter, u), b.fighter, aimOf(a.fighter, b.fighter, u)
		end
	end
	return viewState(newest.fighter, newest.fighter, 1), newest.fighter, aimOf(newest.fighter, newest.fighter, 1)
end

-- The items of the newest snapshot, by index (nil before any). Items the viewer's own fighter holds or has thrown are
-- drawn from this, not from the interpolated past, so a pickup or throw the server confirmed shows at once.
function PoseBuffer.latestItems(self: PoseBuffer): { [number]: DuelNet.PoseItem }?
	local entry = self.items[#self.items]
	return if entry then entry.byIndex else nil
end

-- One item between two snapshots: a change of status or of the throw count (a new launch, a respawn) uses the newer
-- outright; otherwise position and axes are blended (the axes renormalized, `up` made square to `right`).
local function blendItem(a: DuelNet.PoseItem, b: DuelNet.PoseItem, u: number): DuelNet.PoseItem
	if a.status ~= b.status or a.throws ~= b.throws or a.holder ~= b.holder then
		return b
	end
	local right = blendDirection(a.right, b.right, u)
	local up = blendDirection(a.up, b.up, u)
	up = up - right * right:Dot(up)
	up = if up.Magnitude > 1e-4 then up.Unit else b.up
	return {
		index = b.index,
		id = b.id,
		status = b.status,
		holder = b.holder,
		throws = b.throws,
		position = a.position:Lerp(b.position, u),
		right = right,
		up = up,
	}
end

-- Every item as drawn at server time `time` (the same render time as the poses), by index. An item missing from the
-- older snapshot of the pair is taken from the newer. Past the newest snapshot the newest is held.
function PoseBuffer.sampleItems(self: PoseBuffer, time: number): { [number]: DuelNet.PoseItem }
	local entries = self.items
	local count = #entries
	if count == 0 then
		return {}
	end
	local newest = entries[count]
	if time >= newest.time or count == 1 then
		return newest.byIndex
	end
	if time <= entries[1].time then
		return entries[1].byIndex
	end
	for index = count - 1, 1, -1 do
		local a = entries[index]
		if a.time <= time then
			local b = entries[index + 1]
			local u = (time - a.time) / math.max(b.time - a.time, 1e-6)
			local result: { [number]: DuelNet.PoseItem } = {}
			for itemIndex, itemB in b.byIndex do
				local itemA = a.byIndex[itemIndex]
				result[itemIndex] = if itemA then blendItem(itemA, itemB, u) else itemB
			end
			return result
		end
	end
	return newest.byIndex
end

return PoseBuffer
