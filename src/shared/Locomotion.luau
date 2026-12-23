--!strict
-- Planar velocity integration. Pure: no engine access beyond Vector3.
--
-- One predictable response, the same whether the player is starting, cruising, cutting, reversing or letting go:
--   * Speed moves toward the requested speed: up at Movement.Acceleration, down at the braking rate
--     (Movement.Braking + Movement.BrakingPerSpeed x speed, so a sprint stop is firmer but still carries further).
--     Releasing every key brakes at exactly that rate: there is no separate roll-out.
--   * Heading rotates toward the requested direction at the steering rate (lateral acceleration Movement.Steering,
--     less at sprint speed so a sprint still has weight); the slower the body, the faster it can rotate.
--   * A sharp cut asks for less speed while the heading comes round (TurnSpeedKeep), so a hard turn bites
--     instead of drifting wide. A full reversal (ReverseAngle or more) does not arc: it brakes straight through zero
--     and pushes off the other way.
-- Steering demand never pushes the robot off balance. Balance is disturbed only by real events (trips, impacts,
-- running out of ground), handled by Controller.

local Tuning = require(script.Parent.Tuning)

local Movement = Tuning.Movement

local Locomotion = {}

local ZERO = Vector3.new(0, 0, 0)

function Locomotion.planar(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

function Locomotion.speedFraction(speed: number): number
	return math.clamp(speed / Movement.SprintSpeed, 0, 1)
end

-- Braking rate (studs/s^2) at this speed.
function Locomotion.braking(speed: number): number
	return Movement.Braking + Movement.BrakingPerSpeed * speed
end

-- Steering (lateral acceleration, studs/s^2) at this speed: full at walk speed and below, the sprint value at sprint.
function Locomotion.steering(speed: number): number
	local heavy = math.clamp((speed - Movement.WalkSpeed) / (Movement.SprintSpeed - Movement.WalkSpeed), 0, 1)
	return Movement.Steering + (Movement.SteeringSprint - Movement.Steering) * heavy
end

export type StepResult = {
	velocity: Vector3,
	requested: Vector3, -- the acceleration applied this step (studs/s^2): the push the feet make
}

local function approach(value: number, target: number, up: number, down: number): number
	if target > value then
		return math.min(target, value + up)
	end
	return math.max(target, value - down)
end

-- Advance planar velocity toward `desired` over dt. `control` (0..1) scales every rate: 1 on the feet, less while
-- stumbling or with no planted foot in reach.
function Locomotion.step(velocity: Vector3, desired: Vector3, dt: number, control: number): StepResult
	velocity = Locomotion.planar(velocity)
	desired = Locomotion.planar(desired)
	if dt <= 0 or (desired - velocity).Magnitude < 1e-6 then
		return { velocity = desired, requested = ZERO }
	end
	local speed = velocity.Magnitude
	local desiredSpeed = desired.Magnitude
	local accel = Movement.Acceleration * control * dt
	local brake = Locomotion.braking(speed) * control * dt

	local newVelocity: Vector3
	if speed <= Movement.PivotSpeed then
		-- Standing or nearly so: the feet push straight toward the request (starts, and the push-off of a reversal).
		local delta = desired - velocity
		local rate = if desiredSpeed > speed then accel else brake
		newVelocity = if delta.Magnitude <= rate then desired else velocity + delta.Unit * rate
	elseif desiredSpeed < 1e-3 then
		-- Released: brake straight along the travel line.
		newVelocity = velocity / speed * math.max(0, speed - brake)
	else
		local heading = velocity / speed
		local goal = desired / desiredSpeed
		local cross = heading.Z * goal.X - heading.X * goal.Z
		local angle = math.atan2(cross, math.clamp(heading:Dot(goal), -1, 1))
		local absAngle = math.abs(angle)
		if absAngle >= Movement.ReverseAngle then
			-- Full reversal: brake through zero, then the pivot above pushes off in the new direction.
			newVelocity = heading * math.max(0, speed - brake)
		else
			-- Steer: rotate the heading at the lateral acceleration the feet can make at this speed.
			local rate = Locomotion.steering(speed) * control / speed
			local turn = math.min(absAngle, rate * dt)
			local step = if angle >= 0 then turn else -turn
			local c, s = math.cos(step), math.sin(step)
			local rotated = Vector3.new(heading.X * c + heading.Z * s, 0, -heading.X * s + heading.Z * c)
			-- A sharp cut asks for less speed while the heading comes round: full speed within KeepAngle, falling to
			-- TurnSpeedKeep of it at ReverseAngle.
			local sharp = math.clamp((absAngle - Movement.KeepAngle) / (Movement.ReverseAngle - Movement.KeepAngle), 0, 1)
			local targetSpeed = desiredSpeed * (1 - (1 - Movement.TurnSpeedKeep) * sharp)
			newVelocity = rotated.Unit * approach(speed, targetSpeed, accel, brake)
		end
	end
	newVelocity = Locomotion.planar(newVelocity)
	return { velocity = newVelocity, requested = (newVelocity - velocity) / dt }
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
