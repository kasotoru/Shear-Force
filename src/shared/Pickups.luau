--!strict
-- Pass 2 pickup state: which items exist, where each one is, whether it rests on the ground or is held, and which
-- one the camera's centre aim selects. Pure Luau plus Vector3, like the movement simulation: the client view
-- (PickupView) only draws what this module says, and the offline specs run it against the same World.
--
-- One item per authored asset (Tuning.Pickups.Items). An item is "Grounded" (settled where it lies, eligible for
-- pickup), "Held" (in the right hand; the view puts it at the hand's grip) or "InFlight" (thrown; ItemFlight moves
-- it each fixed tick until it settles, Grounded again where it landed). The hand holds at most one item. This module
-- is the only owner of item state. Items are not part of the World: the gait never collides with them.
--
-- Throwing is a small state machine (`throwMode`):
--   Idle      nothing pending.
--   Charging  the power key (right mouse) is held while holding an item: the charge rises on the fixed step.
--   Set       the power key was released: the charge stays where it was (the meter keeps it).
-- `fire` (left click) throws once at the current charge from Charging or Set and returns to Idle; from Idle it does
-- nothing. Pressing the power key again while Set cancels. cancelThrow (a fall, focus lost, the cursor freed, reset)
-- returns to Idle, so a later click or release throws nothing.

local Tuning = require(script.Parent.Tuning)
local World = require(script.Parent.World)
local ItemFlight = require(script.Parent.ItemFlight)

local Settings = Tuning.Pickups

export type ItemDef = typeof(Settings.Items[1])
export type Status = "Grounded" | "Held" | "InFlight"
export type ThrowMode = "Idle" | "Charging" | "Set"

export type Item = {
	id: string,
	def: ItemDef,
	order: number, -- position in Tuning.Pickups.Items: the last tie-break, so targeting is deterministic
	status: Status,
	position: Vector3, -- pivot, world space (meaningful while Grounded or InFlight)
	right: Vector3, -- the asset's local X in the world
	up: Vector3, -- the asset's local Y in the world
	-- Flight (ItemFlight.Body); at rest while Grounded or Held.
	velocity: Vector3,
	spin: Vector3,
	flightTime: number,
	slowTime: number,
	grounded: boolean,
	impacts: number,
	lastImpact: string,
	throws: number, -- launches of this item since the session started (reset keeps counting)
}

-- What the camera ray is checked against: the ray, and the robot's planar body centre at sole level.
export type Query = {
	origin: Vector3,
	direction: Vector3,
	body: Vector3,
}

export type Target = {
	id: string,
	angle: number, -- radians between the camera centre ray and the item's nearest aim point
	reach: number, -- planar studs from the body centre to the item's nearest point
	point: Vector3, -- the point the hand reaches for
}

type Candidate = { item: Item, angle: number, reach: number, point: Vector3 }

local Pickups = {}
Pickups.__index = Pickups

export type Pickups = typeof(setmetatable(
	{} :: {
		world: World.World,
		items: { Item },
		byId: { [string]: Item },
		held: string?,
		throwMode: ThrowMode,
		throwHeld: number, -- seconds the power key has been held while Charging (fixed-step time)
		setCharge: number, -- the charge kept while Set
	},
	Pickups
))

local AIM_SAMPLES = 24 -- points along a long item's aim segment

function Pickups.defs(): { ItemDef }
	return Settings.Items
end

function Pickups.findDef(id: string): ItemDef?
	for _, def in Settings.Items do
		if def.id == id then
			return def
		end
	end
	return nil
end

-- Where an item rests at its spawn: its planar spawn point on the highest ground there, plus its rest height.
function Pickups.spawnPose(world: World.World, def: ItemDef): (Vector3, Vector3, Vector3)
	local spawn = def.SpawnPosition
	local groundY = world:groundAt(spawn.X, spawn.Z, spawn.Y + 50) or 0
	return Vector3.new(spawn.X, groundY + def.RestHeight, spawn.Z), def.RestRight, def.RestUp
end

-- `available` lists the ids whose assets exist in the place (all items when omitted). Missing assets have no item.
function Pickups.new(world: World.World, available: { string }?): Pickups
	local self = setmetatable(
		{ world = world, items = {}, byId = {}, held = nil, throwMode = "Idle" :: ThrowMode, throwHeld = 0, setCharge = 0 },
		Pickups
	)
	for order, def in Settings.Items do
		if available == nil or table.find(available, def.id) ~= nil then
			local position, right, up = Pickups.spawnPose(world, def)
			local item: Item = {
				id = def.id,
				def = def,
				order = order,
				status = "Grounded",
				position = position,
				right = right,
				up = up,
				velocity = Vector3.zero,
				spin = Vector3.zero,
				flightTime = 0,
				slowTime = 0,
				grounded = true,
				impacts = 0,
				lastImpact = "",
				throws = 0,
			}
			table.insert(self.items, item)
			self.byId[def.id] = item
		end
	end
	return self
end

local function rest(item: Item)
	item.status = "Grounded"
	item.velocity = Vector3.zero
	item.spin = Vector3.zero
	item.slowTime = 0
	item.grounded = true
