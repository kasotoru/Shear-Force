--!strict
-- Pass 4 Phase 5 follow-up: the rendered reticle, the throw preview and the release share one aim sample. The client
-- (CameraRig, Duel) is not loadable offline, so the contract is rebuilt from its pure parts: CameraFraming (the rendered
-- centre ray), DuelNet.quantize (the sample every record of a frame carries), DuelNet.lookOf (what the preview and the
-- release aim along) and the real movement Controller (the eased body facing).

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local Controller = require(Shared.Controller)
local DuelNet = require(Shared.DuelNet)
local DuelItems = require(Shared.DuelItems)
local CameraFraming = require(Shared.CameraFraming)

local world = World.fromLayout(Tuning.Arena.Boxes)
local Duel = Tuning.Camera.Duel
local Items = Tuning.Duel.Items
local DEFS = Tuning.Pickups.Items
local STEP = 1 / Tuning.Simulation.StepRate
local NONE = Vector3.new(0, 0, 0)

-- The input quantization bound on the angle between a raw (yaw, pitch) look and its quantized record look: half a pitch
-- step plus half a yaw step, with a hair for float error.
local TOLERANCE = (math.pi / 2 / 127) / 2 + math.pi / 65536 + 1e-4

local function degrees(radians: number): number
	return math.deg(radians)
end

local function angleBetween(a: Vector3, b: Vector3): number
	return math.acos(math.clamp(a.Unit:Dot(b.Unit), -1, 1))
end

local function yawOf(direction: Vector3): number
	return math.atan2(-direction.X, -direction.Z)
end

local function forwardOf(yaw: number): Vector3
	return Vector3.new(-math.sin(yaw), 0, -math.cos(yaw))
end

local function focusOf(base: Vector3): Vector3
	return base + Vector3.new(0, Duel.Height, 0)
end

local function sampleTick(yaw: number, pitch: number)
	return DuelNet.quantize(NONE, false, forwardOf(yaw), pitch, false)
end

local function rendered(base: Vector3, yaw: number, pitch: number, boom: number): (Vector3, Vector3)
	return CameraFraming.centerRay(focusOf(base), yaw, pitch, Duel.ShoulderRight, Duel.ShoulderUp, Duel.Distance, boom)
end

-- ---------------------------------------------------------------------------------------------------------
-- 1. Step 1 regression: the reviewed build rendered the eased facing while the throw used the input aim

