--!strict
-- An R15 version of the robot: the same body (Tuning.Rig sizes, the rest-pose arms, the colours and materials of the
-- saved robot model) laid out as a standard R15 rig, so it can take R15 animations, Humanoid controls and the
-- AnimationConstraint pose APIs. It is a separate model; the robot the game drives is not touched.
--
-- R15 layout (the root part's bottom face is at hip level, as in a standard avatar): HumanoidRootPart (invisible) > LowerTorso (the pelvis) > UpperTorso (the torso) > Head, both
-- UpperArm > LowerArm > Hand, and both UpperLeg > LowerLeg > Foot. Every joint is an AnimationConstraint named like
-- the standard rig (Root, Waist, Neck, LeftShoulder ...) between two "<Joint>RigAttachment"s, with a disabled
-- BallSocketConstraint beside it for ragdolling. The attachments are all world-aligned, so the rest pose is exactly
-- the model as built and every joint's Transform starts at identity. The joint balls and the visor are welded
-- decorations. The legs rest in the robot's own standing pose (Legs.solve: knees bent forward, thigh and shin the
-- Tuning.Rig lengths), so the game can pose the rig directly (RobotView).
--
-- The game's rig: RobotView clones the one saved in the Workspace and poses it. Rebuild it from Edit mode with
-- `RobotR15.build(workspace.ShearForceRobot, workspace, Vector3.new(x, floorY, z))`; `source` only lends its look
-- (colours, materials) and may be nil.

local Tuning = require(script.Parent.Tuning)
local ArmChain = require(script.Parent.ArmChain)
local ArmBalance = require(script.Parent.ArmBalance)
local Legs = require(script.Parent.Legs)

local Rig = Tuning.Rig

local RobotR15 = {}

RobotR15.NAME = "ShearForceRobotR15"

local ROOT_SIZE = Vector3.new(2, 2, 1) -- the standard HumanoidRootPart box
local FLOOR_SAG = 0.35 -- measured: how far below its HipHeight this rig stands

-- Where the root part sits relative to the pelvis (LowerTorso): its bottom face is at the bottom of the pelvis.
RobotR15.ROOT_FROM_PELVIS = CFrame.new(0, ROOT_SIZE.Y * 0.5 - Rig.PelvisSize.Y * 0.5, 0)

-- R15 part -> the robot part it copies its look from (the side is prefixed where the part is per side).
local LOOKS_LIKE: { [string]: string } = {
	LowerTorso = "Pelvis",
	UpperTorso = "Torso",
	Head = "Head",
	UpperArm = "UpperArm",
	LowerArm = "ForeArm",
	Hand = "Hand",
	UpperLeg = "Thigh",
	LowerLeg = "Shin",
	Foot = "Foot",
}

-- The robot's primitive legs run along their local Z; an R15 leg runs along its local Y. R15 frame = robot frame *
-- LEG_FRAME, for a leg segment.
RobotR15.LEG_FRAME = CFrame.Angles(-math.pi / 2, 0, 0)

-- Frame of an R15 leg segment from `a` to `b` (its local Y runs a -> b), as the game poses it.
function RobotR15.boneFrame(a: Vector3, b: Vector3, forwardHint: Vector3): CFrame
	return CFrame.lookAt((a + b) * 0.5, b, forwardHint) * RobotR15.LEG_FRAME
end

local COLLIDES = { HumanoidRootPart = true, LowerTorso = true, UpperTorso = true, Head = true }

local function copyLook(part: Part, source: Instance?)
	if source ~= nil and source:IsA("BasePart") then
		part.Color = source.Color
		part.Material = source.Material
		part.Transparency = source.Transparency
	end
end

local function newPart(model: Model, name: string, size: Vector3, cframe: CFrame, source: Instance?): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Size = size
	part.CFrame = cframe
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.CanCollide = COLLIDES[name] == true or string.find(name, "Foot", 1, true) ~= nil
	copyLook(part, source)
	part.Parent = model
	return part
end

-- An attachment at `worldPoint` whose frame is aligned with the world, whatever the part's own turn.
local function attachAt(part: BasePart, name: string, worldPoint: Vector3): Attachment
	local attachment = Instance.new("Attachment")
	attachment.Name = name
	attachment.CFrame = part.CFrame:Inverse() * CFrame.new(worldPoint)
	attachment.Parent = part
	return attachment
end

-- One standard R15 joint between `parent` and `child` at `worldPoint`.
local function joint(parent: BasePart, child: BasePart, name: string, worldPoint: Vector3)
	local a0 = attachAt(parent, name .. "RigAttachment", worldPoint)
	local a1 = attachAt(child, name .. "RigAttachment", worldPoint)
	local constraint = Instance.new("AnimationConstraint")
	constraint.Name = name
	constraint.Attachment0 = a0
	constraint.Attachment1 = a1
	constraint.Parent = child
	local socket = Instance.new("BallSocketConstraint")
	socket.Attachment0 = a0
	socket.Attachment1 = a1
	socket.Enabled = false -- on only while ragdolled
	socket.Parent = child
