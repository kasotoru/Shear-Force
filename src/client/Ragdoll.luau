--!strict
-- Physics ragdoll for the robot's presentation parts. Normally every part is anchored and posed by RobotView.
-- start() snaps the parts to a pose, joins them with constraints, unanchors them, and launches them with the
-- robot's momentum, so a fall continues the stumble instead of switching to a canned pose. stop() puts the
-- parts back to anchored, non-colliding presentation parts.
--
-- The parts are created by this client only, so the client simulates them locally (single-player Pass 1).
-- Joints: spine, neck, two shoulders (ball sockets), two elbows (hinges: they bend one way), two wrists (hinges), two hips, two knees
-- and two ankles (ball sockets with cone limits). Neighbouring parts do not collide with each other.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Tuning = require(ReplicatedStorage:WaitForChild("ShearForce"):WaitForChild("Tuning"))

local Rig = Tuning.Rig
local Settings = Tuning.Ragdoll

local Ragdoll = {}

-- Parts that carry mass and collide with the world.
local BODY = {
	"Pelvis",
	"Torso",
	"Head",
	"LeftUpperArm",
	"LeftForeArm",
	"LeftHand",
	"RightUpperArm",
	"RightForeArm",
	"RightHand",
	"LeftThigh",
	"LeftShin",
	"LeftFoot",
	"RightThigh",
	"RightShin",
	"RightFoot",
}

-- Decoration that rides along on a body part (no mass, no collision).
local RIDERS: { [string]: string } = {
	Visor = "Head",
	LeftShoulder = "Torso",
	RightShoulder = "Torso",
	LeftElbow = "LeftUpperArm",
	RightElbow = "RightUpperArm",
	LeftWrist = "LeftForeArm",
	RightWrist = "RightForeArm",
}

type Joint = {
	name: string,
	a: string,
	b: string,
	offsetA: CFrame,
	offsetB: CFrame,
	hinge: boolean,
	angle: number, -- cone half-angle for ball sockets (degrees)
}

local function buildJoints(): { Joint }
	local list: { Joint } = {}
	local function add(name: string, a: string, offsetA: CFrame, b: string, offsetB: CFrame, hinge: boolean, angle: number)
		table.insert(list, { name = name, a = a, b = b, offsetA = offsetA, offsetB = offsetB, hinge = hinge, angle = angle })
	end
	add(
		"Spine",
		"Pelvis",
		CFrame.new(0, Rig.PelvisSize.Y * 0.5, 0),
		"Torso",
		CFrame.new(0, -Rig.TorsoSize.Y * 0.5, 0),
		false,
		Settings.SpineAngle
	)
	add(
		"Neck",
		"Torso",
		CFrame.new(0, Rig.TorsoSize.Y * 0.5, 0),
		"Head",
		CFrame.new(0, -Rig.HeadSize.Y * 0.5 - 0.05, 0),
		false,
		Settings.NeckAngle
	)
	for _, sideSign in { -1, 1 } do
		local side = if sideSign < 0 then "Left" else "Right"
		-- Shoulder: where the pose puts the arm's top, at the torso's side near the shoulder line.
		add(
			side .. "Shoulder",
			"Torso",
			CFrame.new(sideSign * (Rig.TorsoSize.X * 0.5 + Rig.ArmThickness * 0.5 + 0.05), Rig.TorsoSize.Y * 0.5 - 0.2, 0),
			side .. "UpperArm",
			CFrame.new(0, Rig.UpperArmLength * 0.5, 0),
			false,
			Settings.ShoulderAngle
		)
		add(
			side .. "Elbow",
			side .. "UpperArm",
			CFrame.new(0, -Rig.UpperArmLength * 0.5, 0),
			side .. "ForeArm",
			CFrame.new(0, Rig.ForeArmLength * 0.5, 0),
			true,
			0
		)
		-- Wrist: the same joint location as the standing rig; a hinge about the elbow's axis.
		add(
			side .. "Wrist",
			side .. "ForeArm",
			CFrame.new(0, -Rig.ForeArmLength * 0.5, 0),
			side .. "Hand",
			CFrame.new(0, Rig.HandSize.Y * 0.5, 0),
			true,
			0
		)
		-- Legs run along their local Z (a segment from hip to knee has -Z pointing at the knee).
		add(
			side .. "Hip",
			"Pelvis",
			CFrame.new(sideSign * Rig.StanceHalfWidth, -Rig.PelvisSize.Y * 0.5, 0),
			side .. "Thigh",
			CFrame.new(0, 0, Rig.ThighLength * 0.5),
			false,
			Settings.HipAngle
		)
		add(
			side .. "Knee",
			side .. "Thigh",
			CFrame.new(0, 0, -Rig.ThighLength * 0.5),
			side .. "Shin",
			CFrame.new(0, 0, Rig.ShinLength * 0.5),
			false,
			Settings.KneeAngle
		)
		add(
			side .. "Ankle",
			side .. "Shin",
			CFrame.new(0, 0, -Rig.ShinLength * 0.5),
			side .. "Foot",
			CFrame.new(0, Rig.FootSize.Y * 0.5, Rig.FootForward), -- the ankle: top of the foot, behind its centre
			false,
			Settings.AnkleAngle
		)
	end
	return list
end

local JOINTS = buildJoints()

