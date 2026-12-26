--!strict
-- Pass 4 Phase 5: the duel shoulder camera against the throw contract. The client camera (CameraRig) is not loadable
-- offline, so its pose is rebuilt here by hand: camera = focus + R(yaw, pitch) * (ShoulderRight, ShoulderUp, Distance)
-- * boom, focus = body base + (0, Height, 0), R = Angles(0, yaw, 0) * Angles(pitch, 0, 0). The throw path under test is
-- the real one: a quantized hand report + record, DuelItems.throwLaunch, ItemFlight.predict.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local DuelNet = require(Shared.DuelNet)
local DuelItems = require(Shared.DuelItems)
local ItemFlight = require(Shared.ItemFlight)
local CameraFraming = require(Shared.CameraFraming)

local world = World.fromLayout(Tuning.Arena.Boxes)
local Duel = Tuning.Camera.Duel
local Items = Tuning.Duel.Items
local DEFS = Tuning.Pickups.Items
local RADIUS = Duel.CollisionRadius
local STEP = 1 / Tuning.Simulation.StepRate
local NONE = Vector3.new(0, 0, 0)

-- Camera offset from the focus at (yaw, pitch), full boom: R * (ShoulderRight, ShoulderUp, Distance).
local function offsetAt(yaw: number, pitch: number): Vector3
	local x, y, z = Duel.ShoulderRight, Duel.ShoulderUp, Duel.Distance
	-- Angles(pitch, 0, 0): positive pitch looks up (the camera sits below the focus).
	local y1 = y * math.cos(pitch) - z * math.sin(pitch)
	local z1 = y * math.sin(pitch) + z * math.cos(pitch)
	-- Angles(0, yaw, 0): forward is (-sin yaw, 0, -cos yaw).
	local x2 = x * math.cos(yaw) + z1 * math.sin(yaw)
	local z2 = -x * math.sin(yaw) + z1 * math.cos(yaw)
	return Vector3.new(x2, y1, z2)
end

local function focusOf(base: Vector3): Vector3
	return base + Vector3.new(0, Duel.Height, 0)
end

local function cameraAt(base: Vector3, yaw: number, pitch: number, boom: number): Vector3
	return focusOf(base) + offsetAt(yaw, pitch) * boom
end

-- ---------------------------------------------------------------------------------------------------------
-- 1. The view bound

T.test("duel camera: the worst-case camera offset (pitch range plus focus lag) is within MaxViewOffset", function()
	local lag = Tuning.Movement.SprintSpeed / Tuning.Camera.FollowSharpness
	local worst = 0
	local worstPitch = 0
	local samples = 64
	for i = 0, samples do
		local pitch = Duel.MinPitch + (Duel.MaxPitch - Duel.MinPitch) * i / samples
		for _, yaw in { 0, 1.1, 2.5 } do
			local distance = (Vector3.new(0, Duel.Height, 0) + offsetAt(yaw, pitch)).Magnitude
			if distance > worst then
				worst, worstPitch = distance, pitch
			end
		end
	end
	T.note(string.format("duel view: worst %.2f at pitch %.2f, lag %.2f, MaxViewOffset %.2f", worst, worstPitch, lag, Items.MaxViewOffset))
	T.check(
		worst + lag <= Items.MaxViewOffset,
		string.format("camera %.2f + lag %.2f must be <= MaxViewOffset %.2f", worst, lag, Items.MaxViewOffset)
	)
end)

T.test("duel camera: a hand report with the worst-case view is accepted by DuelItems.acceptHold", function()
	local lag = Tuning.Movement.SprintSpeed / Tuning.Camera.FollowSharpness
	local base = Vector3.new(0, 0, 0)
	local facing = Vector3.new(0, 0, -1) -- yaw 0
	for _, pitch in { Duel.MinPitch, -0.6, 0, Duel.MaxPitch } do
		local cam = cameraAt(base, 0, pitch, 1)
		-- The focus trails the body by up to `lag` studs, in the worst direction (straight away from it).
		local away = (cam - base).Unit
		local worstView = DuelNet.toBody(base, facing, cam + away * lag, true)
		local report =
			DuelNet.quantizeHand({ item = Items.DefaultHold, right = Vector3.new(1, 0, 0), up = Vector3.new(0, 1, 0), view = worstView })
		T.check(report ~= nil, "the worst-case report encodes")
		local accepted = DuelItems.acceptHold(report)
		T.check(
			accepted ~= nil,
			string.format("pitch %.2f: view %.2f accepted (limit %.2f)", pitch, worstView.Magnitude, Items.MaxViewOffset)
		)
	end
	-- And the limit still bounds: a view far beyond it is refused.
	local far = DuelNet.quantizeHand({
		item = Items.DefaultHold,
		right = Vector3.new(1, 0, 0),
		up = Vector3.new(0, 1, 0),
		view = Vector3.new(0, 0, Items.MaxViewOffset + 5),
	})
	T.check(DuelItems.acceptHold(far) == nil, "a view beyond MaxViewOffset is rejected")
end)

