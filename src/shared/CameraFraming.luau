--!strict
-- Camera boom collision for the duel's over-the-shoulder view. Pure Luau plus Vector3 so it runs offline: the camera
-- sweeps a sphere from its pivot toward its desired position and shortens the boom when the arena is in the way.

local World = require(script.Parent.World)

local CameraFraming = {}

local SURFACE_MARGIN = 0.02 -- fraction pulled back from the contact so the lens does not sit on the surface

-- Fraction (minFraction..1) of `offset` (world-space, pivot to the desired camera position) that is clear of the arena
-- for a sphere of `radius`. Exactly 1 when nothing is hit.
function CameraFraming.clearDistance(world: World.World, pivot: Vector3, offset: Vector3, radius: number, minFraction: number): number
	local hit = world:sweep(pivot, pivot + offset, radius)
	if hit == nil then
		return 1
	end
	return math.clamp(hit.t - SURFACE_MARGIN, minFraction, 1)
end

-- Move the boom fraction toward `allowed`: in at once (never clip through), out by an exponential ease.
function CameraFraming.ease(current: number, allowed: number, dt: number, restoreSharpness: number): number
	if allowed <= current then
		return allowed
	end
	local eased = current + (allowed - current) * (1 - math.exp(-restoreSharpness * dt))
	return math.min(eased, allowed)
end

-- Pure rendered-ray math (math only, no CFrame), so the offline specs can rebuild the camera's centre ray. The rotation
-- is Angles(0, yaw, 0) * Angles(pitch, 0, 0): forward (-sin yaw, 0, -cos yaw), positive pitch looks up (as DuelNet.lookOf).

-- Unit look direction for a yaw and pitch.
function CameraFraming.lookOf(yaw: number, pitch: number): Vector3
	local flat = math.cos(pitch)
	return Vector3.new(-math.sin(yaw) * flat, math.sin(pitch), -math.cos(yaw) * flat)
end

-- The camera-space vector (right, up, distance) rotated to world space by the yaw and pitch.
function CameraFraming.offset(yaw: number, pitch: number, right: number, up: number, distance: number): Vector3
	local cp, sp = math.cos(pitch), math.sin(pitch)
	-- Pitch about X first: (right, up*cp - distance*sp, up*sp + distance*cp)
	local y1 = up * cp - distance * sp
	local z1 = up * sp + distance * cp
	-- Then yaw about Y.
	local cy, sy = math.cos(yaw), math.sin(yaw)
	return Vector3.new(cy * right + sy * z1, y1, -sy * right + cy * z1)
end

-- The yaw the hooked third-person camera renders at: the aim when the profile follows it, else the robot's eased facing.
function CameraFraming.viewYaw(followsAim: boolean, aimYaw: number, facing: Vector3): number
	if followsAim then
		return aimYaw
	end
	return math.atan2(-facing.X, -facing.Z)
end

-- The rendered centre ray: origin focus + offset * boom, looking along (yaw, pitch).
function CameraFraming.centerRay(
	focus: Vector3,
	yaw: number,
	pitch: number,
	right: number,
	up: number,
	distance: number,
	boom: number
): (Vector3, Vector3)
	return focus + CameraFraming.offset(yaw, pitch, right, up, distance) * boom, CameraFraming.lookOf(yaw, pitch)
end

return CameraFraming
