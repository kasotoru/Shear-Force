--!strict
-- Leg reach and the stance frame. The pelvis leads and the legs follow: instead of dragging a foot along the floor
-- when it is further from the hip than the leg can reach, the pelvis settles low enough that the leg reaches its
-- foot. Pure (Vector3 only): the simulation, the view and the offline specs all use the same hips, reach and knees.

local Tuning = require(script.Parent.Tuning)

local Rig = Tuning.Rig

local Legs = {}

-- The stance frame. Every hip joint, foot target and knee comes from these, in the simulation and in the view:
-- the pelvis stays level (it turns with the facing); the torso tilts and banks above it from the waist.

-- Body right in the facing frame.
function Legs.right(facing: Vector3): Vector3
	return Vector3.new(-facing.Z, 0, facing.X)
end

-- Planar hip anchor (Y = 0) for the leg on `sideSign` (-1 left, +1 right) of a body at `center`.
function Legs.hipAnchor(center: Vector3, facing: Vector3, sideSign: number): Vector3
	return Vector3.new(center.X, 0, center.Z) + Legs.right(facing) * (sideSign * Rig.StanceHalfWidth)
end

-- Height of the hip joints over a body whose support height is `baseY`, with the pelvis dropped by `crouch`.
function Legs.hipY(baseY: number, crouch: number): number
	return baseY + Rig.HipHeight - crouch - Rig.PelvisSize.Y * 0.5
end

-- World hip joint: the planar anchor at the hip height.
function Legs.hipJoint(base: Vector3, facing: Vector3, sideSign: number, crouch: number): Vector3
	local anchor = Legs.hipAnchor(base, facing, sideSign)
	return Vector3.new(anchor.X, Legs.hipY(base.Y, crouch), anchor.Z)
end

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
	return math.clamp(Legs.hipY(baseY, 0) - (ankleY + verticalAllowed), 0, Rig.MaxCrouch)
end

-- Can the leg on `hip` (planar) reach `sole` with the pelvis over `baseY`, crouching at most Rig.MaxCrouch? The one
-- rule for whether a planted foot still counts as a contact (support, gait and recovery all use it).
function Legs.canReach(baseY: number, hip: Vector3, sole: Vector3): boolean
	local dx, dz = hip.X - sole.X, hip.Z - sole.Z
	local horizontal = math.sqrt(dx * dx + dz * dz)
	local reach = Legs.maxReach()
	if horizontal >= reach then
		return false
	end
	local verticalAllowed = math.sqrt(reach * reach - horizontal * horizontal)
	local ankleY = sole.Y + Rig.FootSize.Y
	return Legs.hipY(baseY, Rig.MaxCrouch) - ankleY <= verticalAllowed + 1e-6
end

-- Crouch that keeps both legs on their feet.
function Legs.crouchFor(baseY: number, hips: { Vector3 }, soles: { Vector3 }): number
	local crouch = 0
	for index, sole in soles do
		crouch = math.max(crouch, Legs.requiredCrouch(baseY, hips[index], sole))
	end
	return crouch
end

-- Crouch the legs need for the feet where they are now (swinging or planted), in the stance frame.
function Legs.neededCrouch(base: Vector3, facing: Vector3, soles: { Vector3 }, sideSigns: { number }): number
	local crouch = 0
	for index, sole in soles do
		crouch = math.max(crouch, Legs.requiredCrouch(base.Y, Legs.hipAnchor(base, facing, sideSigns[index]), sole))
	end
	return crouch
end

export type LegSolution = {
	hip: Vector3,
	knee: Vector3,
	ankle: Vector3,
	sole: Vector3,
	reached: boolean, -- false when the ankle had to be pulled in (the sole was out of the leg's reach)
}

-- Two-bone leg from `hip` to the foot whose sole is at `sole`. The knee bends forward (the body's facing blended
-- with the foot's) and a little out toward its own side, never inward across the other leg, and the leg never
-- folds tighter than Rig.MinLegFold. An ankle beyond reach is pulled in along the floor (reached = false): the
-- simulation keeps planted feet in reach, so this is only ever a foot in the air.
function Legs.solve(hip: Vector3, sole: Vector3, facing: Vector3, footFacing: Vector3, sideSign: number): LegSolution
	local a, b = Rig.ThighLength, Rig.ShinLength
	local ankle = sole + Vector3.new(0, Rig.FootSize.Y, 0)
	local reached = true
	local maxReach = Legs.maxReach()
	local offset = ankle - hip
	if offset.Magnitude > maxReach + 1e-6 then -- the same slack as Legs.canReach: a foot exactly at reach is reached
		reached = false
		local vertical = offset.Y
		local horizontal = Vector3.new(offset.X, 0, offset.Z)
		if math.abs(vertical) < maxReach and horizontal.Magnitude > 1e-6 then
			ankle = hip + Vector3.new(0, vertical, 0) + horizontal.Unit * math.sqrt(maxReach * maxReach - vertical * vertical)
		else
			ankle = hip + offset.Unit * maxReach
		end
	end
	local minFold = (a + b) * Rig.MinLegFold
	offset = ankle - hip
	if offset.Magnitude < minFold then
		-- Folded too tight: the ankle is held out along the same line, so the knee keeps a working angle.
		local along = if offset.Magnitude > 1e-6 then offset.Unit else Vector3.new(0, -1, 0)
		ankle = hip + along * minFold
	end
	local toAnkle = ankle - hip
	local d = math.clamp(toAnkle.Magnitude, 1e-3, a + b - 1e-3)
	local dir = toAnkle.Unit
	local along = (a * a - b * b + d * d) / (2 * d)
	local height = math.sqrt(math.max(0, a * a - along * along))
	local forward = Vector3.new(facing.X + footFacing.X, 0, facing.Z + footFacing.Z)
	if forward.Magnitude < 1e-4 then
		forward = Vector3.new(facing.X, 0, facing.Z)
	end
	forward = forward.Unit
	local outward = Legs.right(facing) * sideSign
	local bend = forward + outward * Rig.KneeOut + Vector3.new(0, 0.1, 0)
	local perpendicular = bend - dir * bend:Dot(dir)
	if perpendicular.Magnitude < 1e-3 then
		-- The leg points along the bend (a foot far ahead and level): bend the knee up and out instead.
		perpendicular = Vector3.new(0, 1, 0) + outward * Rig.KneeOut
		perpendicular -= dir * perpendicular:Dot(dir)
	end
	local knee = hip + dir * along + perpendicular.Unit * height
	return {
		hip = hip,
		knee = knee,
		ankle = ankle,
		sole = ankle - Vector3.new(0, Rig.FootSize.Y, 0),
		reached = reached,
	}
end

return Legs