T.test("aim align: turning 90 degrees from idle, the old rule differs ~89 degrees from the throw ray, the new rule agrees", function()
	local base = Vector3.new(10, 0, 12)
	local controller = Controller.new(world, base, Vector3.new(0, 0, -1))
	local aim = Vector3.new(-1, 0, 0) -- 90 degrees to the left of the idle stance
	local pitch = 0
	local tick = DuelNet.quantize(NONE, false, aim, pitch, false)
	DuelNet.apply(controller, tick, STEP)
	DuelNet.apply(controller, tick, STEP)
	local state = controller:getState()
	local facing = state.facing -- the body's eased facing: kept separate from the aim
	local aimYaw = DuelNet.yawRadians(tick.yaw)
	local throwRay = DuelNet.lookOf(tick) -- what DuelItems.throwLaunch aims along

	local bodyOff = angleBetween(facing, DuelNet.aimOf(tick))
	T.check(degrees(bodyOff) > 60, string.format("the body is still catching up (%.1f degrees off the aim)", degrees(bodyOff)))

	local _, oldRay = rendered(state.position, CameraFraming.viewYaw(false, aimYaw, facing), DuelNet.pitchOf(tick), 1)
	local _, newRay = rendered(state.position, CameraFraming.viewYaw(true, aimYaw, facing), DuelNet.pitchOf(tick), 1)
	local oldError = angleBetween(oldRay, throwRay)
	local newError = angleBetween(newRay, throwRay)
	T.note(
		string.format(
			"ray error after 2 steps: old rule %.2f degrees, new rule %.5f degrees (tolerance %.4f), body %.1f degrees off aim",
			degrees(oldError),
			degrees(newError),
			degrees(TOLERANCE),
			degrees(bodyOff)
		)
	)
	T.check(degrees(oldError) > 80, "the reviewed rule (render the facing) misses the throw ray by more than 80 degrees")
	T.check(newError <= TOLERANCE, "the aim-following rule agrees with the throw ray within the input quantization")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 2. Fast yaw and pitch changes; frames with 0, 1 and several fixed steps

T.test("aim align: one sample per frame; reticle, preview and every record's aim agree for 0, 1 and 3 steps", function()
	local state = 12345
	local function rand(): number
		state = (state * 1103515245 + 12345) % 2147483648
		return state / 2147483648
	end
	local yaw = 0.3
	local frames, stepsRun, worst = 0, 0, 0
	local counts = { 0, 1, 3 }
	for frame = 1, 600 do
		-- Large per-frame jumps (up to a half turn) and the full pitch range.
		yaw += (rand() - 0.5) * math.pi
		local pitch = Duel.MinPitch + (Duel.MaxPitch - Duel.MinPitch) * rand()
		local sample = sampleTick(yaw, pitch)
		local steps = counts[(frame % #counts) + 1]
		local preview = DuelNet.lookOf(sample)
		local base = Vector3.new(rand() * 20 - 10, 0, rand() * 20 - 10)
		local _, ray = rendered(base, CameraFraming.viewYaw(true, yaw, Vector3.new(0, 0, -1)), pitch, 1)
		local raw = angleBetween(ray, preview)
		worst = math.max(worst, raw)
		T.check(raw <= TOLERANCE, string.format("frame %d: reticle vs preview %.5f degrees", frame, degrees(raw)))
		-- Every record this frame carries the same sample; the preview equals what the next record would carry.
		for _ = 1, steps do
			local record = DuelNet.quantize(NONE, false, forwardOf(yaw), pitch, false)
			stepsRun += 1
			T.check(angleBetween(DuelNet.lookOf(record), ray) <= TOLERANCE, "record aim matches the rendered ray")
			T.check(record.yaw == sample.yaw and record.pitch == sample.pitch, "records of one frame share the sample")
		end
		if steps == 0 then
			local next = DuelNet.quantize(NONE, false, forwardOf(yaw), pitch, false)
			T.check(next.yaw == sample.yaw and next.pitch == sample.pitch, "0-step frame: preview equals the next record")
		end
		frames += 1
	end
	T.note(string.format("frames %d, steps %d, worst ray-vs-preview %.5f degrees", frames, stepsRun, degrees(worst)))
end)

-- ---------------------------------------------------------------------------------------------------------
-- 3. Full and shortened boom

local function setupRelease(base: Vector3, facing: Vector3, yaw: number, pitch: number, boom: number, def: any, charge: number)
	local tick = sampleTick(yaw, pitch)
	local state = { position = base, facing = facing, velocity = NONE }
	local origin = rendered(base, DuelNet.yawRadians(tick.yaw), DuelNet.pitchOf(tick), boom)
	local hold = DuelNet.quantizeHand({
		item = Items.DefaultHold,
		right = Vector3.new(1, 0, 0),
		up = Vector3.new(0, 1, 0),
		view = DuelNet.toBody(base, facing, origin, true),
	}) :: DuelNet.HandReport
	T.check(DuelItems.acceptHold(hold) ~= nil, "the report is within bounds")
	local launch = DuelItems.throwLaunch(world, def, state, hold, tick, charge)
	local _, _, _, view = DuelItems.heldPose(state, hold)
	return launch, view, tick
end

T.test("aim align: the rendered direction is independent of the boom; the release aims along it from the shortened view", function()
	local spots = { Vector3.new(4.5, 0, 0), Vector3.new(2.2, 0, 1.8), Vector3.new(38.5, 0, 5), Vector3.new(-5, 0, -38.5) }
	local shortened = 0
	for _, base in spots do
		for step = 0, 23 do
			local yaw = step * math.pi / 12
			for _, pitch in { Duel.MaxPitch, 0, Duel.MinPitch } do
				local pivot = focusOf(base)
				local offset = CameraFraming.offset(yaw, pitch, Duel.ShoulderRight, Duel.ShoulderUp, Duel.Distance)
				local fraction = CameraFraming.clearDistance(world, pivot, offset, Duel.CollisionRadius, Duel.MinFraction)
				local fullOrigin, fullRay = rendered(base, yaw, pitch, 1)
				local origin, ray = rendered(base, yaw, pitch, fraction)
				T.check((ray - fullRay).Magnitude < 1e-12, "the ray direction does not depend on the boom")
				T.check((origin - fullOrigin).Magnitude <= (offset * (1 - fraction)).Magnitude + 1e-9, "only the origin moves")
				if fraction >= 1 then
					continue
				end
				shortened += 1
				if step % 4 ~= 0 then
					continue
				end
				for _, def in DEFS do
					local facing = forwardOf(yaw + 1.2) -- the body is not facing the aim
					local launch, view, tick = setupRelease(base, facing, yaw, pitch, fraction, def, 1)
					local look = DuelNet.lookOf(tick)
					T.check(angleBetween(look, ray) <= TOLERANCE, "release aim equals the rendered ray within quantization")
					local d = launch.aimPoint - view
					T.check(
						(d - look * d:Dot(look)).Magnitude < 1e-3 and d:Dot(look) > 0,
						string.format("%s: the aim point lies on the ray from the shortened view", def.id)
					)
					T.check((view - origin).Magnitude < 0.02, "the release view is the shortened-boom camera (hand report resolution)")
				end
			end
		end
	end
	T.check(shortened > 0, "some poses shorten the boom")
	T.note("shortened-boom poses: " .. shortened)
end)

-- ---------------------------------------------------------------------------------------------------------
-- 4. A charged release during a turn

T.test("aim align: a charged release while the body is still turning matches the preview and the rendered ray", function()
	local base = Vector3.new(10, 0, 12)
	local worstDeg = 0
	for _, def in DEFS do
		local controller = Controller.new(world, base, Vector3.new(0, 0, -1))
		-- Turn hard to the left, then keep turning while a frame of 3 steps ends with the release record.
		local yaw, pitch = 0, -0.2
		local checked = 0
		for frame = 1, 6 do
			yaw += math.pi / 3
			pitch = math.clamp(pitch - 0.1, Duel.MinPitch, Duel.MaxPitch)
			local sample = sampleTick(yaw, pitch)
			for _ = 1, 3 do
				DuelNet.apply(controller, sample, STEP)
			end
			local state = controller:getState()
			local aimYaw = DuelNet.yawRadians(sample.yaw)
			local bodyOff = angleBetween(state.facing, DuelNet.aimOf(sample))
			if bodyOff < math.rad(20) then
				continue
			end
			local origin, ray = rendered(state.position, CameraFraming.viewYaw(true, aimYaw, state.facing), DuelNet.pitchOf(sample), 1)
			local hold = DuelNet.quantizeHand({
				item = Items.DefaultHold,
				right = Vector3.new(1, 0, 0),
				up = Vector3.new(0, 1, 0),
				view = DuelNet.toBody(state.position, state.facing, origin, true),
			}) :: DuelNet.HandReport
			local fixture = { position = state.position, facing = state.facing, velocity = NONE }
			local previewTick = sample -- quantize of the frame sample
			local releaseTick = sampleTick(yaw, pitch) -- the throw record carries the same sample
			local preview = DuelItems.throwLaunch(world, def, fixture, hold, previewTick, 1)
			local release = DuelItems.throwLaunch(world, def, fixture, hold, releaseTick, 1)
			T.check((preview.velocity - release.velocity).Magnitude < 1e-9, def.id .. ": preview and release launch velocity are identical")
			T.check((preview.aimPoint - release.aimPoint).Magnitude < 1e-9, def.id .. ": same aim point")
			local err = angleBetween(DuelNet.lookOf(releaseTick), ray)
			worstDeg = math.max(worstDeg, degrees(err))
			T.check(err <= TOLERANCE, string.format("%s frame %d: release aim vs rendered ray %.5f degrees", def.id, frame, degrees(err)))
			T.check(degrees(bodyOff) > 20, "the body facing still differs from the aim")
			checked += 1
		end
		T.check(checked > 0, def.id .. ": the turn left the body lagging for at least one frame")
	end
	T.note(string.format("charged mid-turn worst release-vs-ray %.5f degrees", worstDeg))
end)

-- ---------------------------------------------------------------------------------------------------------
-- 5. Practice is unchanged

T.test("aim align: practice keeps the facing yaw; only the duel profile follows the aim", function()
	T.check(Tuning.Camera.ViewFollowsAim == nil, "the practice profile does not follow the aim")
	T.check(Duel.ViewFollowsAim == true, "the duel profile follows the aim")
	for _, yaw in { 0, 0.7, 2.1, -1.4, 3 } do
		local facing = forwardOf(yaw)
		T.check(math.abs(CameraFraming.viewYaw(false, 99, facing) - yawOf(facing)) < 1e-9, "practice renders the facing yaw")
		T.check(CameraFraming.viewYaw(true, 1.25, facing) == 1.25, "the duel renders the aim yaw")
	end
end)
