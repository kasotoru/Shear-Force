--!strict
-- Pass 4 Phase 2: the duel's shared items. Pure (Pickups, ItemFlight, DuelNet), so the server, the client's local
-- prediction and the offline specs run the same rules.
--
-- Two parts:
--   Hand   one fighter's item hand: what it holds and its throw charge. `stepHand` is the Pickups.luau throw state
--          machine (Idle / Charging / Set) driven by the edges one record carries (DuelNet), counted in fixed steps. The
--          server steps it once per stepped record; the client replays its own unconfirmed records through the same
--          function on top of the server's hand.
--   Pool   the server-owned items: ONE Pickups instance holds the sword's and the rock's item records, and each is held
--          by at most one slot. Pickup, throw and drop decisions are made here against current server state; items fly
--          through ItemFlight on the fixed step. Nothing here touches Roblox instances: each client draws the authored
--          assets from the pose snapshot.
--
-- Body frame. A hand report places the held item and the camera in the fighter's body frame (DuelNet.toBody), so the
-- server can launch from "where the hand holds it" at its own, current position.

local Tuning = require(script.Parent.Tuning)
local World = require(script.Parent.World)
local Controller = require(script.Parent.Controller)
local Pickups = require(script.Parent.Pickups)
local ItemFlight = require(script.Parent.ItemFlight)
local DuelNet = require(script.Parent.DuelNet)
local Strike = require(script.Parent.Strike)

local Settings = Tuning.Duel.Items
local Duel = Tuning.Duel

local DuelItems = {}
DuelItems.__index = DuelItems

export type HandMode = DuelNet.HandMode
export type Hand = DuelNet.Hand
export type Hold = DuelNet.HandReport
export type Item = Pickups.Item

-- One item flight's impact bookkeeping (reset by every release): who released it, the fighters it has struck, how many
-- impacts it has had, and the ItemFlight extras it is stepped with.
type Flight = {
	owner: number, -- the thrower or dropper's slot (0 unknown)
	struck: { [number]: boolean },
	impacts: number,
	extras: ItemFlight.Extras,
}

-- One impact as DuelItems.step reports it (DuelSession adds the time and files it in Session.impacts).
export type ImpactEvent = {
	item: string,
	serial: number,
	target: number,
	region: string?,
	point: Vector3,
	speed: number,
	thrower: number,
}

export type Pool = typeof(setmetatable(
	{} :: {
		world: World.World,
		pickups: Pickups.Pickups,
		holders: { [string]: number }, -- item id -> the slot holding it
		launches: { [string]: ItemFlight.Launch }, -- the newest throw launch of each item (diagnostics and the specs)
		pickedUp: number, -- counters for the specs
		refused: number,
		thrown: number,
		dropped: number,
		lastRefusal: string, -- why the newest pickup was refused
		flights: { [string]: Flight },
		serials: { [string]: number }, -- impacts so far per item for the whole session (never reset)
		latest: { [string]: DuelNet.ItemImpact }, -- each item's newest impact
		recent: { [string]: { DuelNet.ItemImpact } }, -- each item's last Duel.ImpactHistory impacts, oldest first
		events: { ImpactEvent }, -- impacts of the current DuelItems.step
		assignmentOf: ((slot: number) -> number)?, -- the current step's slot -> assignment lookup (nil outside a step)
	},
	DuelItems
))

-- ---------------------------------------------------------------------------------------------------------
-- Hands

function DuelItems.newHand(): Hand
	return { held = 0, mode = "Idle", throwHeld = 0, setCharge = 0 }
end

function DuelItems.copyHand(hand: Hand): Hand
	return { held = hand.held, mode = hand.mode, throwHeld = hand.throwHeld, setCharge = hand.setCharge }
end

-- Whether a fighter in `mode` is on its feet (the solo rule: Upright or Stumble).
function DuelItems.onFeet(mode: string): boolean
	return mode == "Upright" or mode == "Stumble"
end

local function cancel(hand: Hand)
	hand.mode = "Idle"
	hand.throwHeld = 0
	hand.setCharge = 0
end

-- The pending throw's charge, 0..`cap` (default 1): rising with the held time while Charging, the kept value while Set,
-- 0 when Idle. `cap` is the injured fighter's throw cap (DuelInjury.throwCap), as Pickups.chargeCap.
function DuelItems.charge(hand: Hand, def: Pickups.ItemDef?, cap: number?): number
	if def == nil or hand.mode == "Idle" then
		return 0
	end
	if hand.mode == "Set" then
		return math.min(hand.setCharge, 1, cap or 1)
	end
	return math.min(ItemFlight.chargeOf(def, hand.throwHeld), 1, cap or 1)
