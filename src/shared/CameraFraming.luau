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

return CameraFraming
