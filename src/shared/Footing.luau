--!strict
-- Procedural foot contacts. Pure: World queries and Vector3 only.
--
-- Each foot is Planted (anchored where it landed), Stepping (a normal gait swing) or Recovering (a catch step
-- during a stumble). Landings are chosen from projected body motion and validated against the World: there
-- must be flat ground under the whole foot, within step-up/step-down range and within reach of the hip at
-- landing time. The swing arc is planned at lift-off from the terrain profile under the path, but a foot can
-- only lift so far in a short swing; a sprinting foot that cannot clear an edge, or that is retargeted late,
-- can be caught on the face of an obstacle. Controller turns a caught foot into a trip or a scuff.

local Tuning = require(script.Parent.Tuning)
local World = require(script.Parent.World)
local Legs = require(script.Parent.Legs)

local Footing = {}

local Foot = Tuning.Footing

export type FootState = "Planted" | "Stepping" | "Recovering"

export type Foot = {
	side: string, -- "Left" | "Right"
	sideSign: number, -- -1 left, +1 right, along the facing's right vector
	state: FootState,
	position: Vector3, -- sole position (Y is the surface it stands on, or the arc height in flight)
	start: Vector3,
	target: Vector3,
	elapsed: number,
	duration: number,
	arc: number,
	underClear: boolean, -- planned arc could not clear the profile under the path
	facing: Vector3, -- planar unit direction the foot points now: fixed while planted, turning during a swing
	startFacing: Vector3,
	targetFacing: Vector3,
}

export type SwingEvent = {
	kind: string, -- "landed" | "caught"
	foot: Foot,
	recovery: boolean,
	position: Vector3,
	box: World.Box?,
	normal: Vector3?,
}

local UP = Vector3.new(0, 1, 0)

function Footing.right(facing: Vector3): Vector3
	return Vector3.new(-facing.Z, 0, facing.X)
end

-- Planar hip anchor for a foot (Y = 0): the shared stance frame (Legs.hipAnchor).
function Footing.hipAnchor(center: Vector3, facing: Vector3, sideSign: number): Vector3
	return Legs.hipAnchor(center, facing, sideSign)
end

function Footing.newFoot(side: string, sideSign: number, position: Vector3, facing: Vector3?): Foot
	local pointing = facing or Vector3.new(0, 0, -1)
	return {
		side = side,
		sideSign = sideSign,
		state = "Planted",
		position = position,
		start = position,
		target = position,
		elapsed = 0,
		duration = 0,
		arc = 0,
		underClear = false,
		facing = pointing,
		startFacing = pointing,
		targetFacing = pointing,
	}
end

function Footing.stepTime(speed: number): number
	local a = math.clamp((speed - Tuning.Movement.WalkSpeed) / (Tuning.Movement.SprintSpeed - Tuning.Movement.WalkSpeed), 0, 1)
	return Foot.StepTimeWalk + (Foot.StepTimeSprint - Foot.StepTimeWalk) * a
end

local function planarDistance(a: Vector3, b: Vector3): number
	local dx, dz = a.X - b.X, a.Z - b.Z
	return math.sqrt(dx * dx + dz * dz)
end
Footing.planarDistance = planarDistance

-- Flat ground under the whole footprint at (x, z)? Returns the surface height and its box.
local function probeFootprint(world: World.World, x: number, z: number, along: Vector3, fromY: number): (number?, World.Box?)
	local y, box = world:groundAt(x, z, fromY)
	if y == nil then
		return nil, nil
	end
	local reach = along * Foot.FootprintHalfLength
	for _, offset in { reach, -reach } do
		local probeY = world:groundAt(x + offset.X, z + offset.Z, fromY)
		if probeY == nil or math.abs(probeY - y) > Foot.FlatTolerance then
			return nil, nil
		end
	end
	return y, box
end

export type LandingQuery = {
	desired: Vector3, -- planar desired landing (Y ignored)
	hip: Vector3, -- planar hip position at landing time
	supportY: number, -- current support height
	reach: number,
	along: Vector3, -- planar unit direction the foot points (footprint probes)
	pullBack: Vector3, -- planar unit direction used to search shorter/longer candidates
	preferHigher: boolean?, -- walking: a valid landing on a higher surface nearby wins (step up onto it)
	shorten: boolean?, -- ordinary steps: when nothing near `desired` is valid, try shorter steps back toward the hip
}