end

-- One fixed step of a hand. `tick` carries the step's edges; `holding` is whether an item is in the hand (`def` its
-- definition). Pickup is not decided here (it needs the pool). Not on its feet: any pending throw is cancelled.
-- Returns the edge's result ("", "charging", "set", "cancelled" or "throw") and, for a throw, its charge. A throw
-- leaves the hand empty and Idle: the caller launches the item it held with that charge.
-- Phase 3: `powerBlocked` (a sword swing is under way) refuses a power press, as Swing.powerPress does.
function DuelItems.stepHand(
	hand: Hand,
	tick: DuelNet.Tick,
	dt: number,
	holding: boolean,
	onFeet: boolean,
	def: Pickups.ItemDef?,
	powerBlocked: boolean?,
	cap: number?
): (string, number)
	local pending = hand.mode ~= "Idle"
	if not onFeet or (pending and not holding) then
		local had = pending
		cancel(hand)
		return if had then "cancelled" else "", 0
	end
	local result = ""
	if DuelNet.powerDown(tick) then
		if hand.mode == "Set" then
			cancel(hand)
			result = "cancelled"
		elseif hand.mode == "Idle" and holding and not powerBlocked then
			hand.mode = "Charging"
			hand.throwHeld = 0
			result = "charging"
		end
	end
	if DuelNet.powerUp(tick) and hand.mode == "Charging" then
		hand.setCharge = DuelItems.charge(hand, def, cap)
		hand.mode = "Set"
		result = "set"
	end
	if hand.mode == "Charging" and holding then
		hand.throwHeld += dt
	end
	if DuelNet.throws(tick) and hand.mode ~= "Idle" and holding then
		local charge = DuelItems.charge(hand, def, cap)
		hand.held = 0
		cancel(hand)
		return "throw", charge
	end
	return result, 0
end

-- ---------------------------------------------------------------------------------------------------------
-- Hold poses and launches

-- Whether a hand report is within bounds (a decoded one is already finite and has unit axes).
function DuelItems.acceptHold(report: Hold?): Hold?
	if report == nil then
		return nil
	end
	local item, view = report.item.Magnitude, report.view.Magnitude
	if not (item <= Settings.MaxHoldOffset and view <= Settings.MaxViewOffset) then
		return nil
	end
	return report
end

local DEFAULT: Hold = {
	item = Settings.DefaultHold,
	right = Vector3.new(1, 0, 0),
	up = Vector3.new(0, 1, 0),
	view = Settings.DefaultView,
}

-- Where a fighter at `state` holds an item and where its camera is, in the world: the reported hold (or the default
-- one) placed in the body frame of the fighter's current position and facing. Returns position, right, up, view.
function DuelItems.heldPose(state: { position: Vector3, facing: Vector3 }, hold: Hold?): (Vector3, Vector3, Vector3, Vector3)
	local h = hold or DEFAULT
	local position, facing = state.position, state.facing
	return DuelNet.fromBody(position, facing, h.item, true),
		DuelNet.fromBody(position, facing, h.right, false),
		DuelNet.fromBody(position, facing, h.up, false),
		DuelNet.fromBody(position, facing, h.view, true)
end

-- The throw launch for the record `tick` at `charge`: from the held pose toward the record's quantized look ray, with
-- the fighter's velocity. The server and the client's preview both call this.
function DuelItems.throwLaunch(
	world: World.World,
	def: Pickups.ItemDef,
	state: { position: Vector3, facing: Vector3, velocity: Vector3 },
	hold: Hold?,
	tick: DuelNet.Tick,
	charge: number
): ItemFlight.Launch
	local from, right, up, view = DuelItems.heldPose(state, hold)
	return ItemFlight.launch(world, def, from, right, up, { origin = view, direction = DuelNet.lookOf(tick) }, state.velocity, charge)
end

-- ---------------------------------------------------------------------------------------------------------
-- The pool

-- `available` lists the ids whose assets exist in the place (all items when omitted).
function DuelItems.new(world: World.World, available: { string }?): Pool
	return setmetatable({
		world = world,
		pickups = Pickups.new(world, available),
		holders = {},
		launches = {},
		pickedUp = 0,
		refused = 0,
		thrown = 0,
		dropped = 0,
		lastRefusal = "",
		flights = {},
		serials = {},
		latest = {},
		recent = {},
		events = {},
	}, DuelItems)
end

