--!strict
-- The torso as a physical body: an inverted pendulum on the hips (planar tilt vector, angular velocity).
-- Pure Vector3 math, so the Controller and the offline specs run exactly the same physics.
--
--   tilt, rate   torso tilt from vertical as a planar vector (direction = the way it leans, length = radians) and
--                its rate of change (rad/s). Centre of mass = hips + CenterHeight * sin(tilt) toward the lean.
--   gravity      tips it over: tilt'' = Gravity * sin(tilt)
--   drive        a compliant upright spring-damper, limited to what the support allows: it can only move the
--                centre of pressure within the planted feet's footprints ("room", studs along the lean), so the
--                restoring torque saturates at Gravity * room / CenterHeight
--   push         everything else, as angular acceleration (unheld braking/turning demand, unsupported tipping)
--
-- The capture point (where a foot must land to arrest the motion) is CenterHeight * (tilt + rate / omega0).

local Tuning = require(script.Parent.Tuning)

local Body = Tuning.Body

local TorsoBody = {}

local ZERO = Vector3.new(0, 0, 0)

function TorsoBody.omega(): number
	return math.sqrt(Body.Gravity)
end

-- Largest restoring angular acceleration the drive can deliver with `room` studs of support.
function TorsoBody.authority(room: number): number
	return Body.Gravity * math.clamp(room, 0, Body.RoomMax) / Body.CenterHeight
end

-- Advance one step. Returns the new tilt and rate.
function TorsoBody.step(tilt: Vector3, rate: Vector3, room: number, push: Vector3, dt: number): (Vector3, Vector3)
	local angle = tilt.Magnitude
	local gravity = ZERO
	if angle > 1e-7 then
		gravity = tilt * (Body.Gravity * math.sin(angle) / angle)
	end
	local command = -(tilt * Body.DriveKp + rate * Body.DriveKd)
	local limit = TorsoBody.authority(room)
	if command.Magnitude > limit then
		command = if limit > 1e-9 then command.Unit * limit else ZERO
	end
	local acceleration = gravity + command + push - rate * Body.Damping
	local newRate = rate + acceleration * dt
	local newTilt = tilt + newRate * dt
	if newTilt.Magnitude > Body.MaxTilt then
		newTilt = newTilt.Unit * Body.MaxTilt
		if newRate:Dot(newTilt) > 0 then
			newRate -= newTilt.Unit * newRate:Dot(newTilt.Unit)
		end
	end
	return newTilt, newRate
end

-- Where the body will be after `duration` with the support and push held as they are.
function TorsoBody.forecast(tilt: Vector3, rate: Vector3, room: number, push: Vector3, duration: number): (Vector3, Vector3)
	local steps = math.max(1, math.ceil(duration / Body.ArrestStep))
	local dt = duration / steps
	for _ = 1, steps do
		tilt, rate = TorsoBody.step(tilt, rate, room, push, dt)
	end
	return tilt, rate
end

-- Capture point relative to the hips (studs, planar).
function TorsoBody.capture(tilt: Vector3, rate: Vector3): Vector3
	local angle = tilt.Magnitude
	local offset = tilt
	if angle > 1e-7 then
		offset = tilt * (math.sin(angle) / angle)
	end
	return (offset + rate / TorsoBody.omega()) * Body.CenterHeight
end

-- Does the current support arrest the tipping on its own? Simulates the horizon; true when the torso comes back
-- upright and still without passing the point of no return. Also returns the peak tilt.
function TorsoBody.arrests(tilt: Vector3, rate: Vector3, room: number, push: Vector3): (boolean, number)
	local peak = tilt.Magnitude
	local dt = Body.ArrestStep
	for _ = 1, math.ceil(Body.ArrestHorizon / dt) do
		tilt, rate = TorsoBody.step(tilt, rate, room, push, dt)
		peak = math.max(peak, tilt.Magnitude)
		if peak >= Body.PointOfNoReturn then
			return false, peak
		end
	end
	return tilt.Magnitude < Tuning.Balance.StumbleExit * 1.5 and rate.Magnitude < Tuning.Balance.StumbleExitRate * 1.5, peak
end

-- COM position and velocity (relative to the hips), and the angular velocity vector, for the physics handoff.
function TorsoBody.centerOffset(tilt: Vector3): Vector3
	local angle = tilt.Magnitude
	if angle < 1e-7 then
		return ZERO
	end
	return tilt * (math.sin(angle) / angle) * Body.CenterHeight
end

function TorsoBody.centerVelocity(tilt: Vector3, rate: Vector3): Vector3
	local angle = tilt.Magnitude
	if angle < 1e-7 then
		return rate * Body.CenterHeight
	end
	-- d/dt of h sin(theta) along the lean, plus the sideways swing of the lean direction
	local direction = tilt / angle
	local along = rate:Dot(direction)
	local sideways = rate - direction * along
	return direction * (Body.CenterHeight * math.cos(angle) * along) + sideways * (Body.CenterHeight * math.sin(angle) / angle)
end

return TorsoBody