end

-- One item back at its spawn, resting.
function Pickups.respawn(self: Pickups, item: Item)
	item.position, item.right, item.up = Pickups.spawnPose(self.world, item.def)
	rest(item)
end

-- Every item back at its spawn (from held, in flight or resting), resting, the hand empty and no throw pending.
-- Reuses the same item records.
function Pickups.reset(self: Pickups)
	for _, item in self.items do
		self:respawn(item)
	end
	self.held = nil
	self:cancelThrow()
end

function Pickups.get(self: Pickups, id: string): Item?
	return self.byId[id]
end

function Pickups.heldItem(self: Pickups): Item?
	local held = self.held
	return if held then self.byId[held] else nil
end

-- The item's aim line: a segment along its local Y through the pivot (a single point for the rock).
function Pickups.aimSegment(item: Item): (Vector3, Vector3)
	local half = item.up * item.def.AimHalfLength
	return item.position - half, item.position + half
end

local function planarDistance(a: Vector3, b: Vector3): number
	local dx, dz = a.X - b.X, a.Z - b.Z
	return math.sqrt(dx * dx + dz * dz)
end

-- The point of segment a-b nearest the body in plan view.
local function nearestPlanar(a: Vector3, b: Vector3, body: Vector3): Vector3
	local ab = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
	local lengthSq = ab:Dot(ab)
	if lengthSq < 1e-9 then
		return a
	end
	local s = math.clamp(Vector3.new(body.X - a.X, 0, body.Z - a.Z):Dot(ab) / lengthSq, 0, 1)
	return a:Lerp(b, s)
end

-- Smallest angle between the ray and the direction to any point of segment a-b (sampled), or nil if the whole
-- segment is behind the ray's origin.
local function aimAngle(origin: Vector3, direction: Vector3, a: Vector3, b: Vector3): number?
	local best: number? = nil
	local samples = if (b - a).Magnitude < 1e-6 then 0 else AIM_SAMPLES
	for i = 0, samples do
		local p = if samples == 0 then a else a:Lerp(b, i / samples)
		local to = p - origin
		local distance = to.Magnitude
		if distance > 1e-6 then
			local cosine = math.clamp(to:Dot(direction) / distance, -1, 1)
			if cosine > 0 then
				local angle = math.acos(cosine)
				if best == nil or angle < (best :: number) then
					best = angle
				end
			end
		end
	end
	return best
end

-- Whether a grounded item can be picked up from `body`, ignoring aim. Returns the reach point and distance, or nil
-- and the reason ("not resting", "out of reach", "too high", "too low", "blocked by <box>").
function Pickups.reachable(self: Pickups, item: Item, body: Vector3): (Vector3?, number, string)
	if item.status ~= "Grounded" then
		return nil, math.huge, "not resting"
	end
	local a, b = Pickups.aimSegment(item)
	local point = nearestPlanar(a, b, body)
	local reach = planarDistance(point, body)
	if reach > Settings.Reach then
		return nil, reach, "out of reach"
	end
	if point.Y - body.Y > Settings.ReachAbove then
		return nil, reach, "too high"
	end
	if body.Y - point.Y > Settings.ReachBelow then
		return nil, reach, "too low"
	end
	-- The hand comes in at the item's height, so a low item behind the crate is blocked while one on its top is not.
	local from = Vector3.new(body.X, point.Y, body.Z)
	if reach > 1e-3 then
		local hit = self.world:sweep(from, point, Settings.ReachProbeRadius)
		if hit ~= nil then
			return nil, reach, "blocked by " .. hit.box.name
		end
	end
	return point, reach, ""
end

-- The item the camera's centre aim selects: grounded, within reach and unobstructed, inside the aim cone. The
-- smallest aim angle wins; candidates within TieAngle of it go by reach distance, then by item order. The second
-- result maps every item id to why it was not selected ("" for the target), for the debug display and the specs.
function Pickups.findTarget(self: Pickups, query: Query): (Target?, { [string]: string })
	local reasons: { [string]: string } = {}
	local direction = if query.direction.Magnitude > 1e-9 then query.direction.Unit else Vector3.new(0, 0, -1)
	local candidates: { Candidate } = {}
	for _, item in self.items do
		local point, reach, why = self:reachable(item, query.body)
		if point == nil then
			reasons[item.id] = why
		else
			local a, b = Pickups.aimSegment(item)
			local angle = aimAngle(query.origin, direction, a, b)
			if angle == nil or angle > Settings.AimCone then
				reasons[item.id] = "not aimed at"
			else
				table.insert(candidates, { item = item, angle = angle, reach = reach, point = point })
			end
		end
	end
	if #candidates == 0 then
		return nil, reasons
	end
	local bestAngle = math.huge
	for _, candidate in candidates do
		bestAngle = math.min(bestAngle, candidate.angle)
	end
	local best: Candidate? = nil
	for _, candidate in candidates do
		if candidate.angle <= bestAngle + Settings.TieAngle then
			local current = best
			if
				current == nil
				or candidate.reach < current.reach - 1e-6
				or (math.abs(candidate.reach - current.reach) <= 1e-6 and candidate.item.order < current.item.order)
			then
				best = candidate
			end
		end
	end
	local chosen = assert(best, "a candidate")
	for _, candidate in candidates do
		reasons[candidate.item.id] = if candidate == chosen then "" else "another item is closer to the aim"
	end
	return { id = chosen.item.id, angle = chosen.angle, reach = chosen.reach, point = chosen.point }, reasons