-- The item at `index` (its position in Tuning.Pickups.Items), or nil when it does not exist this session.
function DuelItems.itemAt(self: Pool, index: number): Item?
	local def = Tuning.Pickups.Items[index]
	if def == nil then
		return nil
	end
	return self.pickups.byId[def.id]
end

-- Take a grounded item into `slot`'s empty hand. Everything is checked against current state: the hand is empty, the
-- item rests, and it is within reach of `body` with nothing blocking (Pickups.reachable). One owner, always.
function DuelItems.pickUp(self: Pool, slot: number, hand: Hand, index: number, body: Vector3): (boolean, string)
	local item = self:itemAt(index)
	if item == nil then
		self.refused += 1
		self.lastRefusal = "no such item"
		return false, "no such item"
	end
	if hand.held ~= 0 then
		self.refused += 1
		self.lastRefusal = "hand full"
		return false, "hand full"
	end
	local point, _, why = self.pickups:reachable(item, body)
	if point == nil then
		self.refused += 1
		self.lastRefusal = why
		return false, why
	end
	item.status = "Held"
	self.holders[item.id] = slot
	hand.held = item.order
	self.pickedUp += 1
	return true, ""
end

local function recordImpact(self: Pool, item: Item, flight: Flight, target: number, region: string?, point: Vector3, speed: number)
	local serial = (self.serials[item.id] or 0) + 1
	self.serials[item.id] = serial
	local lookup = self.assignmentOf
	local assignment = if target ~= 0 and lookup ~= nil then lookup(target) else 0
	local impact = { serial = serial, target = target, assignment = assignment, region = region, point = point, speed = speed }
	self.latest[item.id] = impact
	local recent = self.recent[item.id]
	if recent == nil then
		recent = {}
		self.recent[item.id] = recent
	end
	table.insert(recent, impact)
	if #recent > Duel.ImpactHistory then
		table.remove(recent, 1)
	end
	table.insert(
		self.events,
		{ item = item.id, serial = serial, target = target, region = region, point = point, speed = speed, thrower = flight.owner }
	)
end

-- A new flight's bookkeeping. The same record (and its closures) is reused by every flight of the item.
local function newFlight(self: Pool, item: Item, owner: number): Flight
	local flight = self.flights[item.id]
	if flight == nil then
		local made: Flight
		made = {
			owner = owner,
			struck = {},
			impacts = 0,
			extras = {
				colliders = {},
				struck = {},
				onFighter = function(slot: number, box: Strike.Box, point: Vector3, speed: number)
					made.impacts += 1
					recordImpact(self, item, made, slot, box.region, point, speed)
				end,
				onWorld = function(_name: string, point: Vector3, speed: number)
					made.impacts += 1
					-- Only the flight's first impact of all is published for the arena, and only a hard one.
					if made.impacts == 1 and speed >= Duel.ArenaImpactCueSpeed then
						recordImpact(self, item, made, 0, nil, point, speed)
					end
				end,
			},
		}
		made.struck = made.extras.struck
		self.flights[item.id] = made
		flight = made
	end
	local current = flight :: Flight
	current.owner = owner
	current.impacts = 0
	table.clear(current.struck)
	return current
end

local function release(self: Pool, item: Item, launch: ItemFlight.Launch, owner: number)
	ItemFlight.start(item, launch)
	item.status = "InFlight"
	self.holders[item.id] = nil
	newFlight(self, item, owner)
end

-- The hand's item leaves it on a drop (a fall, a disconnect): from the held pose with the fighter's velocity, nothing
-- added. The pending throw is cleared. A drop is not a throw (`throws` does not count it). Returns the item, or nil.
-- `slot` (optional) is the dropper, whom the item cannot strike for Duel.ItemSelfIgnore.
function DuelItems.drop(
	self: Pool,
	hand: Hand,
	state: { position: Vector3, facing: Vector3, velocity: Vector3 },
	hold: Hold?,
	slot: number?
): Item?
	local item = self:itemAt(hand.held)
	cancel(hand)
	if item == nil or item.status ~= "Held" then
		hand.held = 0
		return nil
	end
	local from, right, up = DuelItems.heldPose(state, hold)
	release(self, item, ItemFlight.dropLaunch(item.def, from, right, up, state.velocity), slot or 0)
	hand.held = 0
	self.dropped += 1
	return item
end

