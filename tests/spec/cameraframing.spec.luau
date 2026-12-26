-- Camera framing: boom clearance against the arena and the pull-in / ease-out restore.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local CameraFraming = require(Shared.CameraFraming)

local world = World.fromLayout(Tuning.Arena.Boxes)
local Duel = Tuning.Camera.Duel
local RADIUS = (Duel.CollisionRadius or Duel.Radius) :: number
local MIN = Duel.MinFraction

local function insideGrown(box: World.Box, p: Vector3, grow: number): boolean
	return p.X > box.min.X - grow
		and p.X < box.max.X + grow
		and p.Y > box.min.Y - grow
		and p.Y < box.max.Y + grow
		and p.Z > box.min.Z - grow
		and p.Z < box.max.Z + grow
end

T.test("camera framing: open floor returns exactly 1", function()
	-- Fighter in the open lane, camera boom pointing back toward +Z with the shoulder shift.
	local pivot = Vector3.new(0, Duel.Height, 10)
	local offset = Vector3.new(Duel.ShoulderRight, Duel.ShoulderUp, Duel.Distance)
	T.check(CameraFraming.clearDistance(world, pivot, offset, RADIUS, MIN) == 1, "unobstructed boom is full length")
end)

T.test("camera framing: crate obstruction shortens the boom clear of the crate", function()
	local pivot = Vector3.new(0, 1.5, 3)
	local offset = Vector3.new(0, 0, -8)
	local f = CameraFraming.clearDistance(world, pivot, offset, RADIUS, 0.05)
	T.check(f < 1, "crate shortens the boom, got " .. f)
	T.check(f >= 0.05, "within the clamp")
	local cam = pivot + offset * f
	for _, box in world.boxes do
		T.check(not insideGrown(box, cam, RADIUS * 0.9), "camera point clear of " .. box.name)
	end
end)

T.test("camera framing: arena wall shortens the boom and keeps the camera inside", function()
	local pivot = Vector3.new(0, 3, 38)
	local offset = Vector3.new(0, 0, 6)
	local f = CameraFraming.clearDistance(world, pivot, offset, RADIUS, 0.05)
	T.check(f < 1, "wall shortens the boom, got " .. f)
	local cam = pivot + offset * f
	T.check(cam.Z < 40, "camera stays inside the south wall, z=" .. cam.Z)
	for _, box in world.boxes do
		T.check(not insideGrown(box, cam, RADIUS * 0.9), "camera point clear of " .. box.name)
	end
end)

T.test("camera framing: a hit beside the pivot never goes below minFraction", function()
	local pivot = Vector3.new(0, 0.5, 1.25 + RADIUS + 0.05) -- just outside the crate face grown by the radius
	local offset = Vector3.new(0, 0, -8)
	local minFraction = 0.25
	local f = CameraFraming.clearDistance(world, pivot, offset, RADIUS, minFraction)
	T.near(f, minFraction, 1e-9, "clamped to the minimum")
end)

T.test("camera framing: ease pulls in at once", function()
	T.near(CameraFraming.ease(1, 0.4, 1 / 60, Duel.RestoreSharpness), 0.4, 1e-9, "instant pull-in")
	T.near(CameraFraming.ease(0.6, 0.6, 1 / 60, Duel.RestoreSharpness), 0.6, 1e-9, "no change when equal")
end)

T.test("camera framing: ease restores smoothly without overshoot", function()
	local k = Duel.RestoreSharpness
	local f = 0.3
	local prev = f
	for _ = 1, 60 do
		f = CameraFraming.ease(f, 1, 1 / 60, k)
		T.check(f >= prev, "monotone")
		T.check(f <= 1, "never above allowed")
		prev = f
	end
	T.check(f > 0.95, "restored within about a second, got " .. f)
	T.near(CameraFraming.ease(0.5, 1, 0, k), 0.5, 1e-12, "dt = 0 holds")
end)

T.test("camera framing: ease is frame-rate independent", function()
	local k = Duel.RestoreSharpness
	local one = CameraFraming.ease(0.3, 1, 1 / 30, k)
	local two = CameraFraming.ease(CameraFraming.ease(0.3, 1, 1 / 60, k), 1, 1 / 60, k)
	T.near(one, two, 1e-6, "one 1/30 step equals two 1/60 steps")
end)

T.test("camera framing: boom recovers after the obstruction clears", function()
	local k = Duel.RestoreSharpness
	local dt = 1 / 60
	local offset = Vector3.new(0, 0, -8)
	local current = 1
	-- Frames 1-10: behind the crate (obstructed). Later frames: fighter has stepped into the open.
	for frame = 1, 120 do
		local pivot = if frame <= 10 then Vector3.new(0, 1.5, 3) else Vector3.new(10, 1.5, 3)
		local allowed = CameraFraming.clearDistance(world, pivot, offset, RADIUS, 0.05)
		local nextValue = CameraFraming.ease(current, allowed, dt, k)
		if allowed > current then
			local maxStep = (allowed - current) * (1 - math.exp(-k * dt)) + 1e-9
			T.check(nextValue - current <= maxStep, "restore step bounded on frame " .. frame)
		else
			T.check(nextValue <= current + 1e-9, "no rise while obstructed")
		end
		if frame <= 10 then
			T.check(nextValue < 1, "pulled in while obstructed")
		end
		current = nextValue
	end
	T.near(current, 1, 1e-3, "back to full length")
end)

T.test("camera framing: duel profile sanity", function()
	T.check(Duel.Distance >= Tuning.Camera.Distance, "duel boom is at least as long as the old one")
	T.check(MIN > 0 and MIN < 1, "MinFraction in (0, 1)")
	T.check(Duel.RestoreSharpness > 0, "positive restore sharpness")
	T.check(RADIUS > 0, "positive probe radius")
end)