-- Choose a valid landing near query.desired. Returns the landing or nil with a reason.
function Footing.findLanding(world: World.World, query: LandingQuery): (Vector3?, string?)
	local offsets = { 0, -0.4, -0.8, 0.4, -1.2, 0.8 }
	local reason = "no ground"
	local first: Vector3? = nil
	for index, offset in offsets do
		if index == #offsets and not query.preferHigher then
			break
		end
		local candidate = Vector3.new(query.desired.X, 0, query.desired.Z) + query.pullBack * offset
		local fromHip = candidate - query.hip
		local distance = planarDistance(candidate, query.hip)
		if distance > query.reach then
			candidate = query.hip + Vector3.new(fromHip.X, 0, fromHip.Z).Unit * query.reach
		end
		local y = probeFootprint(world, candidate.X, candidate.Z, query.along, query.supportY + Foot.StepUpMax)
		if y == nil then
			reason = "no flat ground under the foot"
		elseif y < query.supportY - Foot.StepDownMax then
			reason = "drop too deep"
		elseif not Legs.canReach(query.supportY, query.hip, Vector3.new(candidate.X, y, candidate.Z)) then
			-- The same rule that decides whether a planted foot is a contact: never land where the leg cannot reach.
			reason = "beyond the leg's reach"
		else
			local landing = Vector3.new(candidate.X, y, candidate.Z)
			if not query.preferHigher then
				return landing, nil
			end
			if y > query.supportY + Foot.FlatTolerance then
				return landing, nil
			end
			first = first or landing
		end
	end
	if first then
		return first, nil
	end
	if query.shorten then
		-- A shorter step: the same direction from the hip, pulled in toward it.
		for _, share in { 0.7, 0.45, 0.2 } do
			local candidate = query.hip + (Vector3.new(query.desired.X, 0, query.desired.Z) - query.hip) * share
			local y = probeFootprint(world, candidate.X, candidate.Z, query.along, query.supportY + Foot.StepUpMax)
			if
				y ~= nil
				and y >= query.supportY - Foot.StepDownMax
				and Legs.canReach(query.supportY, query.hip, Vector3.new(candidate.X, y, candidate.Z))
			then
				return Vector3.new(candidate.X, y, candidate.Z), nil
			end
		end
	end
	return nil, reason
end

local function smooth(u: number): number
	return u * u * (3 - 2 * u)
end

-- Planar facing blended between two unit directions (the foot yaws while it swings, and not while planted).
function Footing.blendFacing(a: Vector3, b: Vector3, t: number): Vector3
	local mixed = a:Lerp(b, t)
	if mixed.Magnitude < 1e-3 then
		return b
	end
	return mixed.Unit
end

-- Angle in radians between two planar facings.
function Footing.facingError(a: Vector3, b: Vector3): number
	return math.acos(math.clamp(a:Dot(b), -1, 1))
end

-- Sole position along a swing at normalised time u.
function Footing.swingPoint(start: Vector3, target: Vector3, arc: number, u: number): Vector3
	local s = smooth(u)
	local x = start.X + (target.X - start.X) * s
	local z = start.Z + (target.Z - start.Z) * s
	local y = start.Y + (target.Y - start.Y) * u + arc * 4 * u * (1 - u)
	return Vector3.new(x, y, z)
end

-- Arc the swing needs to clear the terrain under the path (never less than the base arc), and whether the terrain
-- actually asks for more than the base arc (something in the way).
function Footing.requiredArc(world: World.World, start: Vector3, target: Vector3): (number, boolean)
	local required = Foot.BaseArc
	local ceiling = math.max(start.Y, target.Y) + Foot.StepUpMax + 1
	for i = 1, 9 do
		local u = i / 10
		local p = Footing.swingPoint(start, target, 0, u)
		local groundY = world:groundAt(p.X, p.Z, ceiling)
		if groundY then
			local need = (groundY + Foot.Clearance - p.Y) / (4 * u * (1 - u))
			if need > required then
				required = need
			end
		end
	end
	return required, required > Foot.BaseArc + 1e-6
end

-- Arc needed to clear the terrain under the path, capped by what the foot can lift in `duration`.
function Footing.planArc(world: World.World, start: Vector3, target: Vector3, duration: number): (number, boolean)
	local required = Footing.requiredArc(world, start, target)
	local maxLift = Foot.LiftRate * duration
	return math.min(required, maxLift), required > maxLift + 1e-6
end

function Footing.startSwing(world: World.World, foot: Foot, target: Vector3, duration: number, recovery: boolean, targetFacing: Vector3?)
	foot.startFacing = foot.facing
	foot.targetFacing = targetFacing or foot.facing
	foot.state = if recovery then "Recovering" else "Stepping"
	foot.start = foot.position
	foot.target = target
	foot.elapsed = 0
	foot.duration = duration
	foot.arc, foot.underClear = Footing.planArc(world, foot.start, target, duration)