-- One fighter's step of items, after its movement step: `state` is the fighter's state after the step. A fall drops the
-- held item once and clears the charge (from `hold`, the last movement report); a throw launches from `throwHold`, the
-- throw record's own sample (nil: the default hold); otherwise a pickup press is decided, then the hand steps and a throw launches.
-- `swingBusy` (Phase 3: the fighter's sword swing is not Idle) refuses a power press.
-- Pass 4 Task 1: `cap` is the throw cap (charge limit); `canPickUp` false (no arm left, or destroyed) refuses a pickup
-- press with reason "no hand" (lastRefusal).
-- Returns what happened: "", "picked", "refused", "thrown" or "dropped".
function DuelItems.applyRecord(
	self: Pool,
	slot: number,
	hand: Hand,
	tick: DuelNet.Tick,
	state: Controller.State,
	hold: Hold?,
	dt: number,
	throwHold: Hold?,
	swingBusy: boolean?,
	cap: number?,
	canPickUp: boolean?
): string
	if not DuelItems.onFeet(state.mode) then
		local item = self:drop(hand, state :: any, hold, slot)
		cancel(hand)
		return if item then "dropped" else ""
	end
	local event = ""
	local index = DuelNet.pickupOf(tick)
	if index ~= 0 then
		if canPickUp == false then
			self.refused += 1
			self.lastRefusal = "no hand"
			event = "refused"
		else
			local ok = self:pickUp(slot, hand, index, state.position)
			event = if ok then "picked" else "refused"
		end
	end
	local heldIndex = hand.held
	local item = if heldIndex ~= 0 then self:itemAt(heldIndex) else nil
	local result, charge = DuelItems.stepHand(hand, tick, dt, heldIndex ~= 0, true, if item then item.def else nil, swingBusy, cap)
	if result == "throw" and item ~= nil and item.status == "Held" then
		local launch = DuelItems.throwLaunch(self.world, item.def, state :: any, throwHold, tick, charge)
		release(self, item, launch, slot)
		self.launches[item.id] = launch
		item.throws += 1
		self.thrown += 1
		return "thrown"
	end
	return event
end

-- One fixed step of every item in flight: a settled item rests where it landed (pickable), a lost one returns to its
-- spawn. `bodies` (the session passes DuelSession.bodyBoxes) gives a slot's body boxes, `slots` lists the fighters present:
-- a flying item then also strikes them.
-- Approximation: the boxes are the fighters' CURRENT ones (no per-tick box history, no deferral to a later verdict, unlike
-- sword sweeps); the item's swept motion this step is tested against them (ItemFlight.step, nearest contact against the
-- World's too). A fighter struck once is skipped for the rest of the flight, and the thrower or dropper for ItemSelfIgnore
-- after release. Returns this step's impacts (also in `events` until the next step).
-- `assignments` (optional) gives a slot's current assignment id, recorded on each impact (0 without it and for the arena).
function DuelItems.step(
	self: Pool,
	dt: number,
	bodies: ((slot: number) -> { Strike.Box })?,
	slots: { number }?,
	assignments: ((slot: number) -> number)?
): { ImpactEvent }
	table.clear(self.events)
	if bodies == nil then
		self.pickups:step(dt)
		return self.events
	end
	self.assignmentOf = assignments
	local boxes: { [number]: { Strike.Box } } = {}
	self.pickups:step(dt, function(item: Item): ItemFlight.Extras?
		local flight = self.flights[item.id]
		if flight == nil then
			flight = newFlight(self, item, 0)
		end
		local current = flight :: Flight
		local extras = current.extras
		table.clear(extras.colliders)
		for _, slot in (slots or {}) :: { number } do
			if current.struck[slot] or (slot == current.owner and item.flightTime < Duel.ItemSelfIgnore) then
				continue
			end
			local list = boxes[slot]
			if list == nil then
				list = bodies(slot)
				boxes[slot] = list
			end
			for _, box in list do
				table.insert(extras.colliders, { slot = slot, box = box })
			end
		end
		return extras
	end)
	self.assignmentOf = nil
	return self.events
end

-- Every item as the pose snapshot carries it.
function DuelItems.poseItems(self: Pool): { DuelNet.PoseItem }
	local out: { DuelNet.PoseItem } = {}
	for _, item in self.pickups.items do
		table.insert(out, {
			index = item.order,
			id = item.id,
			status = item.status,
			holder = if item.status == "Held" then (self.holders[item.id] or 0) else 0,
			throws = item.throws,
			position = item.position,
			right = item.right,
			up = item.up,
			impact = self.latest[item.id],
			impacts = if self.recent[item.id] ~= nil then table.clone(self.recent[item.id]) else nil,
		})
	end
	return out
end

return DuelItems
