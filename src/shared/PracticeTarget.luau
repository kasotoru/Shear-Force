--!strict
-- Pass 3 practice robot: one stationary target built from the same body as the player's robot (Tuning.Rig sizes, the
-- relaxed arms of ArmChain, the standing legs of Legs.solve), as a list of oriented boxes. Each box is one visible
-- part and belongs to one of six stable hit regions: Head, Torso (torso and pelvis), LeftArm and RightArm (upper arm,
-- forearm and hand), LeftLeg and RightLeg (thigh, shin and foot). Pure Luau plus Vector3: TargetView draws exactly
-- these boxes and Strike tests the blade against exactly these boxes. The target is not part of the World, so the
-- player's movement, gait and thrown items never collide with it.

local Tuning = require(script.Parent.Tuning)
local ArmChain = require(script.Parent.ArmChain)
local ArmBalance = require(script.Parent.ArmBalance)
local Legs = require(script.Parent.Legs)
local World = require(script.Parent.World)

local Rig = Tuning.Rig
local UP = Vector3.new(0, 1, 0)

export type Region = "Head" | "Torso" | "LeftArm" | "RightArm" | "LeftLeg" | "RightLeg"

-- An oriented box: centre, unit axes (right, up, back: a part's local X, Y and Z) and half its size.
export type Box = {
	name: string,
	region: Region?, -- nil for arena geometry
	center: Vector3,
	right: Vector3,
	up: Vector3,
	back: Vector3,
	half: Vector3,
	radius: number, -- bounding sphere, for culling
}

export type Target = {
	position: Vector3, -- sole level, body centre
	facing: Vector3,
	boxes: { Box },
	byName: { [string]: Box },
}

local PracticeTarget = {}

PracticeTarget.REGIONS = { "Head", "Torso", "LeftArm", "RightArm", "LeftLeg", "RightLeg" } :: { Region }

-- Which region each visible part belongs to: hands go with their arm, feet with their leg.
PracticeTarget.REGION_OF = {
	Head = "Head",
	Torso = "Torso",
	Pelvis = "Torso",
	LeftUpperArm = "LeftArm",
	LeftForeArm = "LeftArm",
	LeftHand = "LeftArm",
	RightUpperArm = "RightArm",
	RightForeArm = "RightArm",
	RightHand = "RightArm",
	LeftThigh = "LeftLeg",
	LeftShin = "LeftLeg",
	LeftFoot = "LeftLeg",
	RightThigh = "RightLeg",
	RightShin = "RightLeg",
	RightFoot = "RightLeg",
} :: { [string]: Region }

function PracticeTarget.box(name: string, region: Region?, center: Vector3, right: Vector3, up: Vector3, half: Vector3): Box
	local back = right:Cross(up)
	return { name = name, region = region, center = center, right = right, up = up, back = back, half = half, radius = half.Magnitude }
end

-- A segment box running from `top` down to `bottom` (its local Y points at `top`), `thickness` square.
local function segmentBox(name: string, top: Vector3, bottom: Vector3, thickness: number, reference: Vector3): Box
	local axis = top - bottom
	local length = axis.Magnitude
	local up = if length > 1e-6 then axis / length else UP
	local right = reference:Cross(up)
	if right.Magnitude < 1e-4 then
		right = UP:Cross(up)
	end
	right = right.Unit
	return PracticeTarget.box(
		name,
		PracticeTarget.REGION_OF[name],
		(top + bottom) * 0.5,
		right,
		up,
		Vector3.new(thickness * 0.5, length * 0.5, thickness * 0.5)
	)
end

-- Pass 4: the same segment box for FighterBody (a live fighter's limbs).
PracticeTarget.segmentBox = segmentBox

-- Optional arm poses (ArmChain angles) for a guard or for the specs; the relaxed standing arm otherwise.
export type Options = { leftArm: ArmChain.ArmPose?, rightArm: ArmChain.ArmPose? }

-- The target standing at `position` (planar, at the floor) facing `facing`.
function PracticeTarget.new(position: Vector3, facing: Vector3, options: Options?): Target
	local flat = Vector3.new(facing.X, 0, facing.Z)
	local forward = if flat.Magnitude > 1e-6 then flat.Unit else Vector3.new(0, 0, 1)
	local right = Legs.right(forward)
	local back = -forward
	local boxes: { Box } = {}
	local function add(box: Box)
		table.insert(boxes, box)
	end
	local pelvisCenter = position + UP * Rig.HipHeight
	local waist = pelvisCenter + UP * (Rig.PelvisSize.Y * 0.5)
	local torsoCenter = waist + UP * (Rig.TorsoSize.Y * 0.5)
	add(PracticeTarget.box("Pelvis", "Torso", pelvisCenter, right, UP, Rig.PelvisSize * 0.5))
	add(PracticeTarget.box("Torso", "Torso", torsoCenter, right, UP, Rig.TorsoSize * 0.5))
	local headCenter = torsoCenter + UP * (Rig.TorsoSize.Y * 0.5 + 0.05 + Rig.HeadSize.Y * 0.5)
	add(PracticeTarget.box("Head", "Head", headCenter, right, UP, Rig.HeadSize * 0.5))

	local function toWorld(v: Vector3): Vector3
		return torsoCenter + right * v.X + UP * v.Y + back * v.Z
	end
	local function axis(v: Vector3): Vector3
		return right * v.X + UP * v.Y + back * v.Z
	end
	for _, sideSign in { -1, 1 } do
		local side = if sideSign < 0 then "Left" else "Right"
		local armPose = if options and sideSign < 0 then options.leftArm elseif options and sideSign > 0 then options.rightArm else nil
		local chain = ArmChain.solve(sideSign, armPose or ArmBalance.restArm())
		local thick = Rig.ArmThickness
		add(segmentBox(side .. "UpperArm", toWorld(chain.shoulder), toWorld(chain.elbow), thick, forward))
		add(segmentBox(side .. "ForeArm", toWorld(chain.elbow), toWorld(chain.wrist), thick, forward))
		local hand = chain.hand
		add(
			PracticeTarget.box(
				side .. "Hand",
				PracticeTarget.REGION_OF[side .. "Hand"],
				toWorld(hand.position),
				axis(hand.rotation.x),
				axis(hand.rotation.y),
				Rig.HandSize * 0.5
			)
		)

		local hip = Legs.hipJoint(position, forward, sideSign, 0)
		local sole = Vector3.new(hip.X, position.Y, hip.Z)
		local leg = Legs.solve(hip, sole, forward, forward, sideSign)
		add(segmentBox(side .. "Thigh", hip, leg.knee, Rig.LegThickness, forward))
		add(segmentBox(side .. "Shin", leg.knee, leg.ankle, Rig.LegThickness, forward))
		add(
			PracticeTarget.box(
				side .. "Foot",
				PracticeTarget.REGION_OF[side .. "Foot"],
				leg.sole + UP * (Rig.FootSize.Y * 0.5) + forward * Rig.FootForward,
				right,
				UP,
				Rig.FootSize * 0.5
			)
		)
	end
	local byName: { [string]: Box } = {}
	for _, box in boxes do
		byName[box.name] = box
	end
	return { position = position, facing = forward, boxes = boxes, byName = byName }
end

-- The practice target the game uses (Tuning.Practice), standing on the highest ground of `world` at its planar spot
-- (the arena may sit at any height in the place).
function PracticeTarget.default(world: World.World): Target
	local spot = Tuning.Practice.Position
	local groundY = world:groundAt(spot.X, spot.Z, spot.Y + 1000) or spot.Y
	return PracticeTarget.new(Vector3.new(spot.X, groundY, spot.Z), Tuning.Practice.Facing)
end

return PracticeTarget