local function attachment(part: BasePart, name: string, offset: CFrame, created: { Instance }): Attachment
	local a = Instance.new("Attachment")
	a.Name = name
	a.CFrame = offset
	a.Parent = part
	table.insert(created, a)
	return a
end

-- Snap `parts` to `pose`, join and release them. `velocity` is the body's planar velocity and `omega` its angular
-- velocity about `pivot` (the support point), so every part starts with the velocity a rigid body would have.
-- Returns everything it created, for stop(). `excluded` (Pass 3 Phase 4) names broken parts: they stay anchored and
-- out of the simulation (hidden by the view), and no joint or rider weld touches them.
function Ragdoll.start(
	parts: { [string]: BasePart },
	pose: { [string]: CFrame },
	pivot: Vector3,
	velocity: Vector3,
	omega: Vector3,
	frames: { [string]: CFrame }?,
	excluded: { [string]: boolean }?
): { Instance }
	local created: { Instance } = {}
	local gone = excluded or {}
	-- `frames[name]` turns the pose's frame for a part into the part's own (the R15 legs run along Y, the pose's along Z).
	local function frameOf(name: string): CFrame
		return if frames then frames[name] or CFrame.identity else CFrame.identity
	end
	for name, part in parts do
		local cframe = pose[name]
		if cframe then
			part.CFrame = cframe * frameOf(name)
		end
	end

	local physical = PhysicalProperties.new(Settings.Density, Settings.Friction, Settings.Elasticity, 1, 1)
	for _, name in BODY do
		if gone[name] then
			continue
		end
		local part = parts[name]
		part.CanCollide = true
		part.Massless = false
		part.CustomPhysicalProperties = physical
	end
	for name, hostName in RIDERS do
		if gone[name] or gone[hostName] then
			continue
		end
		local part = parts[name]
		part.CanCollide = false
		part.Massless = true
		local weld = Instance.new("WeldConstraint")
		weld.Name = name .. "Weld"
		weld.Part0 = parts[hostName]
		weld.Part1 = part
		weld.Parent = part
		table.insert(created, weld)
	end

	for _, joint in JOINTS do
		if gone[joint.a] or gone[joint.b] then
			continue
		end
		local partA, partB = parts[joint.a], parts[joint.b]
		local attachmentA = attachment(partA, joint.name .. "A", frameOf(joint.a):Inverse() * joint.offsetA, created)
		local attachmentB = attachment(partB, joint.name .. "B", frameOf(joint.b):Inverse() * joint.offsetB, created)
		if joint.hinge then
			local hinge = Instance.new("HingeConstraint")
			hinge.Name = joint.name
			hinge.Attachment0 = attachmentA
			hinge.Attachment1 = attachmentB
			hinge.LimitsEnabled = true
			local isWrist = string.find(joint.name, "Wrist", 1, true) ~= nil
			hinge.LowerAngle = if isWrist then Settings.WristMin else Settings.ElbowMin
			hinge.UpperAngle = if isWrist then Settings.WristMax else Settings.ElbowMax
			hinge.Restitution = 0
			hinge.Parent = partA
			table.insert(created, hinge)
		else
			local ball = Instance.new("BallSocketConstraint")
			ball.Name = joint.name
			ball.Attachment0 = attachmentA
			ball.Attachment1 = attachmentB
			ball.LimitsEnabled = true
			ball.UpperAngle = joint.angle
			ball.TwistLimitsEnabled = true
			ball.TwistLowerAngle = -Settings.TwistAngle
			ball.TwistUpperAngle = Settings.TwistAngle
			ball.Restitution = 0
			ball.Parent = partA
			table.insert(created, ball)
		end
		local noCollide = Instance.new("NoCollisionConstraint")
		noCollide.Name = joint.name .. "NoCollide"
		noCollide.Part0 = partA
		noCollide.Part1 = partB
		noCollide.Parent = partA
		table.insert(created, noCollide)
	end

	for _, name in BODY do
		if not gone[name] then
			parts[name].Anchored = false
		end
	end
	for name, hostName in RIDERS do
		if not gone[name] and not gone[hostName] then
			parts[name].Anchored = false
		end
	end
	for _, name in BODY do
		if gone[name] then
			continue
		end
		local part = parts[name]
		part.AssemblyLinearVelocity = velocity + omega:Cross(part.Position - pivot)
		part.AssemblyAngularVelocity = omega
	end
	return created
end

-- Remove the joints and put every part back to an anchored, non-colliding presentation part.
function Ragdoll.stop(parts: { [string]: BasePart }, created: { Instance })
	for _, instance in created do
		instance:Destroy()
	end
	for _, part in parts do
		part.Anchored = true
		part.CanCollide = false
		part.Massless = false
		part.CustomPhysicalProperties = nil :: any -- nil restores the default; the type definitions do not allow it
		part.AssemblyLinearVelocity = Vector3.zero
		part.AssemblyAngularVelocity = Vector3.zero
	end
end

-- Pelvis position and the fastest speed among the main parts, for the Controller to judge "lying still".
function Ragdoll.sample(parts: { [string]: BasePart }): (Vector3, number)
	local speed = 0
	for _, name in { "Pelvis", "Torso", "Head" } do
		-- A broken (anchored, excluded) head reads 0 and does not hold the body awake.
		speed = math.max(speed, parts[name].AssemblyLinearVelocity.Magnitude)
	end
	return parts.Pelvis.Position, speed
end

return Ragdoll
