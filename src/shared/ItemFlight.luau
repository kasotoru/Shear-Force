--!strict
-- Thrown-item flight for the Pass 2 pickups: one launch calculation and one collision-and-settling pipeline for
-- every item. Pure Luau plus Vector3 against the same World the movement uses (floor, crate, walls), stepped by the
-- client's fixed step through Pickups, which owns the item states.
--
-- An item flies as its collision extent, not its render geometry: a capsule along its local Y (spheres sampled along
-- the axis; one sphere when CollisionHalfLength is 0) of CollisionRadius. Each tick every sample sphere is swept
-- from where it was to where it goes (translation and rotation), the earliest hit stops the item at the contact and
-- bounces it (Restitution; Friction keeps that share of the sliding speed; SpinKeep of the spin), and any remaining
-- overlap is pushed out. On the ground it slides to a stop (GroundDrag), a long item lays itself flat, and once it is
-- slow for SettleTime it settles: it rests on the ground under it at its RestHeight and becomes pickable again.
--
-- Charge (Phase 3): holding the throw key past Throw.TapTime charges it; `power` maps the charge to the launch speed
-- and loft. The trajectory preview is `predict`: the same `start` and `step` on a scratch body, so the arc is the
-- thrown item's own path, ending at its first contact.

local Tuning = require(script.Parent.Tuning)
local World = require(script.Parent.World)
local Strike = require(script.Parent.Strike)

local Settings = Tuning.Pickups
local UP = Vector3.new(0, 1, 0)

export type Def = typeof(Settings.Items[1])

-- The moving part of an item: Pickups.Item carries these fields.
export type Body = {
	position: Vector3,
	right: Vector3, -- local X in the world
	up: Vector3, -- local Y in the world
	velocity: Vector3,
	spin: Vector3, -- angular velocity, rad/s
	flightTime: number,
	slowTime: number, -- seconds spent slow on the ground (settling)
	grounded: boolean, -- touching an upward-facing surface this tick
	impacts: number,
	lastImpact: string, -- "<box> at <speed>" of the latest hit, for the debug display and the specs
}

export type Aim = { origin: Vector3, direction: Vector3 }

