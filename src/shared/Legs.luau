--!strict
-- Leg reach. The pelvis leads and the legs follow: instead of dragging a foot along the floor when it is further
-- from the hip than the leg can reach, the pelvis settles low enough that the leg reaches its foot. Pure
-- (Vector3 only) so the view uses it and the offline specs check the same numbers.

local Tuning = require(script.Parent.Tuning)

local Rig = Tuning.Rig

local Legs = {}

-- Longest the straight leg is allowed to stretch (a little under its full length, so the knee never locks).
function Legs.maxReach(): number
	return (Rig.ThighLength + Rig.ShinLength) * 0.98
end

-- Vertical distance from the hip joint down to the ankle when standing at full height on level ground.
function Legs.standingDrop(): number
	return Rig.HipHeight - Rig.PelvisSize.Y * 0.5 - Rig.FootSize.Y
end

-- Greatest planar distance between hip and foot the leg can span with the pelvis dropped by `crouch`.
function Legs.horizontalReach(crouch: number): number
	local vertical = Legs.standingDrop() - crouch
	local reach = Legs.maxReach()
	return math.sqrt(math.max(0, reach * reach - vertical * vertical))
end

-- How far the pelvis must drop below its standing height for a leg to reach `sole` from `hip` (planar hip
-- position, base is the support height the pelvis stands over). Never negative.
function Legs.requiredCrouch(baseY: number, hip: Vector3, sole: Vector3): number
	local dx, dz = hip.X - sole.X, hip.Z - sole.Z
	local horizontal = math.sqrt(dx * dx + dz * dz)
	local reach = Legs.maxReach()
	local verticalAllowed = math.sqrt(math.max(0, reach * reach - horizontal * horizontal))
	local ankleY = sole.Y + Rig.FootSize.Y
	local hipY = baseY + Rig.HipHeight - Rig.PelvisSize.Y * 0.5
	return math.clamp(hipY - (ankleY + verticalAllowed), 0, Rig.MaxCrouch)
end

-- Crouch that keeps both legs on their feet.
function Legs.crouchFor(baseY: number, hips: { Vector3 }, soles: { Vector3 }): number
	local crouch = 0
	for index, sole in soles do
		crouch = math.max(crouch, Legs.requiredCrouch(baseY, hips[index], sole))
	end
	return crouch
end

return Legs
