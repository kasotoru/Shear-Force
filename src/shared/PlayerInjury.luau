--!strict
-- Pass 3 Phase 4: the player's injuries. The same damage and break rules as the practice target (Damage.luau) on
-- the player's six components, and what a break does to the robot:
--
--   holding arm   the held item drops once through the Pass 2 drop path (Pickups.dropOnFall) and any swing or throw
--                 in progress is cancelled; the grip moves to the other hand if it is still there
--   one arm       the surviving hand picks up, tosses and throws, and makes quick cuts only (no committed cut)
--   no arms       no pickup, throw or swing; the robot still moves and aims
--   one leg       the Controller hops (Controller.setLegs); quick cuts and full throws stay, the committed cut goes
--   no legs       the Controller crawls; light throws only (Tuning.Injury.LightThrowCap), no swings
--   head, torso   the attempt ends (Controller.destroy): the robot goes down and only R brings it back
--
-- `sync` pushes the limits to Swing (holding side, committed cut, swinging at all) and Pickups (throw power cap).
-- Pure Luau, like everything it drives, so the offline specs run it unchanged.

local Tuning = require(script.Parent.Tuning)
local Damage = require(script.Parent.Damage)
local Pickups = require(script.Parent.Pickups)
local Swing = require(script.Parent.Swing)
local Controller = require(script.Parent.Controller)
local ItemFlight = require(script.Parent.ItemFlight)

local Settings = Tuning.Injury

export type Outcome = {
	event: Damage.Event,
	dropped: string?, -- the item the lost holding arm dropped
	notice: string, -- one line for the HUD and F3
}

local PlayerInjury = {}
PlayerInjury.__index = PlayerInjury

export type PlayerInjury = typeof(setmetatable(
	{} :: {
		damage: Damage.Damage,
		controller: Controller.Controller,
		pickups: Pickups.Pickups,
		swing: Swing.Swing,
		drops: number, -- items dropped by a lost holding arm (for the specs and F3)
		notice: string,
	},
	PlayerInjury
))

function PlayerInjury.new(controller: Controller.Controller, pickups: Pickups.Pickups, swing: Swing.Swing): PlayerInjury
	local self = setmetatable({
		damage = Damage.new(),
		controller = controller,
		pickups = pickups,
		swing = swing,
		drops = 0,
		notice = "",
	}, PlayerInjury)
	self:sync()
	return self
end

function PlayerInjury.hasArm(self: PlayerInjury, side: string): boolean
	return not self.damage:isBroken(side .. "Arm")
end

function PlayerInjury.hasLeg(self: PlayerInjury, side: string): boolean
	return not self.damage:isBroken(side .. "Leg")
end

-- The holding hand: +1 the right (preferred), -1 the left, nil with no arm left.
function PlayerInjury.gripSide(self: PlayerInjury): number?
	if self:hasArm("Right") then
		return 1
	elseif self:hasArm("Left") then
		return -1
	end
	return nil
end

-- "Right", "Left" or nil: the hand the item is drawn in.
function PlayerInjury.gripName(self: PlayerInjury): string?
	local side = self:gripSide()
	if side == nil then
		return nil
	end
	return if side > 0 then "Right" else "Left"
end

function PlayerInjury.legs(self: PlayerInjury): number
	return (if self:hasLeg("Left") then 1 else 0) + (if self:hasLeg("Right") then 1 else 0)
end

function PlayerInjury.destroyed(self: PlayerInjury): boolean
	return self.damage.down
end

function PlayerInjury.canPickUp(self: PlayerInjury): boolean
	return self:gripSide() ~= nil and not self:destroyed()
end

-- The committed cut needs both arms and both legs (the heavy drive); quick cuts need a hand and a leg to stand on.
function PlayerInjury.canCommit(self: PlayerInjury): boolean
	return self:hasArm("Left") and self:hasArm("Right") and self:legs() == 2
end

function PlayerInjury.canSwing(self: PlayerInjury): boolean
	return self:gripSide() ~= nil and self:legs() >= 1 and not self:destroyed()
end

function PlayerInjury.throwCap(self: PlayerInjury): number
	return if self:legs() == 0 then Settings.LightThrowCap else 1
end

-- Push the limits to the swing and the throw.
function PlayerInjury.sync(self: PlayerInjury)
	self.swing:setLimits(self:gripSide() or 1, self:canCommit(), self:canSwing())
	self.pickups.chargeCap = self:throwCap()
end

-- Apply one hit to the player's `region`. `makeDrop` builds the drop launch for the held item (Main: from where the
-- hand holds it), as Pickups.dropOnFall takes it.
function PlayerInjury.apply(
	self: PlayerInjury,
	region: string,
	result: string,
	cut: string,
	makeDrop: (Pickups.Item) -> ItemFlight.Launch
): Outcome
	local gripBefore = self:gripSide()
	local event = self.damage:apply(region, result, cut)
	local dropped: string? = nil
	local notice = if event.ignored
		then string.format("%s: no damage (%s)", region, event.ignored)
		else string.format("%s +%d -> %d/%d", region, event.dealt, event.after, event.threshold)
	if event.broke then
		notice = region .. " LOST"
		if region == "LeftArm" or region == "RightArm" then
			local lostSide = if region == "RightArm" then 1 else -1
			if lostSide == gripBefore then
				-- The holding arm: whatever it held falls, once, the way a fall drops it.
				self.swing:cancel("arm lost")
				local item = self.pickups:dropOnFall(makeDrop)
				if item ~= nil then
					dropped = item.id
					self.drops += 1
					notice ..= ": dropped " .. item.id
				end
			end
		elseif region == "LeftLeg" or region == "RightLeg" then
			self.controller:setLegs(self:hasLeg("Left"), self:hasLeg("Right"))
		end
		if event.down then
			self.controller:destroy(region .. " destroyed")
			notice = region .. " DESTROYED: press R to reset"
		end
	end
	self:sync()
	self.notice = notice
	return { event = event, dropped = dropped, notice = notice }
end

-- Every component back (R). Call after Controller.reset and Pickups.reset.
function PlayerInjury.reset(self: PlayerInjury)
	self.damage:reset()
	self.controller:setLegs(true, true)
	self.notice = ""
	self:sync()
end

-- One line for F3.
function PlayerInjury.summary(self: PlayerInjury): string
	local grip = self:gripName()
	return string.format(
		"%s  | grip %s, legs %d%s%s, throw cap %d%%",
		self.damage:summary(),
		grip or "none",
		self:legs(),
		if self:canCommit() then ", committed ok" else ", quick cuts only",
		if self:canSwing() then "" else ", NO SWING",
		math.floor(self:throwCap() * 100 + 0.5)
	)
end

return PlayerInjury