end

local function localAttachment(part: BasePart, name: string, offset: Vector3)
	local attachment = Instance.new("Attachment")
	attachment.Name = name
	attachment.Position = offset
	attachment.Parent = part
end

-- The parts that overlap or touch each other along the body do not collide with each other (the root part is a
-- 2 x 2 x 1 box inside the pelvis, torso and head), as in a standard R15 avatar; without this they push apart.
local function noCollide(a: BasePart, b: BasePart)
	local constraint = Instance.new("NoCollisionConstraint")
	constraint.Name = a.Name .. b.Name .. "NoCollide"
	constraint.Part0 = a
	constraint.Part1 = b
	constraint.Parent = a
end

-- A decoration welded to `to` (the visor and the joint balls): never collides, adds no weight.
local function decoration(
	model: Model,
	name: string,
	size: Vector3,
	cframe: CFrame,
	source: Instance?,
	shape: Enum.PartType?,
	to: BasePart
): Part
	local part = newPart(model, name, size, cframe, source)
	part.Shape = shape or Enum.PartType.Block
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Massless = true
	local weld = Instance.new("WeldConstraint")
	weld.Part0 = to
	weld.Part1 = part
	weld.Parent = part
	return part
end

-- Build the R15 robot standing with its soles at `at` (the floor point under its centre), facing -Z like the robot,
-- looking like `source` (the saved ShearForceRobot model). Returns the model, parented to `parent`.
function RobotR15.build(source: Model?, parent: Instance, at: Vector3): Model
	local model = Instance.new("Model")
	model.Name = RobotR15.NAME
	model.ModelStreamingMode = Enum.ModelStreamingMode.Persistent

	local function look(name: string): Instance?
		return if source then source:FindFirstChild(name) else nil
	end

	-- Vertical layout, from the floor up.
	local hipY = at.Y + Rig.HipHeight - Rig.PelvisSize.Y * 0.5
	local pelvisCF = CFrame.new(at.X, at.Y + Rig.HipHeight, at.Z)
	local torsoCF = pelvisCF * CFrame.new(0, Rig.PelvisSize.Y * 0.5 + Rig.TorsoSize.Y * 0.5, 0)
	local torsoTopY = torsoCF.Y + Rig.TorsoSize.Y * 0.5
	local headCF = CFrame.new(at.X, torsoTopY + 0.05 + Rig.HeadSize.Y * 0.5, at.Z)

	-- As in a standard R15 rig, the root part's bottom face sits at hip level (the bottom of the pelvis), and the Root
	-- joint is there too; Humanoid.HipHeight is the height of the hips over the soles.
	local rootCF = CFrame.new(at.X, hipY + ROOT_SIZE.Y * 0.5, at.Z)
	local root = newPart(model, "HumanoidRootPart", ROOT_SIZE, rootCF, nil)
	root.Transparency = 1
	root.Anchored = true -- holds the rig where it stands; unanchor it to use the rig as a Humanoid character

	local lower = newPart(model, "LowerTorso", Rig.PelvisSize, pelvisCF, look(LOOKS_LIKE.LowerTorso))
	local upper = newPart(model, "UpperTorso", Rig.TorsoSize, torsoCF, look(LOOKS_LIKE.UpperTorso))
	local head = newPart(model, "Head", Rig.HeadSize, headCF, look(LOOKS_LIKE.Head))

	noCollide(root, lower)
	noCollide(root, upper)
	noCollide(root, head)
	noCollide(lower, upper)
	noCollide(upper, head)
	joint(root, lower, "Root", Vector3.new(at.X, hipY, at.Z))
	joint(lower, upper, "Waist", Vector3.new(at.X, pelvisCF.Y + Rig.PelvisSize.Y * 0.5, at.Z))
	joint(upper, head, "Neck", Vector3.new(at.X, torsoTopY, at.Z))
	localAttachment(head, "HatAttachment", Vector3.new(0, Rig.HeadSize.Y * 0.5, 0))
	localAttachment(head, "HairAttachment", Vector3.new(0, Rig.HeadSize.Y * 0.5, 0))
	localAttachment(head, "FaceFrontAttachment", Vector3.new(0, 0, -Rig.HeadSize.Z * 0.5))
	localAttachment(head, "FaceCenterAttachment", Vector3.zero)
	localAttachment(upper, "BodyFrontAttachment", Vector3.new(0, 0, -Rig.TorsoSize.Z * 0.5))
	localAttachment(upper, "BodyBackAttachment", Vector3.new(0, 0, Rig.TorsoSize.Z * 0.5))

	-- The visor on the face.
	decoration(
		model,
		"Visor",
		Vector3.new(Rig.HeadSize.X * 0.8, 0.25, 0.1),
		headCF * CFrame.new(0, 0.1, -Rig.HeadSize.Z * 0.5 - 0.02),
		look("Visor"),
		nil,
		head
	)

	local restArms = ArmBalance.rest()
	for _, sideSign in { -1, 1 } do
		local side = if sideSign < 0 then "Left" else "Right"
		local function sourcePart(r15Name: string): Instance?
			return look(side .. LOOKS_LIKE[r15Name])
		end

		-- Arm: the robot's own rest pose.
		local chain = ArmChain.solve(sideSign, if sideSign < 0 then restArms.Left else restArms.Right)
		local function place(armSegment: ArmChain.Segment): CFrame
			local r = armSegment.rotation
			return torsoCF * CFrame.fromMatrix(armSegment.position, r.x, r.y, r.z)
		end
		local upperArm = newPart(
			model,
			side .. "UpperArm",
			Vector3.new(Rig.ArmThickness, Rig.UpperArmLength, Rig.ArmThickness),
			place(chain.upperArm),
			sourcePart("UpperArm")
		)
		local lowerArm = newPart(
			model,
			side .. "LowerArm",
			Vector3.new(Rig.ArmThickness, Rig.ForeArmLength, Rig.ArmThickness),
			place(chain.foreArm),
			sourcePart("LowerArm")
		)
		local hand = newPart(model, side .. "Hand", Rig.HandSize, place(chain.hand), sourcePart("Hand"))
		local shoulderPoint = torsoCF.Position + chain.shoulder
		local elbowPoint = torsoCF.Position + chain.elbow
		local wristPoint = torsoCF.Position + chain.wrist
		joint(upper, upperArm, side .. "Shoulder", shoulderPoint)
		joint(upperArm, lowerArm, side .. "Elbow", elbowPoint)
		joint(lowerArm, hand, side .. "Wrist", wristPoint)
		localAttachment(hand, side .. "GripAttachment", Tuning.Arm.GripOffset)
		-- The grey joint balls: shoulder on the torso, elbow on the upper arm, wrist on the forearm.
		local ball = Vector3.new(Rig.JointSize, Rig.JointSize, Rig.JointSize)
		local wristBall = Vector3.new(Rig.WristSize, Rig.WristSize, Rig.WristSize)
		decoration(model, side .. "ShoulderBall", ball, CFrame.new(shoulderPoint), look(side .. "Shoulder"), Enum.PartType.Ball, upper)
		decoration(model, side .. "ElbowBall", ball, CFrame.new(elbowPoint), look(side .. "Elbow"), Enum.PartType.Ball, upperArm)
		decoration(model, side .. "WristBall", wristBall, CFrame.new(wristPoint), look(side .. "Wrist"), Enum.PartType.Ball, lowerArm)

		-- Leg: the game's own standing leg (Legs.solve: the knee bent forward and a little out), the foot flat on the floor.
		-- Each leg part's length runs along its local Y, as in R15 (the robot's primitive legs run along Z).
		local forward = Vector3.new(0, 0, -1)
		local hipPoint = Legs.hipJoint(at, forward, sideSign, 0)
		local solution = Legs.solve(hipPoint, Vector3.new(hipPoint.X, at.Y, hipPoint.Z), forward, forward, sideSign)
		local kneePoint, anklePoint = solution.knee, solution.ankle
		local x = hipPoint.X
		local upperLeg = newPart(
			model,
			side .. "UpperLeg",
			Vector3.new(Rig.LegThickness, Rig.ThighLength, Rig.LegThickness),
			RobotR15.boneFrame(hipPoint, kneePoint, forward),
			sourcePart("UpperLeg")
		)
		local lowerLeg = newPart(
			model,
			side .. "LowerLeg",
			Vector3.new(Rig.LegThickness, Rig.ShinLength, Rig.LegThickness),
			RobotR15.boneFrame(kneePoint, anklePoint, forward),
			sourcePart("LowerLeg")
		)
		local foot = newPart(
			model,
			side .. "Foot",
			Rig.FootSize,
			CFrame.new(x, at.Y + Rig.FootSize.Y * 0.5, at.Z - Rig.FootForward), -- the rig faces -Z: the toe out front
			sourcePart("Foot")
		)
		noCollide(lower, upperLeg)
		noCollide(lower, foot)
		joint(lower, upperLeg, side .. "Hip", hipPoint)
		joint(upperLeg, lowerLeg, side .. "Knee", kneePoint)
		joint(lowerLeg, foot, side .. "Ankle", anklePoint)
	end

	local humanoid = Instance.new("Humanoid")
	humanoid.RigType = Enum.HumanoidRigType.R15
	humanoid.AutomaticScalingEnabled = false -- the proportions are the robot's own, not an avatar scale
	-- The soles to the hips (the bottom of the root part). Measured in a playtest: this rig stands about 0.35 studs
	-- lower than HipHeight says, whatever the value, so FLOOR_SAG is added to put the soles on the floor.
	humanoid.HipHeight = hipY - at.Y + FLOOR_SAG
	humanoid.Parent = model
	Instance.new("Animator").Parent = humanoid

	model.PrimaryPart = root
	model.Parent = parent
	return model
end

return RobotR15