end

-- Re-aim a swing that is already in flight: the foot carries on from where it is now and lands at `target` after
-- `remaining` more seconds (no jump: the swing is re-based on the foot's current position). Used by catch steps
-- to keep chasing a fall.
function Footing.retarget(world: World.World, foot: Foot, target: Vector3, remaining: number, targetFacing: Vector3?)
	foot.state = "Recovering"
	foot.start = foot.position
	foot.startFacing = foot.facing
	foot.target = target
	foot.targetFacing = targetFacing or foot.targetFacing
	foot.elapsed = 0
	foot.duration = math.max(remaining, 0.02)
	foot.arc, foot.underClear = Footing.planArc(world, foot.start, target, foot.duration)
end

-- Move the landing of an ordinary swing in flight without disturbing it: the swing keeps its timing and its arc,
-- and the foot stays exactly where it is this tick (the start is re-solved so the path passes through the foot's
-- current position at the current progress). Returns false, changing nothing, once the swing is too far along to
-- bend (progress past `limit`).
function Footing.redirect(foot: Foot, target: Vector3, targetFacing: Vector3, limit: number): boolean
	if foot.state == "Planted" or foot.duration <= 0 then
		return false
	end
	local u = math.clamp(foot.elapsed / foot.duration, 0, 1)
	if u >= limit then
		return false
	end
	local s = smooth(u)
	local here = foot.position
	local startX = (here.X - target.X * s) / (1 - s)
	local startZ = (here.Z - target.Z * s) / (1 - s)
	local startY = (here.Y - target.Y * u - foot.arc * 4 * u * (1 - u)) / (1 - u)
	foot.start = Vector3.new(startX, startY, startZ)
	foot.target = target
	foot.targetFacing = targetFacing
	return true
end

-- After a redirect onto a different height: plan the arc again for the rest of the path, from where the foot is, with
-- the time left, then re-solve the start so the foot stays where it is.
function Footing.replanArc(world: World.World, foot: Foot)
	local remaining = math.max(foot.duration - foot.elapsed, 0.02)
	local u = math.clamp(foot.elapsed / foot.duration, 0, 0.999)
	foot.arc, foot.underClear = Footing.planArc(world, foot.position, foot.target, remaining)
	local here = foot.position
	local startY = (here.Y - foot.target.Y * u - foot.arc * 4 * u * (1 - u)) / (1 - u)
	foot.start = Vector3.new(foot.start.X, startY, foot.start.Z)
end

-- Advance a swinging foot by dt. Returns an event when it lands or is caught on a face.
function Footing.advance(world: World.World, foot: Foot, dt: number): SwingEvent?
	if foot.state == "Planted" then
		return nil
	end
	local recovery = foot.state == "Recovering"
	foot.elapsed += dt
	local u = math.clamp(foot.elapsed / foot.duration, 0, 1)
	local previous = foot.position
	local nextPosition = Footing.swingPoint(foot.start, foot.target, foot.arc, u)
	foot.facing = Footing.blendFacing(foot.startFacing, foot.targetFacing, smooth(u))

	local hit = world:sweep(previous, nextPosition, Foot.FootRadius)
	if hit then
		local box = hit.box
		local isSide = math.abs(hit.normal.Y) < 0.5 and hit.position.Y < box.max.Y - 0.02
		local landsHigh = hit.normal.Y > 0.5 and box.max.Y > foot.target.Y + 0.05
		if isSide then
			-- The swing foot struck a face below the top edge: it stops there and takes weight in front of the face.
			local groundY = world:groundAt(hit.position.X, hit.position.Z, hit.position.Y) or foot.target.Y
			foot.position = Vector3.new(hit.position.X, groundY, hit.position.Z)
			foot.state = "Planted"
			return {
				kind = "caught",
				foot = foot,
				recovery = recovery,
				position = foot.position,
				box = box,
				normal = hit.normal,
			}
		elseif landsHigh then
			-- Came down on a higher surface than planned (the crate top): land on it early.
			foot.position = Vector3.new(hit.position.X, box.max.Y, hit.position.Z)
			foot.facing = foot.targetFacing
			foot.state = "Planted"
			return { kind = "landed", foot = foot, recovery = recovery, position = foot.position, box = box, normal = UP }
		end
	end

	foot.position = nextPosition
	if u >= 1 then
		foot.position = foot.target
		foot.facing = foot.targetFacing
		foot.state = "Planted"
		return { kind = "landed", foot = foot, recovery = recovery, position = foot.position }
	end
	return nil
end

return Footing
