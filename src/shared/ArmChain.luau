--!strict
-- Arm kinematics: shoulder -> upper arm -> elbow -> forearm -> wrist -> hand, in the torso's local space.
-- Pure math (Vector3 only) so the view poses the parts from it and the offline specs measure the same chain.
--
-- Joint order and axes (the standing rig and the ragdoll use the same joint locations):
--   shoulder  swing (about X, positive reaches forward) then abduction (about Z, positive raises the arm outward)
--   elbow     bends forward only (about X)
--   wrist     bends about X
-- Every segment hangs along its local -Y from its joint, so a segment's centre is half its length below the joint.

local Tuning = require(script.Parent.Tuning)

local Rig = Tuning.Rig

local ArmChain = {}

export type Rot = { x: Vector3, y: Vector3, z: Vector3 } -- columns of a rotation matrix
export type Segment = { position: Vector3, rotation: Rot } -- centre of the box and its orientation
export type ArmPose = {
	swing: number, -- shoulder rotation about X (radians, already signed for the side)
	flail: number, -- shoulder abduction away from the body (radians, positive is outward on either side)
	elbow: number,
	wrist: number,
}
export type Chain = {
	shoulder: Vector3,
	upperArm: Segment,
	elbow: Vector3,
	foreArm: Segment,
	wrist: Vector3,
	hand: Segment,
}

local function rotX(angle: number): Rot
	local c, s = math.cos(angle), math.sin(angle)
	return { x = Vector3.new(1, 0, 0), y = Vector3.new(0, c, s), z = Vector3.new(0, -s, c) }
end

local function rotZ(angle: number): Rot
	local c, s = math.cos(angle), math.sin(angle)
	return { x = Vector3.new(c, s, 0), y = Vector3.new(-s, c, 0), z = Vector3.new(0, 0, 1) }
end

local function apply(rotation: Rot, v: Vector3): Vector3
	return rotation.x * v.X + rotation.y * v.Y + rotation.z * v.Z
end

local function multiply(a: Rot, b: Rot): Rot
	return { x = apply(a, b.x), y = apply(a, b.y), z = apply(a, b.z) }
end

-- Shoulder joint, on the torso's side near the shoulder line.
function ArmChain.shoulderPosition(sideSign: number): Vector3
	return Vector3.new(sideSign * (Rig.TorsoSize.X * 0.5 + Rig.ArmThickness * 0.5 + 0.05), Rig.TorsoSize.Y * 0.5 - 0.2, 0)
end

function ArmChain.solve(sideSign: number, pose: ArmPose): Chain
	local shoulder = ArmChain.shoulderPosition(sideSign)
	local upper = multiply(rotX(pose.swing), rotZ(pose.flail * sideSign))
	local fore = multiply(upper, rotX(pose.elbow))
	local hand = multiply(fore, rotX(pose.wrist))
	local elbow = shoulder + apply(upper, Vector3.new(0, -Rig.UpperArmLength, 0))
	local wrist = elbow + apply(fore, Vector3.new(0, -Rig.ForeArmLength, 0))
	return {
		shoulder = shoulder,
		upperArm = { position = shoulder + apply(upper, Vector3.new(0, -Rig.UpperArmLength * 0.5, 0)), rotation = upper },
		elbow = elbow,
		foreArm = { position = elbow + apply(fore, Vector3.new(0, -Rig.ForeArmLength * 0.5, 0)), rotation = fore },
		wrist = wrist,
		hand = { position = wrist + apply(hand, Vector3.new(0, -Rig.HandSize.Y * 0.5, 0)), rotation = hand },
	}
end

-- Two-bone reach (any space): the elbow for a wrist target from the shoulder, bending toward `hint`. A target past
-- full reach is pulled in along the line; the second result is false then, and the third is the wrist used.
function ArmChain.reachTo(shoulder: Vector3, wrist: Vector3, hint: Vector3): (Vector3, boolean, Vector3)
	local a, b = Rig.UpperArmLength, Rig.ForeArmLength
	local offset = wrist - shoulder
	local distance = offset.Magnitude
	local direction = if distance > 1e-6 then offset / distance else Vector3.new(0, -1, 0)
	local reached = distance <= a + b + 1e-6
	local d = math.clamp(distance, math.abs(a - b) + 1e-3, a + b - 1e-4)
	local along = (a * a - b * b + d * d) / (2 * d)
	local height = math.sqrt(math.max(0, a * a - along * along))
	local side = hint - direction * hint:Dot(direction)
	if side.Magnitude < 1e-6 then
		side = Vector3.new(0, -1, 0) - direction * -direction.Y
		if side.Magnitude < 1e-6 then
			side = Vector3.new(1, 0, 0)
		end
	end
	local elbow = shoulder + direction * along + side.Unit * height
	return elbow, reached, shoulder + direction * d
end

-- Lowest point (torso-local Y) of the hand box.
function ArmChain.handLowestY(chain: Chain): number
	local lowest = math.huge
	for _, x in { -0.5, 0.5 } do
		for _, y in { -0.5, 0.5 } do
			for _, z in { -0.5, 0.5 } do
				local corner = Vector3.new(x * Rig.HandSize.X, y * Rig.HandSize.Y, z * Rig.HandSize.Z)
				lowest = math.min(lowest, (chain.hand.position + apply(chain.hand.rotation, corner)).Y)
			end
		end
	end
	return lowest
end

return ArmChain
