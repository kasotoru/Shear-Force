--!strict
-- Planar velocity integration. Pure: no engine access beyond Vector3.
--
-- The requested velocity change is split into a "free" part (speeding up along the current travel
-- direction) and a "held" part (turning, braking, reversing) that the feet must hold through friction.
-- The held part is applied up to the current grip. Demand beyond grip is returned as `excess`: it does not
-- change velocity, it pushes the body off balance, and Controller turns it into lean.
--
-- Easing off is safe: releasing all input, or only asking for less speed in the same direction, is a
-- controlled stop that brakes as hard as the grip allows and never produces excess.

local Tuning = require(script.Parent.Tuning)

local Movement = Tuning.Movement

local Locomotion = {}

local ZERO = Vector3.new(0, 0, 0)
local CONTROLLED_ALIGNMENT = 0.95

function Locomotion.planar(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

function Locomotion.speedFraction(speed: number): number
	return math.clamp(speed / Movement.SprintSpeed, 0, 1)
end

-- Grip (studs/s^2) at this speed with this support quality (1 = both feet planted).
function Locomotion.grip(speed: number, supportFactor: number): number
	local a = Locomotion.speedFraction(speed)
	return (Movement.GripAtRest + (Movement.GripAtSprint - Movement.GripAtRest) * a) * supportFactor / Movement.Momentum
end

export type StepResult = {
	velocity: Vector3,
	excess: Vector3, -- unheld acceleration demand (studs/s^2), in the direction the feet were asked to push
	requested: Vector3, -- requested acceleration before grip
}

-- Advance planar velocity toward `desired` over dt. `accelScale` scales the acceleration and braking rates
-- (stumbling robots control less); `brakeCap` optionally caps braking (the coast while easing off a stumble).
function Locomotion.step(velocity: Vector3, desired: Vector3, grip: number, dt: number, accelScale: number, brakeCap: number?): StepResult
	local delta = desired - velocity
	local deltaMagnitude = delta.Magnitude
	if deltaMagnitude < 1e-6 or dt <= 0 then
		return { velocity = desired, excess = ZERO, requested = ZERO }
	end

	local speed = velocity.Magnitude
	local desiredMagnitude = desired.Magnitude
	local moving = speed > Movement.StopSpeed
	local braking = moving and (desiredMagnitude < speed - 1e-3 or desired:Dot(velocity) < 0)
	-- Acceleration along the travel direction is free and limited by the acceleration rate. Everything else (braking,
	-- reversing, turning) is "held" by the feet: it is limited by the braking rate, which with less momentum is higher.
	local freeRate = Movement.Acceleration * accelScale
	local heldRate = (if braking then Movement.Braking else Movement.Acceleration) / Movement.Momentum * accelScale
	if braking and brakeCap then
		heldRate = math.min(heldRate, brakeCap)
	end
	if braking and desiredMagnitude < 1e-3 then
		-- Every key released: roll out instead of a dead stop (firm at speed, a gentle tail as it slows).
		heldRate = (Movement.ReleaseDecel + Movement.ReleaseDecelPerSpeed * speed) * accelScale
	end
	local free: Vector3
	local held: Vector3
	if moving then
		local travel = velocity / speed
		local along = delta:Dot(travel)
		local freeWanted = travel * math.max(0, along)
		free = if freeWanted.Magnitude / dt > freeRate then freeWanted.Unit * freeRate else freeWanted / dt
		local heldWanted = delta - freeWanted
		held = if heldWanted.Magnitude / dt > heldRate then heldWanted.Unit * heldRate else heldWanted / dt
	else
		free = delta.Unit * math.min(deltaMagnitude / dt, freeRate)
		held = ZERO
	end
	local requested = free + held

	local heldApplied = held
	local excess = ZERO
	local heldMagnitude = held.Magnitude
	if heldMagnitude > grip then
		heldApplied = held.Unit * grip
		local controlled = desiredMagnitude < 1e-3 or (moving and desired.Unit:Dot(velocity / speed) > CONTROLLED_ALIGNMENT)
		if not controlled then
			excess = held - heldApplied
		end
	end

	-- Less momentum: the feet can redirect the body harder than they can hold it balanced. The velocity change
	-- applied may be up to TurnAuthority times the grip (the `excess` above still counts only what grip could hold,
	-- so the extra turning costs balance exactly as before), and a turn that does not ask for a lower speed does
	-- not brake along the old direction as much (TurnSpeedKeep is the share of that braking that still applies).
	if moving and heldMagnitude > 1e-6 then
		local travel = velocity / speed
		local along = held:Dot(travel)
		local turning = desiredMagnitude >= speed - 1e-3
		-- A sprinting body is heavy: it redirects less and sheds more speed in a turn than a walking one.
		local heavy = Locomotion.speedFraction(speed)
		local authority = Movement.TurnAuthority + (Movement.TurnAuthoritySprint - Movement.TurnAuthority) * heavy
		local keep = Movement.TurnSpeedKeep + (Movement.TurnSpeedKeepSprint - Movement.TurnSpeedKeep) * heavy
		local wanted = held
		if turning and along < 0 then
			wanted = held - travel * (along * (1 - keep))
		end
		local limit = grip * authority
		heldApplied = if wanted.Magnitude > limit then wanted.Unit * limit else wanted
	end
	local newVelocity = velocity + (free + heldApplied) * dt
	-- Never overshoot the request on a single tick.
	if (desired - newVelocity):Dot(delta) < 0 then
		newVelocity = desired
	end
	return { velocity = Locomotion.planar(newVelocity), excess = excess, requested = requested }
end

-- Rotate a planar unit facing toward `target` by at most maxAngle radians.
function Locomotion.turnToward(facing: Vector3, target: Vector3, maxAngle: number): Vector3
	if target.Magnitude < 1e-6 then
		return facing
	end
	local goal = target.Unit
	local cross = facing.Z * goal.X - facing.X * goal.Z -- positive: goal is clockwise from facing seen from above
	local dot = math.clamp(facing:Dot(goal), -1, 1)
	local angle = math.acos(dot)
	if angle <= maxAngle then
		return goal
	end
	local step = if cross >= 0 then maxAngle else -maxAngle
	-- Rotation about +Y by -step keeps the sign convention of `cross`.
	local c, s = math.cos(step), math.sin(step)
	return Vector3.new(facing.X * c + facing.Z * s, 0, -facing.X * s + facing.Z * c).Unit
end

-- Spring-damper facing. Instead of turning at a constant rate, the turn speed `omega` (rad/s, positive = toward
-- -X when facing -Z, i.e. a left turn) is accelerated toward a desired value that
--   * rises with the remaining angle (stiffness, so the last part of a turn eases out),
--   * never exceeds maxRate, and
--   * never exceeds what `accel` can still stop within the remaining angle (so it cannot overshoot).
-- With no target the turn speed just decays at `accel`. Returns the new facing and omega.
function Locomotion.turnSpring(
	facing: Vector3,
	target: Vector3?,
	omega: number,
	maxRate: number,
	accel: number,
	stiffness: number,
	dt: number
): (Vector3, number)
	local desiredOmega = 0
	local remaining = 0
	local goal: Vector3? = nil
	if target and target.Magnitude > 1e-6 then
		local g = target.Unit
		local cross = facing.Z * g.X - facing.X * g.Z
		local dot = math.clamp(facing:Dot(g), -1, 1)
		local e = math.atan2(cross, dot)
		remaining = math.abs(e)
		goal = g
		local speed = math.min(maxRate, stiffness * remaining, math.sqrt(2 * accel * remaining))
		desiredOmega = if e >= 0 then speed else -speed
	end
	local change = math.clamp(desiredOmega - omega, -accel * dt, accel * dt)
	local newOmega = omega + change
	local step = newOmega * dt
	if goal and (remaining < 1e-3 or math.abs(step) >= remaining) and (step >= 0) == (desiredOmega >= 0) then
		return goal, 0
	end
	local c, s = math.cos(step), math.sin(step)
	local rotated = Vector3.new(facing.X * c + facing.Z * s, 0, -facing.X * s + facing.Z * c)
	return rotated.Unit, newOmega
end

return Locomotion
