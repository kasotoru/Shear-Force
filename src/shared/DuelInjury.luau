--!strict
-- Pass 4 Task 1: a duel fighter's injuries. The same damage and break rules as PlayerInjury (Pass 3 Phase 4), on one
-- Damage.Damage, but pure data: it holds no Controller, Swing or Pickups, so the server (DuelSession) applies the
-- consequences to the fighter's own parts and clients can build the same queries from a pose's damage array.
-- Query rules mirror PlayerInjury exactly (same thresholds, same logic).

local Tuning = require(script.Parent.Tuning)
local Damage = require(script.Parent.Damage)
local PracticeTarget = require(script.Parent.PracticeTarget)

local DuelInjury = {}
DuelInjury.__index = DuelInjury

export type DuelInjury = typeof(setmetatable({} :: { damage: Damage.Damage }, DuelInjury))

function DuelInjury.new(): DuelInjury
	return setmetatable({ damage = Damage.new() }, DuelInjury)
end

-- From a pose's six component damages (PracticeTarget.REGIONS order). A region at its threshold is broken; the fight
-- is down when a vital region is.
function DuelInjury.fromDamage(values: { number }): DuelInjury
	local self = DuelInjury.new()
	local damage = self.damage
	for index, id in PracticeTarget.REGIONS do
		local state = damage.regions[id]
		local amount = math.clamp(values[index] or 0, 0, state.threshold)
		state.damage = amount
		if amount >= state.threshold then
			state.broken = true
			table.insert(damage.breaks, id)
			if Damage.isVital(id) and not damage.down then
				damage.down = true
				damage.downBy = id
			end
		end
	end
	return self
end

-- Six entries in PracticeTarget.REGIONS order (Head, Torso, LeftArm, RightArm, LeftLeg, RightLeg), each at most its threshold.
function DuelInjury.values(self: DuelInjury): { number }
	local out = {}
	for index, id in PracticeTarget.REGIONS do
		out[index] = self.damage.regions[id].damage
	end
	return out
end

function DuelInjury.isBroken(self: DuelInjury, region: string): boolean
	return self.damage:isBroken(region)
end

function DuelInjury.broken(self: DuelInjury): { [string]: boolean }
	local out = {}
	for _, id in PracticeTarget.REGIONS do
		if self.damage:isBroken(id) then
			out[id] = true
		end
	end
	return out
end

local function hasArm(self: DuelInjury, side: string): boolean
	return not self.damage:isBroken(side .. "Arm")
end

local function hasLeg(self: DuelInjury, side: string): boolean
	return not self.damage:isBroken(side .. "Leg")
end

-- The holding hand: +1 the right (preferred), -1 the left, nil with no arm left.
function DuelInjury.gripSide(self: DuelInjury): number?
	if hasArm(self, "Right") then
		return 1
	elseif hasArm(self, "Left") then
		return -1
	end
	return nil
end

function DuelInjury.legs(self: DuelInjury): number
	return (if hasLeg(self, "Left") then 1 else 0) + (if hasLeg(self, "Right") then 1 else 0)
end

function DuelInjury.destroyed(self: DuelInjury): boolean
	return self.damage.down
end

function DuelInjury.canPickUp(self: DuelInjury): boolean
	return self:gripSide() ~= nil and not self:destroyed()
end

function DuelInjury.canCommit(self: DuelInjury): boolean
	return hasArm(self, "Left") and hasArm(self, "Right") and self:legs() == 2
end

function DuelInjury.canSwing(self: DuelInjury): boolean
	return self:gripSide() ~= nil and self:legs() >= 1 and not self:destroyed()
end

function DuelInjury.throwCap(self: DuelInjury): number
	return if self:legs() == 0 then Tuning.Injury.LightThrowCap else 1
end

return DuelInjury
