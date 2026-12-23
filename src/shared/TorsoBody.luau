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

-- Support the drive can use, relative to the hips (planar): a convex polygon of footprint corners, or nil when
-- nothing is planted in reach. The drive moves the centre of pressure, and so its restoring torque, only inside it.
export type Support = { Vector3 }?

local function cross(o: Vector3, a: Vector3, b: Vector3): number
	return (a.X - o.X) * (b.Z - o.Z) - (a.Z - o.Z) * (b.X - o.X)
end

-- Convex hull (counter-clockwise in X/Z) of planar points.
function TorsoBody.hull(points: { Vector3 }): { Vector3 }
	local sorted = table.clone(points)
	table.sort(sorted, function(a, b)
		return if a.X == b.X then a.Z < b.Z else a.X < b.X
	end)
	if #sorted < 3 then
		return sorted
	end
	local lower: { Vector3 } = {}
	for _, p in sorted do
		while #lower >= 2 and cross(lower[#lower - 1], lower[#lower], p) <= 0 do
			table.remove(lower)
		end
		table.insert(lower, p)
	end
	local upper: { Vector3 } = {}
	for i = #sorted, 1, -1 do
		local p = sorted[i]
		while #upper >= 2 and cross(upper[#upper - 1], upper[#upper], p) <= 0 do
			table.remove(upper)
		end
		table.insert(upper, p)
	end
	table.remove(lower)
	table.remove(upper)
	for _, p in upper do
		table.insert(lower, p)
	end
	return lower
end

local function closestOnSegment(p: Vector3, a: Vector3, b: Vector3): Vector3
	local ab = b - a
	local lengthSquared = ab:Dot(ab)
	if lengthSquared < 1e-12 then
		return a
	end
	return a + ab * math.clamp((p - a):Dot(ab) / lengthSquared, 0, 1)
end

-- Closest point of a convex hull (from TorsoBody.hull) to p; p itself when inside.
function TorsoBody.project(hull: { Vector3 }, p: Vector3): Vector3
	local n = #hull
	if n == 0 then
		return p
	elseif n == 1 then
		return hull[1]
	end
	local inside = n >= 3
	if inside then
		for i = 1, n do
			if cross(hull[i], hull[i % n + 1], p) < 0 then
				inside = false
				break
			end
		end
	end
	if inside then
		return p
	end
	local best = hull[1]
	local bestDistance = math.huge
	for i = 1, n do
		local q = closestOnSegment(p, hull[i], hull[i % n + 1])
		local d = (q - p).Magnitude
		if d < bestDistance then
			best, bestDistance = q, d
		end
	end
	return best
end

-- How far p lies outside the hull (0 inside).
function TorsoBody.outside(hull: { Vector3 }, p: Vector3): number
	if #hull == 0 then
		return math.huge
	end
	return (TorsoBody.project(hull, p) - p).Magnitude
end

-- One step with the centre of pressure chosen by the drive and limited by `limitPressure` (desired -> available,
-- nil when nothing supports the body).
local function advance(
	tilt: Vector3,
	rate: Vector3,
	limitPressure: (Vector3, Vector3) -> (Vector3?, number),
	push: Vector3,
	dt: number
): (Vector3, Vector3)
	local angle = tilt.Magnitude
	local gravity = ZERO
	if angle > 1e-7 then
		gravity = tilt * (Body.Gravity * math.sin(angle) / angle)
	end
	-- The drive wants this centre of pressure (relative to the hips); the support decides how much of it it gets.
	-- A centre of pressure at p tips the torso away from p: with every foot off to one side of the hips, even an
	-- upright torso falls toward the other side.
	local wanted = (tilt * Body.DriveKp + rate * Body.DriveKd) * (Body.CenterHeight / Body.Gravity)
	local pressure, hipAuthority = limitPressure(wanted, TorsoBody.centerOffset(tilt))
	local command = if pressure then -pressure * (Body.Gravity / Body.CenterHeight) else ZERO
	-- Hip strategy: what the centre of pressure could not deliver, the hips may add as torque against a loaded leg,
	-- up to hipAuthority (rad/s^2).
	if pressure and hipAuthority > 0 then
		local residual = (pressure - wanted) * (Body.Gravity / Body.CenterHeight)
		if residual.Magnitude > hipAuthority then
			residual = residual.Unit * hipAuthority
		end
		command += residual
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

local function diskLimit(room: number): (Vector3, Vector3) -> (Vector3?, number)
	local radius = math.clamp(room, 0, Body.RoomMax)
	return function(wanted: Vector3, _center: Vector3): (Vector3?, number)
		if radius <= 1e-9 then
			return nil, 0
		end
		return if wanted.Magnitude > radius then wanted.Unit * radius else wanted, 0
	end
end

-- The hips can only lean on a leg that is under the body: full hip authority with the centre of mass over the
-- support, fading to none HipOutTolerance studs outside it.
function TorsoBody.hipAuthority(support: Support, center: Vector3): number
	if support == nil or #support == 0 then
		return 0
	end
	local outside = TorsoBody.outside(support, center)
	return Body.HipAuthority * math.clamp(1 - outside / Body.HipOutTolerance, 0, 1)
end

local function hullLimit(support: Support): (Vector3, Vector3) -> (Vector3?, number)
	return function(wanted: Vector3, center: Vector3): (Vector3?, number)
		if support == nil or #support == 0 then
			return nil, 0
		end
		return TorsoBody.project(support, wanted), TorsoBody.hipAuthority(support, center)
	end
end

-- Advance one step with `room` studs of support in every direction around the hips. Returns the new tilt and rate.
function TorsoBody.step(tilt: Vector3, rate: Vector3, room: number, push: Vector3, dt: number): (Vector3, Vector3)
	return advance(tilt, rate, diskLimit(room), push, dt)
end

-- Advance one step with the support polygon (relative to the hips) the planted feet actually give.
function TorsoBody.stepSupported(tilt: Vector3, rate: Vector3, support: Support, push: Vector3, dt: number): (Vector3, Vector3)
	return advance(tilt, rate, hullLimit(support), push, dt)
end

-- Does a support that changes over time arrest the tipping? `supportAt(t)` gives the hull (relative to the hips)
-- at t seconds from now. True when the torso comes back upright and still without passing the point of no return.
function TorsoBody.arrestsWith(tilt: Vector3, rate: Vector3, supportAt: (number) -> Support, push: Vector3): (boolean, number)
	local peak = tilt.Magnitude
	local dt = Body.ArrestStep
	for i = 1, math.ceil(Body.ArrestHorizon / dt) do
		tilt, rate = advance(tilt, rate, hullLimit(supportAt((i - 1) * dt)), push, dt)
		peak = math.max(peak, tilt.Magnitude)
		if peak >= Body.PointOfNoReturn then
			return false, peak
		end
	end
	return tilt.Magnitude < Tuning.Balance.StumbleExit * 1.5 and rate.Magnitude < Tuning.Balance.StumbleExitRate * 1.5, peak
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

-- The same forecast with a support that changes over time (`supportAt(t)`, relative to the hips).
function TorsoBody.forecastWith(
	tilt: Vector3,
	rate: Vector3,
	supportAt: (number) -> Support,
	push: Vector3,
	duration: number
): (Vector3, Vector3)
	local steps = math.max(1, math.ceil(duration / Body.ArrestStep))
	local dt = duration / steps
	for i = 1, steps do
		tilt, rate = advance(tilt, rate, hullLimit(supportAt((i - 1) * dt)), push, dt)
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