end

-- Take a grounded item into the right hand. Refused, changing nothing, when the hand is already full or the item is
-- not resting. Reach and aim are the caller's to check (findTarget); this only enforces ownership.
function Pickups.pickUp(self: Pickups, id: string): (boolean, string)
	local item = self.byId[id]
	if item == nil then
		return false, "no item " .. id
	end
	if self.held ~= nil then
		return false, "hand full (" .. (self.held :: string) .. ")"
	end
	if item.status ~= "Grounded" then
		return false, id .. " is not resting"
	end
	item.status = "Held"
	self.held = id
	return true, ""
end

-- The power key went down. With an item in hand and nothing pending it starts charging and returns "charging"; while
-- a power is Set it cancels it and returns "cancelled"; otherwise it does nothing and returns "".
function Pickups.beginCharge(self: Pickups): string
	if self.throwMode == "Set" then
		self:cancelThrow()
		return "cancelled"
	end
	if self.throwMode == "Idle" and self.held ~= nil then
		self.throwMode = "Charging"
		self.throwHeld = 0
		return "charging"
	end
	return ""
end

-- The power key came up: a charge in progress is kept as the Set power.
function Pickups.holdCharge(self: Pickups)
	if self.throwMode == "Charging" then
		self.setCharge = self:charge()
		self.throwMode = "Set"
	end
end

-- Drop any pending throw and its charge.
function Pickups.cancelThrow(self: Pickups)
	self.throwMode = "Idle"
	self.throwHeld = 0
	self.setCharge = 0
end

-- The pending throw's charge, 0..1 (0 when nothing is pending or the power key was only tapped).
function Pickups.charge(self: Pickups): number
	local item = self:heldItem()
	if item == nil or self.throwMode == "Idle" then
		return 0
	end
	if self.throwMode == "Set" then
		return self.setCharge
	end
	return ItemFlight.chargeOf(item.def, self.throwHeld)
end

-- Whether a throw is pending (Charging or Set) with an item in hand: the meter and the preview show.
function Pickups.charging(self: Pickups): boolean
	return self.throwMode ~= "Idle" and self.held ~= nil
end

-- The throw key (left click): if a throw is pending, throw the held item with the launch `makeLaunch` builds for it
-- at the current charge. Throws at most once per pending throw. Returns the launch and that charge, or nil.
function Pickups.fire(self: Pickups, makeLaunch: (Item, number) -> ItemFlight.Launch): (ItemFlight.Launch?, number)
	local pending = self:charging()
	local charge = self:charge()
	self:cancelThrow()
	local item = self:heldItem()
	if not pending or item == nil then
		return nil, 0
	end
	local launch = makeLaunch(item, charge)
	ItemFlight.start(item, launch)
	item.status = "InFlight"
	item.throws += 1
	self.held = nil
	return launch, charge
end

-- The robot fell (not on its feet): any pending throw is cancelled, and the held item, if any, leaves the hand on
-- the launch `makeDrop` builds for it (ItemFlight.dropLaunch), falling, landing and settling like a throw. A drop is
-- not a throw (`throws` does not count it). Returns the dropped item, or nil. Call it every frame the robot is down.
function Pickups.dropOnFall(self: Pickups, makeDrop: (Item) -> ItemFlight.Launch): Item?
	self:cancelThrow()
	local item = self:heldItem()
	if item == nil then
		return nil
	end
	ItemFlight.start(item, makeDrop(item))
	item.status = "InFlight"
	self.held = nil
	return item
end

-- The launch for an item held at the pose (from, right, up) at `charge` (0, the default, is the quick toss): toward
-- the camera centre's aim point, with a share of the robot's planar velocity.
function Pickups.tossLaunch(
	self: Pickups,
	item: Item,
	from: Vector3,
	right: Vector3,
	up: Vector3,
	aim: ItemFlight.Aim,
	bodyVelocity: Vector3,
	charge: number?
): ItemFlight.Launch
	return ItemFlight.launch(self.world, item.def, from, right, up, aim, bodyVelocity, charge or 0)
end

-- One fixed tick: the held throw key's charge time, then every item in flight. A settled item is Grounded where it
-- landed; a lost one returns to spawn.
function Pickups.step(self: Pickups, dt: number)
	if self.throwMode == "Charging" and self.held ~= nil then
		self.throwHeld += dt
	end
	for _, item in self.items do
		if item.status == "InFlight" then
			local result = ItemFlight.step(self.world, item.def, item, dt)
			if result == "Settled" then
				rest(item)
			elseif result == "Lost" then
				self:respawn(item)
				item.lastImpact = "left the arena; returned to spawn"
			end
		end
	end
end

return Pickups