export type Launch = {
	position: Vector3,
	right: Vector3,
	up: Vector3,
	velocity: Vector3,
	spin: Vector3,
	aimPoint: Vector3, -- the crosshair's point: the centre ray's first World hit, or the open-sky point
	aimHit: boolean, -- false: the aim ray found nothing and the open-sky point was used
	through: Vector3, -- the point the pivot passes through: off the crosshair's surface point by the collision radius
	-- (so the item's surface meets it) when in reach, else the farthest reachable point on the crosshair ray
}

export type StepResult = "Flying" | "Settled" | "Lost"

-- Pass 4 Task 2 Phase 4 (duel only): extra solid boxes (the fighters' body boxes) an item also collides with in a step. The
-- earliest contact along the step wins, against the World's too; a fighter contact bounces the item exactly like a World
-- one. `struck` (owned by the caller, one table per flight) holds the slots the flight has already struck: they are
-- skipped, and a fighter struck in this step is added. Callers that pass no extras (solo practice) get the old results.
export type Collider = { slot: number, box: Strike.Box }
export type Extras = {
	colliders: { Collider },
	struck: { [number]: boolean },
	-- A fighter was struck: slot, the box, the surface point, the speed into the surface (called once per fighter).
	onFighter: (slot: number, box: Strike.Box, point: Vector3, speed: number) -> (),
	-- A real World impact (speed at least Throw.RestingImpactSpeed): box name, surface point, speed.
	onWorld: (name: string, point: Vector3, speed: number) -> (),
}

local ItemFlight = {}

local function planar(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

-- Rotate v about the unit axis k by angle (Rodrigues).
local function rotate(v: Vector3, k: Vector3, angle: number): Vector3
	local c, s = math.cos(angle), math.sin(angle)
	return v * c + k:Cross(v) * s + k * (k:Dot(v) * (1 - c))
end

-- Keep the axes a unit, orthogonal pair (up wins).
local function orthonormal(right: Vector3, up: Vector3): (Vector3, Vector3)
	local u = up.Unit
	local r = right - u * right:Dot(u)
	if r.Magnitude < 1e-6 then
		r = UP:Cross(u)
		if r.Magnitude < 1e-6 then
			r = Vector3.new(1, 0, 0)
		end
	end
	return r.Unit, u
end

-- Offsets along the item's axis at which collision spheres are sampled.
function ItemFlight.samples(def: Def): { number }
	local half = def.CollisionHalfLength
	if half <= 0 then
		return { 0 }
	end
	return { -half, -half * 0.5, 0, half * 0.5, half }
end

-- Where the camera's centre is aiming, as seen from `from` (the hand): the first World hit along the centre ray,
-- starting level with the hand so nothing between the camera and the robot counts, or the open-sky point
-- Throw.AimDistance along the ray when it hits nothing. Also returns the hit surface's normal.
function ItemFlight.aimPoint(world: World.World, aim: Aim, from: Vector3): (Vector3, boolean, Vector3?)
	local direction = if aim.direction.Magnitude > 1e-9 then aim.direction.Unit else Vector3.new(0, 0, -1)
	local along = math.max(0, (from - aim.origin):Dot(direction))
	local start = aim.origin + direction * along
	local finish = start + direction * Settings.Throw.AimDistance
	local hit = world:sweep(start, finish, 0)
	if hit ~= nil then
		return hit.position, true, hit.normal
	end
	return finish, false, nil
end

-- Charge, 0..1, after the power key has been held `heldTime` seconds: 0 through TapTime (a quick toss), then rising
-- evenly to 1 over the item's ChargeTime, and clamped there (the cap).
function ItemFlight.chargeOf(def: Def, heldTime: number): number
	local charging = heldTime - Settings.Throw.TapTime
	if charging <= 0 then
		return 0
	end
	return math.clamp(charging / math.max(def.ChargeTime, 1e-3), 0, 1)
end

-- Launch speed at a charge (clamped to 0..1), and the power fraction (0 at a quick toss, 1 at the cap).
function ItemFlight.power(def: Def, charge: number): (number, number)
	local fraction = math.clamp(charge, 0, 1) ^ def.ChargeCurve
	return def.TossSpeed + (def.MaxSpeed - def.TossSpeed) * fraction, fraction
end

-- The gravity (studs/s^2) a flying item falls under: its own Gravity (a heavier item arcs more, a flatter one less),
-- or the shared Throw.Gravity. The launch aim, the flight step and the preview all read it here, so they agree.
function ItemFlight.gravity(def: Def): number
	return def.Gravity or Settings.Throw.Gravity
end

-- Time for a throw at `speed` (plus the constant inherited velocity `inherit`) to pass through `point`, on the fixed
-- step's own path (the flight adds gravity to the velocity before moving, so after time t it has fallen
-- g*t*(t+dt)/2, not g*t^2/2). The earliest time is the low, direct arc. nil when the point is out of reach.
local function interceptTime(def: Def, from: Vector3, point: Vector3, inherit: Vector3, speed: number): number?
	local g, dt = ItemFlight.gravity(def), 1 / Tuning.Simulation.StepRate
	-- Plain numbers: this runs a few thousand times a frame while a throw is set.
	local dx, dy, dz = point.X - from.X, point.Y - from.Y, point.Z - from.Z
	local ux, uz = inherit.X, inherit.Z
	local function excess(t: number): number
		local nx, ny, nz = dx - ux * t, dy + 0.5 * g * t * (t + dt), dz - uz * t
		return math.sqrt(nx * nx + ny * ny + nz * nz) - speed * t
	end
	local scanStep, maxTime = 0.02, math.min(4, Settings.Throw.MaxFlightTime)
	local previous = 1e-4
	if excess(previous) <= 0 then
		return previous
	end
	local t = scanStep
	while t <= maxTime do
		if excess(t) <= 0 then
			local lo, hi = previous, t
			for _ = 1, 40 do
				local mid = (lo + hi) * 0.5
				if excess(mid) <= 0 then
					hi = mid
				else
					lo = mid
				end
			end
			return hi
		end
		previous = t
		t += scanStep
	end
	return nil
end

-- The one launch calculation, for the throw and its preview. The path passes through the crosshair: the camera
-- centre ray's point (aimPoint) when the throw can reach it at this charge's speed, otherwise the farthest point
-- along that ray it can reach, so on screen the arc always crosses the crosshair. The speed is the charge's (0: the
-- quick toss), plus a share of the robot's planar velocity, which the aim allows for; the item spins end over end
-- about the horizontal axis across the throw.
function ItemFlight.launch(
	world: World.World,
	def: Def,
	from: Vector3,
	right: Vector3,
	up: Vector3,
	aim: Aim,
	bodyVelocity: Vector3,
	charge: number
): Launch
	local speed = ItemFlight.power(def, charge)
	local inherit = planar(bodyVelocity) * Settings.Throw.InheritVelocity
	local ray = if aim.direction.Magnitude > 1e-9 then aim.direction.Unit else Vector3.new(0, 0, -1)
	local aimPoint, aimHit, aimNormal = ItemFlight.aimPoint(world, aim, from)
	local rayStart = aim.origin + ray * math.max(0, (from - aim.origin):Dot(ray))
	local length = (aimPoint - rayStart).Magnitude

	-- In reach, the item's surface meets the crosshair's point: its centre aims one collision radius off the surface.
	-- (Hugging a surface that point can fall behind the hand: then the crosshair's point itself, and if even that is
	-- behind the hand, straight along the ray.)
	local through = if aimNormal ~= nil then aimPoint + aimNormal * def.CollisionRadius else aimPoint
	if (through - from):Dot(ray) <= 0.05 then
		through = aimPoint
	end
	local ahead = (through - from):Dot(ray) > 0.05
	local time = if ahead then interceptTime(def, from, through, inherit, speed) else nil
	if time == nil and ahead then
		-- Out of reach: the farthest reachable point along the ray (reach along a ray from near the hand is one span).
		local lo = math.min(Settings.Throw.MinThrough, length)
		local loTime = interceptTime(def, from, rayStart + ray * lo, inherit, speed)
		if loTime ~= nil then
			local hi = length
			for _ = 1, 16 do
				local mid = (lo + hi) * 0.5
				local midTime = interceptTime(def, from, rayStart + ray * mid, inherit, speed)
				if midTime ~= nil then
					lo, loTime = mid, midTime
				else
					hi = mid
				end
			end
			through = rayStart + ray * lo
			time = loTime
		end
	end

	local direction: Vector3
	if time ~= nil then
		local t = time :: number
		local g, dt = ItemFlight.gravity(def), 1 / Tuning.Simulation.StepRate
		local need = (through - from - inherit * t + Vector3.new(0, 0.5 * g * t * (t + dt), 0)) / t
		direction = if need.Magnitude > 1e-6 then need.Unit else ray
	else
		-- Nothing on the ray is reachable (a very weak throw), or the crosshair is behind the hand (hugging a wall):
		-- straight along the ray.
		direction = ray
		through = if ahead then rayStart + ray * math.min(Settings.Throw.MinThrough, length) else aimPoint
	end
	local across = UP:Cross(planar(direction))
	if across.Magnitude < 1e-3 then
		across = right
	end
	return {
		position = from,
		right = right,
		up = up,
		velocity = direction * speed + inherit,
		spin = across.Unit * def.Spin,
		aimPoint = aimPoint,
		aimHit = aimHit,
		through = through,
	}
end

-- A dropped item (the robot fell): it leaves the hand where it is held with the robot's velocity, nothing added, a
-- slow tumble about the horizontal axis across that motion. No aim, so aimPoint is the release point.
function ItemFlight.dropLaunch(_def: Def, from: Vector3, right: Vector3, up: Vector3, bodyVelocity: Vector3): Launch
	local across = UP:Cross(planar(bodyVelocity))
	if across.Magnitude < 1e-3 then
		across = right
	end
	return {
		position = from,
		right = right,
		up = up,
		velocity = bodyVelocity,
		spin = across.Unit * Settings.Throw.DropSpin,
		aimPoint = from,
		aimHit = false,
		through = from,
	}
end

-- Put a body into flight from a launch.
function ItemFlight.start(body: Body, launch: Launch)
	body.position = launch.position
	body.right, body.up = orthonormal(launch.right, launch.up)
	body.velocity = launch.velocity
	body.spin = launch.spin
	body.flightTime = 0
	body.slowTime = 0
	body.grounded = false
	body.impacts = 0
	body.lastImpact = ""
end

-- Push one sphere out of every box it overlaps. Returns the summed push and whether a floor-like face pushed it.
local function depenetrate(world: World.World, center: Vector3, radius: number): (Vector3, boolean)
	local push = Vector3.zero
	local ground = false
	for _, box in world.boxes do
		local c = center + push
		local bmin, bmax = box.min, box.max
		if
			c.X < bmin.X - radius
			or c.X > bmax.X + radius
			or c.Y < bmin.Y - radius
			or c.Y > bmax.Y + radius
			or c.Z < bmin.Z - radius
			or c.Z > bmax.Z + radius
		then
			continue -- too far from this box to overlap it
		end
		local closest =
			Vector3.new(math.clamp(c.X, box.min.X, box.max.X), math.clamp(c.Y, box.min.Y, box.max.Y), math.clamp(c.Z, box.min.Z, box.max.Z))
		local offset = c - closest
		local distance = offset.Magnitude
		if distance < radius - 1e-6 then
			local normal: Vector3
			local depth: number
			if distance > 1e-6 then
				normal = offset / distance
				depth = radius - distance
			else
				-- Centre inside the box: leave through the nearest face.
				local depths = { c.X - box.min.X, box.max.X - c.X, c.Y - box.min.Y, box.max.Y - c.Y, c.Z - box.min.Z, box.max.Z - c.Z }
				local normals = {
					Vector3.new(-1, 0, 0),
					Vector3.new(1, 0, 0),
					Vector3.new(0, -1, 0),
					Vector3.new(0, 1, 0),
					Vector3.new(0, 0, -1),
					Vector3.new(0, 0, 1),
				}
				local best = 1
				for index, d in depths do
					if d < depths[best] then
						best = index
					end
				end
				normal = normals[best]
				depth = depths[best] + radius
			end
			push += normal * depth
			if normal.Y > 0.7 then
				ground = true
			end
		end
	end
	return push, ground
end

-- Rest pose on settling: a long item lies flat (its axis level, blade width level), resting on the highest ground
-- under its collision samples at its RestHeight.
local function settle(world: World.World, def: Def, body: Body)
	if def.CollisionHalfLength > 0 then
		local level = planar(body.up)
		if level.Magnitude < 1e-3 then
			level = planar(body.right)
		end
		local up = level.Unit
		local right = UP:Cross(up)
		if right:Dot(body.right) < 0 then
			right = -right
		end
		body.right, body.up = right.Unit, up
	end
	local groundY = -math.huge
	for _, offset in ItemFlight.samples(def) do
		local p = body.position + body.up * offset
		local y = world:groundAt(p.X, p.Z, p.Y + 0.5)
		if y ~= nil and y > groundY then
			groundY = y
		end
	end
	if groundY > -math.huge then
		body.position = Vector3.new(body.position.X, groundY + def.RestHeight, body.position.Z)
	end
	body.velocity = Vector3.zero
	body.spin = Vector3.zero
end

-- Advance one fixed tick. "Settled" means the body now rests (pickable); "Lost" means it left the world (fell below
-- Throw.KillY, or flew longer than MaxFlightTime with no ground under it) and its owner should return it to spawn.
-- Also returns the surface point and normal of the tick's first contact (a swept hit or a push out), if any.
function ItemFlight.step(world: World.World, def: Def, body: Body, dt: number, extras: Extras?): (StepResult, Vector3?, Vector3?)
	local contact: Vector3? = nil
	local contactNormal: Vector3? = nil
	local throw = Settings.Throw
	body.flightTime += dt
	body.velocity += Vector3.new(0, -ItemFlight.gravity(def) * dt, 0)

	-- Rotation for this tick.
	local oldUp = body.up
	local newRight, newUp = body.right, body.up
	local spinRate = body.spin.Magnitude
	if spinRate > 1e-6 then
		local axis = body.spin / spinRate
		newRight, newUp = orthonormal(rotate(body.right, axis, spinRate * dt), rotate(body.up, axis, spinRate * dt))
	end

	-- Collide and slide: sweep every collision sample (the first pass carries this tick's rotation too); the earliest
	-- hit stops the item at the contact, and the rest of the tick's motion continues along the surface. Only a real
	-- impact, judged by the contact point's own speed (so a spinning tip striking the floor counts), bounces the item,
	-- costs it sliding speed and spin. A resting touch only stops the motion into the surface.
	local radius = def.CollisionRadius
	local remaining = body.velocity * dt
	local fromUp = oldUp
	body.grounded = false
	for _ = 1, 3 do
		local earliest: World.Hit? = nil
		local earliestOffset = 0
		local earliestCollider: Collider? = nil
		for _, offset in ItemFlight.samples(def) do
			local a = body.position + fromUp * offset
			local b = body.position + remaining + newUp * offset
			local hit = world:sweep(a, b, radius)
			if hit ~= nil and (earliest == nil or hit.t < (earliest :: World.Hit).t) then
				earliest = hit
				earliestOffset = offset
				earliestCollider = nil
			end
			if extras ~= nil then
				for _, collider in extras.colliders do
					if extras.struck[collider.slot] then
						continue
					end
					-- Entering from outside only: a sample already inside a body box has no entry face and is ignored.
					local t, entry = Strike.clip(collider.box, a, b, radius)
					if t ~= nil and entry ~= nil and (earliest == nil or t < (earliest :: World.Hit).t) then
						earliest = { t = t, position = a:Lerp(b, t), normal = entry, box = collider.box :: any }
						earliestOffset = offset
						earliestCollider = collider
					end
				end
			end
		end
		if earliest == nil then
			body.position += remaining
			break
		end
		local hit = earliest :: World.Hit
		local normal = hit.normal
		if contact == nil then
			contact = hit.position - normal * radius
			contactNormal = normal
		end
		body.position += remaining * hit.t + normal * 1e-3
		local pointVelocity = body.velocity + body.spin:Cross(newUp * earliestOffset)
		local impactSpeed = -pointVelocity:Dot(normal)
		local into = body.velocity:Dot(normal)
		local struck = earliestCollider
		if struck ~= nil and extras ~= nil then
			extras.struck[struck.slot] = true
			extras.onFighter(struck.slot, struck.box, hit.position - normal * radius, math.max(impactSpeed, 0))
		end
		if impactSpeed >= throw.RestingImpactSpeed then
			-- Moving into the surface: bounce back a share of it. Moving away already (a spinning end struck it): keep that.
			local away = if into < 0 then -into * def.Restitution else into
			local tangent = body.velocity - normal * into
			body.velocity = normal * away + tangent * def.Friction
			body.spin *= def.SpinKeep
			body.impacts += 1
			body.lastImpact = string.format("%s at %.1f studs/s", hit.box.name, impactSpeed)
			if struck == nil and extras ~= nil then
				extras.onWorld(hit.box.name, hit.position - normal * radius, impactSpeed)
			end
		elseif into < 0 then
			body.velocity -= normal * into
		end
		if normal.Y > 0.7 then
			body.grounded = true
		end
		-- What is left of this tick's motion, minus the part into the surface.
		local rest = remaining * (1 - hit.t)
		remaining = rest - normal * math.min(0, rest:Dot(normal))
		fromUp = newUp
	end
	body.right, body.up = newRight, newUp

	-- Push out of anything the rotation or a resting contact left overlapping, and stop moving into it.
	for _, offset in ItemFlight.samples(def) do
		local push, ground = depenetrate(world, body.position + body.up * offset, radius)
		if push.Magnitude > 0 then
			local normal = push.Unit
			if contact == nil then
				contact = body.position + body.up * offset + push - normal * radius
				contactNormal = normal
			end
			body.position += push
			local into = body.velocity:Dot(normal)
			if into < 0 then
				body.velocity -= normal * into
			end
		end
		if ground then
			body.grounded = true
		end
	end

	if body.grounded then
		-- Slide to a stop, lose the spin, and lie down.
		local slide = planar(body.velocity)
		local speed = slide.Magnitude
		if speed > 1e-6 then
			local slower = math.max(0, speed - def.GroundDrag * dt)
			body.velocity = Vector3.new(0, body.velocity.Y, 0) + slide * (slower / speed)
		end
		body.spin *= math.exp(-throw.GroundSpinDamp * dt)
		if def.CollisionHalfLength > 0 then
			local level = planar(body.up)
			if level.Magnitude > 1e-3 then
				local blend = 1 - math.exp(-throw.LayFlatRate * dt)
				local right = UP:Cross(level.Unit)
				if right:Dot(body.right) < 0 then
					right = -right
				end
				body.right, body.up = orthonormal(body.right:Lerp(right, blend), body.up:Lerp(level.Unit, blend))
			end
		end
	end

	if body.position.Y < throw.KillY then
		return "Lost", contact, contactNormal
	end
	if body.grounded and body.velocity.Magnitude < throw.SettleSpeed then
		body.slowTime += dt
	else
		body.slowTime = 0
	end
	if body.slowTime >= throw.SettleTime then
		settle(world, def, body)
		return "Settled", contact, contactNormal
	end
	if body.flightTime > throw.MaxFlightTime then
		local p = body.position
		if world:groundAt(p.X, p.Z, p.Y + 0.5) ~= nil then
			settle(world, def, body)
			return "Settled", contact, contactNormal
		end
		return "Lost", contact, contactNormal
	end
	return "Flying", contact, contactNormal
end

export type Prediction = {
	points: { Vector3 }, -- the item's pivot at release and after each tick before the first contact, then that contact
	contact: Vector3?, -- surface point of the first contact; nil when the path was still clear after maxTime
	normal: Vector3?,
}

local scratch: Body = {
	position = Vector3.zero,
	right = Vector3.new(1, 0, 0),
	up = Vector3.new(0, 1, 0),
	velocity = Vector3.zero,
	spin = Vector3.zero,
	flightTime = 0,
	slowTime = 0,
	grounded = false,
	impacts = 0,
	lastImpact = "",
}

-- The path a launch will take, for the trajectory preview: the same start and the same fixed steps as the thrown
-- item (same launch point, velocity, gravity, collision extent and contact query), stopped at the first contact or
-- after maxTime. Fills and returns `into` (reused between frames; cleared first).
function ItemFlight.predict(world: World.World, def: Def, launch: Launch, dt: number, maxTime: number, into: Prediction?): Prediction
	local prediction: Prediction = into or { points = {}, contact = nil, normal = nil }
	local points = prediction.points
	table.clear(points)
	prediction.contact = nil
	prediction.normal = nil
	ItemFlight.start(scratch, launch)
	table.insert(points, scratch.position)
	local steps = math.ceil(maxTime / dt - 1e-9)
	for _ = 1, steps do
		local result, contact, normal = ItemFlight.step(world, def, scratch, dt)
		if contact ~= nil then
			-- The arc ends on the surface where the item first touches it (the rest of that tick slides or bounces).
			table.insert(points, contact)
			prediction.contact = contact
			prediction.normal = normal
			break
		end
		table.insert(points, scratch.position)
		if result ~= "Flying" then
			break
		end
	end
	return prediction
end

return ItemFlight
