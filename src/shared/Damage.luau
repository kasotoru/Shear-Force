--!strict
-- Pass 3 Phase 3: component damage and break rules. Rig-independent: it knows the six region IDs
-- (PracticeTarget.REGIONS) and Tuning.Damage, nothing about parts or geometry, so the practice target and (Phase 4)
-- the player use the same rules.
--
--   damage    a glance deals Tuning.Damage.Glance; a clean cut deals Tuning.Damage.Clean[kind] (Quick 2, Committed 3)
--   break     a region breaks once its damage reaches its threshold; the break is applied exactly once and the region
--             takes no further hits (Strike.removeRegion takes it out of the blade test)
--   down      breaking a vital region (head or torso) ends the fight: later hits on what is left deal nothing
--
-- One swing resolves at most one region (Swing and Strike stop at the first contact), so damage never spills over
-- to the next region, even when the first one breaks. Pure Luau.

local Tuning = require(script.Parent.Tuning)
local PracticeTarget = require(script.Parent.PracticeTarget)

local Settings = Tuning.Damage

export type Region = {
	id: string,
	damage: number,
	threshold: number,
	broken: boolean,
}

-- What one hit did. `amount` is the damage it would deal; `dealt` is what it actually added (0 when ignored).
export type Event = {
	region: string,
	result: string, -- "clean", "glance" or "hilt"
	cut: string, -- "Quick" or "Committed"
	amount: number,
	dealt: number,
	before: number,
	after: number,
	threshold: number,
	broke: boolean, -- this hit broke the region
	down: boolean, -- this hit ended the fight
	ignored: string?, -- why it dealt nothing: "already broken", "fight over"
}

local Damage = {}
Damage.__index = Damage

export type Damage = typeof(setmetatable(
	{} :: {
		regions: { [string]: Region },
		down: boolean, -- a vital region is broken: the fight is over
		downBy: string?, -- the region that ended it
		breaks: { string }, -- regions in the order they broke
		events: number,
		last: Event?,
	},
	Damage
))

-- Damage a hit deals before thresholds: the glance value, or the clean value for the cut's kind.
function Damage.amount(result: string, cut: string): number
	if result == "clean" then
		local clean = (Settings.Clean :: any)[cut]
		assert(clean ~= nil, "unknown cut kind " .. tostring(cut))
		return clean
	end
	if result == "hilt" then
		return Settings.Hilt
	end
	return Settings.Glance
end

function Damage.threshold(region: string): number
	local threshold = (Settings.Thresholds :: any)[region]
	assert(threshold ~= nil, "unknown region " .. tostring(region))
	return threshold
end

function Damage.isVital(region: string): boolean
	return (Settings.Vital :: any)[region] == true
end

function Damage.new(): Damage
	local self = setmetatable({
		regions = {} :: { [string]: Region },
		down = false,
		downBy = nil :: string?,
		breaks = {} :: { string },
		events = 0,
		last = nil :: Event?,
	}, Damage)
	self:reset()
	return self
end

-- Every region intact and undamaged, the fight back on.
function Damage.reset(self: Damage)
	for _, id in PracticeTarget.REGIONS do
		self.regions[id] = { id = id, damage = 0, threshold = Damage.threshold(id), broken = false }
	end
	self.down = false
	self.downBy = nil
	table.clear(self.breaks)
	self.last = nil
end

-- Apply one hit on `region`. Returns what happened (also kept as `last`).
function Damage.apply(self: Damage, region: string, result: string, cut: string): Event
	local state = self.regions[region]
	assert(state ~= nil, "unknown region " .. tostring(region))
	local amount = Damage.amount(result, cut)
	local event: Event = {
		region = region,
		result = result,
		cut = cut,
		amount = amount,
		dealt = 0,
		before = state.damage,
		after = state.damage,
		threshold = state.threshold,
		broke = false,
		down = false,
		ignored = nil,
	}
	if state.broken then
		event.ignored = "already broken"
	elseif self.down then
		event.ignored = "fight over"
	else
		-- Damage stops at the threshold: the overflow of a breaking hit goes nowhere.
		state.damage = math.min(state.damage + amount, state.threshold)
		event.dealt = state.damage - event.before
		event.after = state.damage
		if state.damage >= state.threshold then
			state.broken = true
			event.broke = true
			table.insert(self.breaks, region)
			if Damage.isVital(region) then
				self.down = true
				self.downBy = region
				event.down = true
			end
		end
	end
	self.events += 1
	self.last = event
	return event
end

-- Apply a blade hit (Swing.Hit's region, result and cut): nil for a hit on the arena (a crate or wall takes no
-- damage).
function Damage.fromHit(self: Damage, region: string?, result: string, cut: string): Event?
	if region == nil then
		return nil
	end
	return self:apply(region, result, cut)
end

function Damage.isBroken(self: Damage, region: string): boolean
	local state = self.regions[region]
	return state ~= nil and state.broken
end

-- One line for F3 and the label: "LeftArm 2/3", "Head BROKEN".
function Damage.describe(self: Damage, region: string): string
	local state = self.regions[region]
	if state.broken then
		return region .. " BROKEN"
	end
	return string.format("%s %d/%d", region, state.damage, state.threshold)
end

-- All six, in PracticeTarget.REGIONS order, for F3.
function Damage.summary(self: Damage): string
	local parts = {}
	for _, id in PracticeTarget.REGIONS do
		table.insert(parts, self:describe(id))
	end
	return table.concat(parts, "  ") .. (if self.down then "  — DOWN (" .. tostring(self.downBy) .. ")" else "")
end

return Damage
