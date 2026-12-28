--!strict
-- Pass 4 Phases 10-11: the shove's attacker side, one small state that the server (DuelSession.advance) and the owner's
-- prediction (DuelEdges.stepFighter) step identically from the same records, so the lockout never disagrees.
--
-- A shove is one short-range push (F, or the touch SHOVE button). Starting one (tryStart) costs a Cooldown before the
-- next and a short Recovery during which the attacker cannot start a cut, press power or throw, and moves slower
-- (moveScale). Whether it reaches anyone (range, facing, cover, the target's stance) is the server's alone
-- (DuelSession); the attacker pays the same whether it connects or whiffs. A shove with a swing under way or a throw
-- pending is refused (no timers start). Space stays get-up; there is no dodge and no disarm.

local Tuning = require(script.Parent.Tuning)

local Settings = Tuning.Shove

local Shove = {}

export type Shove = { cooldown: number, recovery: number }

function Shove.new(): Shove
	return { cooldown = 0, recovery = 0 }
end

function Shove.reset(self: Shove)
	self.cooldown, self.recovery = 0, 0
end

-- Advance the timers by one fixed step.
function Shove.step(self: Shove, dt: number)
	self.cooldown = math.max(0, self.cooldown - dt)
	self.recovery = math.max(0, self.recovery - dt)
end

-- Start a shove when `allowed` (the caller's stance and busy checks) and the cooldown is over. Returns whether it began.
function Shove.tryStart(self: Shove, allowed: boolean): boolean
	if not allowed or self.cooldown > 1e-9 then
		return false
	end
	self.cooldown, self.recovery = Settings.Cooldown, Settings.Recovery
	return true
end

-- True while the attacker is in the shove's recovery: no cut, no power press, no throw.
function Shove.busy(self: Shove): boolean
	return self.recovery > 1e-9
end

-- Movement scale for this step (1 outside the recovery).
function Shove.moveScale(self: Shove): number
	return if self.recovery > 1e-9 then Settings.RecoveryMove else 1
end

-- The pose carries the timers as u8 fixed ticks (so the owner's restore matches the server's exactly): Cooldown 1.2 s is
-- 144 of the 255 it can count.
function Shove.toTicks(seconds: number): number
	return math.clamp(math.floor(seconds * Tuning.Simulation.StepRate + 0.5), 0, 255)
end

function Shove.fromTicks(ticks: number): number
	return ticks / Tuning.Simulation.StepRate
end

-- The movement scale a record was stepped with, `back` records before the one after which the timers read `cooldown`
-- (a shove starts after its record's step, so the recovery slows the records after it).
function Shove.scaleBefore(cooldown: number, back: number): number
	if cooldown <= 1e-9 then
		return 1
	end
	local since = Shove.toTicks(Settings.Cooldown) - Shove.toTicks(cooldown) - back -- records from the start to that one
	return if since >= 1 and since <= Shove.toTicks(Settings.Recovery) then Settings.RecoveryMove else 1
end

function Shove.restore(self: Shove, cooldown: number, recovery: number)
	self.cooldown, self.recovery = cooldown, recovery
end

-- The kick (rad/s) and the velocity (studs/s) a shove gives a target, from its planar velocity along `dir` (the push),
-- its stumble blend, whether it was shoved within Immunity (a repeat) and whether it is in a released cut's recovery.
-- Stable: Base; sideways movement (up to SidewaysSpeed across the push), a stumble in progress and a cut's recovery raise
-- it; never above MaxKick.
function Shove.kick(across: number, stumbleBlend: number, repeated: boolean, recovering: boolean?): (number, number)
	local lateral = math.clamp(math.abs(across) / Settings.SidewaysSpeed, 0, 1)
	local raise = Settings.SidewaysGain * lateral + Settings.StumbleGain * math.clamp(stumbleBlend, 0, 1)
	if recovering then
		raise += Settings.RecoveryGain
	end
	local kick = Settings.Base * (1 + raise)
	local speed = Settings.Speed
	if repeated then
		kick *= Settings.RepeatScale
		speed *= Settings.RepeatScale
	end
	return math.min(kick, Settings.MaxKick), speed
end

return Shove