-- ---------------------------------------------------------------------------------------------------------
-- Throw helpers

type Setup = {
	launch: ItemFlight.Launch,
	camera: Vector3, -- the quantized camera position the launch used
	ray: Vector3, -- the quantized centre ray
	from: Vector3, -- the hand
	rayStart: Vector3, -- the ray point level with the hand (ItemFlight's start)
}

local function setupThrow(base: Vector3, yaw: number, pitch: number, boom: number, def: ItemFlight.Def, charge: number): Setup
	local facing = Vector3.new(-math.sin(yaw), 0, -math.cos(yaw))
	local tick = DuelNet.quantize(NONE, false, facing, pitch, false)
	local state = { position = base, facing = DuelNet.aimOf(tick), velocity = NONE }
	local cam = cameraAt(base, yaw, pitch, boom)
	local hold = DuelNet.quantizeHand({
		item = Items.DefaultHold,
		right = Vector3.new(1, 0, 0),
		up = Vector3.new(0, 1, 0),
		view = DuelNet.toBody(base, state.facing, cam, true),
	}) :: DuelNet.HandReport
	T.check(DuelItems.acceptHold(hold) ~= nil, "the report is within bounds")
	local launch = DuelItems.throwLaunch(world, def, state, hold, tick, charge)
	local from, _, _, view = DuelItems.heldPose(state, hold)
	local ray = DuelNet.lookOf(tick)
	return {
		launch = launch,
		camera = view,
		ray = ray,
		from = from,
		rayStart = view + ray * math.max(0, (from - view):Dot(ray)),
	}
end

local function distanceToRay(point: Vector3, origin: Vector3, ray: Vector3): number
	local d = point - origin
	return (d - ray * d:Dot(ray)).Magnitude
end

local function distanceToSegment(p: Vector3, a: Vector3, b: Vector3): number
	local ab = b - a
	local len2 = ab:Dot(ab)
	local t = if len2 < 1e-12 then 0 else math.clamp((p - a):Dot(ab) / len2, 0, 1)
	return (p - (a + ab * t)).Magnitude
end

local function distanceToPath(points: { Vector3 }, p: Vector3): number
	local best = math.huge
	for i = 1, #points - 1 do
		best = math.min(best, distanceToSegment(p, points[i], points[i + 1]))
	end
	if #points == 1 then
		best = (points[1] - p).Magnitude
	end
	return best
end

-- Distance from p to the surface of the nearest World box (0 on or inside it).
local function distanceToWorld(p: Vector3): (number, string)
	local best, name = math.huge, ""
	for _, box in world.boxes do
		local c =
			Vector3.new(math.clamp(p.X, box.min.X, box.max.X), math.clamp(p.Y, box.min.Y, box.max.Y), math.clamp(p.Z, box.min.Z, box.max.Z))
		local d = (p - c).Magnitude
		if d < best then
			best, name = d, box.name
		end
	end
	return best, name
end

-- Common contract: aimPoint on the camera's centre ray and on a surface (or the open-sky point); through on the ray or
-- off the crosshair's surface point by at most the collision radius; the predicted path meets `through`.
local function checkCrosshair(label: string, s: Setup, def: ItemFlight.Def)
	local launch = s.launch
	T.check(distanceToRay(launch.aimPoint, s.camera, s.ray) < 1e-3, label .. ": aimPoint lies on the camera's centre ray")
	T.check((launch.aimPoint - s.camera):Dot(s.ray) > 0, label .. ": aimPoint is in front of the camera")
	if launch.aimHit then
		T.check(distanceToWorld(launch.aimPoint) < 1e-3, label .. ": aimPoint lies on the arena")
		-- Nothing solid between the hand-level start and the aimPoint.
		local before = s.rayStart:Lerp(launch.aimPoint, 0.999)
		T.check(world:sweep(s.rayStart, before, 0) == nil, label .. ": the crosshair's hit is the ray's first")
	end
	local inReach = (launch.through - launch.aimPoint).Magnitude <= def.CollisionRadius + 1e-6
	if not inReach then
		T.check(distanceToRay(launch.through, s.camera, s.ray) < 1e-3, label .. ": out of reach, through is on the crosshair ray")
		T.check(
			(launch.through - s.rayStart).Magnitude <= (launch.aimPoint - s.rayStart).Magnitude + 1e-6,
			label .. ": through is no farther than the aim point"
		)
	end
	local prediction = ItemFlight.predict(world, def, launch, STEP, Tuning.Pickups.Preview.MaxTime)
	local miss = distanceToPath(prediction.points, launch.through)
	-- A long item (the sword) aimed at the floor lands its tip on it before its centre reaches `through`: its contact
	-- then lies within the item's length of that point (a rock, half-length 0, must reach it).
	local slack = 0.6
	if
		prediction.contact ~= nil
		and (prediction.contact - launch.through).Magnitude <= 2 * def.CollisionHalfLength + def.CollisionRadius + 0.6
		and def.CollisionHalfLength > 0
	then
		slack = math.huge
	end
	T.check(
		miss < slack,
		string.format(
			"%s: the predicted path passes through the crosshair point (miss %.2f; through %s, contact %s, normal %s)",
			label,
			miss,
			tostring(launch.through),
			tostring(prediction.contact),
			tostring(prediction.normal)
		)
	)
	return prediction, inReach
end

-- ---------------------------------------------------------------------------------------------------------
-- 2. Crosshair consistency with the final camera pose

T.test("duel camera: throws pass through the crosshair for the duel pose at high, level and low pitch, full and shortened boom", function()
	local base = Vector3.new(10, 0, 12)
	local count = 0
	for _, def in DEFS do
		for _, charge in { 0, 1 } do
			for _, pitch in { 0.3, 0.05, -0.4, -1.1 } do -- far open ray, level, mid, steep (near floor)
				for _, boom in { 1, 0.5 } do
					for _, yaw in { 0, 0.7 } do
						local label = string.format("%s charge %d pitch %.2f boom %.1f yaw %.1f", def.id, charge, pitch, boom, yaw)
						local s = setupThrow(base, yaw, pitch, boom, def, charge)
						checkCrosshair(label, s, def)
						count += 1
					end
				end
			end
		end
	end
	T.note("crosshair cases: " .. count)
end)

-- The first pitch (scanning the range) at which a fighter's centre ray lands on the crate, for `base` and `yaw`.
local function crateAimPitch(base: Vector3, yaw: number, boom: number, def: ItemFlight.Def): number?
	local crate: World.Box? = nil
	for _, box in world.boxes do
		if box.name == "Crate" then
			crate = box
		end
	end
	local found: { number } = {}
	local pitch = Duel.MinPitch
	while pitch <= Duel.MaxPitch do
		local s = setupThrow(base, yaw, pitch, boom, def, 1)
		if
			s.launch.aimHit
			and select(2, distanceToWorld(s.launch.aimPoint)) == "Crate"
			and (crate :: World.Box).max.Y - s.launch.aimPoint.Y < 1e-3
		then
			table.insert(found, pitch)
		end
		pitch += 0.01
	end
	if #found == 0 then
		return nil
	end
	return found[math.ceil(#found / 2)]
end

T.test("duel camera: beside the crate the centre ray lands on the crate and the predicted path meets it", function()
	-- Standing east of the crate facing west: the camera is behind (east) and above, its ray comes down on the crate top.
	local yaw = math.pi / 2
	for _, def in DEFS do
		for _, boom in { 1, 0.5 } do
			-- The camera sits ShoulderRight*boom to the fighter's right (-Z here): stand that far +Z so the ray runs down the crate's axis.
			local base = Vector3.new(4, 0, Duel.ShoulderRight * boom)
			local pitch = crateAimPitch(base, yaw, boom, def)
			T.check(pitch ~= nil, string.format("%s boom %.1f: some pitch aims at the crate top", def.id, boom))
			if pitch == nil then
				continue
			end
			local s = setupThrow(base, yaw, pitch, boom, def, 1)
			local label = string.format("%s boom %.1f pitch %.2f", def.id, boom, pitch)
			local prediction, inReach = checkCrosshair(label, s, def)
			T.check(s.launch.aimHit and select(2, distanceToWorld(s.launch.aimPoint)) == "Crate", label .. ": aimPoint on the crate")
			if inReach then
				T.check(prediction.contact ~= nil, label .. ": in reach, the path ends on a contact")
				if prediction.contact ~= nil then
					local d, name = distanceToWorld(prediction.contact)
					T.check(name == "Crate" and d < 0.25, string.format("%s: the contact is on the crate, got %s at %.3f", label, name, d))
					T.check(
						(prediction.contact - s.launch.aimPoint).Magnitude < 2 * def.CollisionHalfLength + def.CollisionRadius + 0.6,
						label .. ": the contact is at the crosshair's point"
					)
				end
			else
				T.note(label .. ": crate aim point out of reach for charge 1; path ends short on the ray")
			end
		end
	end
end)

-- ---------------------------------------------------------------------------------------------------------
-- 3. Charged vs quick throw beside cover

T.test(
	"duel camera: quick and charged throws beside the crate share the aim point; the charged one reaches at least as far along the ray",
	function()
		local base = Vector3.new(4, 0, 2.6)
		local yaw = math.pi / 2
		for _, def in DEFS do
			local pitch = crateAimPitch(base, yaw, 1, def)
			if pitch == nil then
				T.check(false, def.id .. ": no crate aim pitch")
				continue
			end
			for _, pitchCase in { pitch, 0.1, -0.9 } do
				local quick = setupThrow(base, yaw, pitchCase, 1, def, 0)
				local charged = setupThrow(base, yaw, pitchCase, 1, def, 1)
				local label = string.format("%s pitch %.2f", def.id, pitchCase)
				checkCrosshair(label .. " quick", quick, def)
				checkCrosshair(label .. " charged", charged, def)
				T.check((quick.launch.aimPoint - charged.launch.aimPoint).Magnitude < 1e-9, label .. ": same aim point")
				local reachQuick = (quick.launch.through - quick.rayStart):Dot(quick.ray)
				local reachCharged = (charged.launch.through - charged.rayStart):Dot(charged.ray)
				T.check(
					reachCharged >= reachQuick - 0.05,
					string.format("%s: charged reach %.2f >= quick reach %.2f", label, reachCharged, reachQuick)
				)
			end
		end
	end
)

-- ---------------------------------------------------------------------------------------------------------
-- 4. Boom collision keeps the lens out of the arena

T.test("duel camera: the collided boom never leaves the camera inside the crate or the walls", function()
	local spots = {
		Vector3.new(4.5, 0, 0), -- east of the crate
		Vector3.new(-4.5, 0, 0.5),
		Vector3.new(0, 0, 2.6), -- south face
		Vector3.new(0, 0, -2.6),
		Vector3.new(2.2, 0, 1.8), -- by the crate's corner
		Vector3.new(38.5, 0, 5), -- by the east wall
		Vector3.new(-5, 0, -38.5), -- by the north wall
		Vector3.new(38, 0, 38), -- corner
		Vector3.new(-38.5, 0, 0),
	}
	local pitches = { Duel.MaxPitch, 0, Duel.StartPitch, Duel.MinPitch }
	local worstClamped = 0
	local checked, shortened = 0, 0
	for _, base in spots do
		for step = 0, 23 do
			local yaw = step * math.pi / 12
			for _, pitch in pitches do
				local pivot = focusOf(base)
				local offset = offsetAt(yaw, pitch)
				local fraction = CameraFraming.clearDistance(world, pivot, offset, RADIUS, Duel.MinFraction)
				local cam = pivot + offset * fraction
				checked += 1
				if fraction < 1 then
					shortened += 1
				end
				local d, name = distanceToWorld(cam)
				if d < RADIUS * 0.9 then
					worstClamped += 1
				end
				T.check(
					d >= RADIUS * 0.9 - 1e-6,
					string.format(
						"base (%.1f,%.1f) yaw %.2f pitch %.2f: camera %.2f from %s (fraction %.3f)",
						base.X,
						base.Z,
						yaw,
						pitch,
						d,
						name,
						fraction
					)
				)
				T.check(fraction >= Duel.MinFraction - 1e-9 and fraction <= 1, "fraction within the clamp")
			end
		end
	end
	T.check(shortened > 0, "the ring does shorten the boom somewhere")
	T.note(string.format("boom cases %d, shortened %d, inside-radius %d", checked, shortened, worstClamped))
end)
