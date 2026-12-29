--!strict
-- Graybox robot presentation. Every limb is an anchored, non-colliding, non-queryable primitive posed each
-- frame from Controller state, so the gait never fights the movement owner: collision is the logical body
-- cylinder in Controller, drawn here only as an optional debug outline.
--
-- Upright and Stumble: pelvis over the support height, torso pitched toward the lean, legs solved with
-- two-bone IK to the simulated foot contacts, arms pumping with the stride and reaching out to balance against the lean (ArmBalance).
-- Arms: shoulder, elbow and wrist joints (drawn as small caps) with a hand at the end (ArmChain).
-- Fallen: a physics ragdoll (Ragdoll.luau) launched from the pose the robot was in, so the fall continues the stumble.
-- The Controller follows the ragdoll through feedRagdoll. GettingUp: the ragdoll is frozen and blended to a
-- standing pose. If Tuning.Ragdoll.Enabled is false, or building the ragdoll fails, the old kinematic fall pose
-- (the upright pose rotated about the support point) is used instead.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("ShearForce")
local Tuning = require(Shared:WaitForChild("Tuning"))
local Controller = require(Shared:WaitForChild("Controller"))
local Posture = require(Shared:WaitForChild("Posture"))
local Legs = require(Shared:WaitForChild("Legs"))
local ArmChain = require(Shared:WaitForChild("ArmChain"))
local ArmBalance = require(Shared:WaitForChild("ArmBalance"))
local RobotR15 = require(Shared:WaitForChild("RobotR15"))
local Pickups = require(Shared:WaitForChild("Pickups"))
local Swing = require(Shared:WaitForChild("Swing"))
local FighterBody = require(Shared:WaitForChild("FighterBody"))
local Ragdoll = require(script.Parent:WaitForChild("Ragdoll"))

local Rig = Tuning.Rig
local MODEL_NAME = "ShearForceRobot" -- the code-built primitive robot: now only the look the R15 rig is built from
local R15_NAME = RobotR15.NAME
local UP = Vector3.new(0, 1, 0)

local RobotView = {}
RobotView.__index = RobotView

export type RobotView = typeof(setmetatable(
	{} :: {
		model: Model,
		root: BasePart, -- the R15 HumanoidRootPart, carried with the pelvis (anchored, invisible)
		frames: { [string]: CFrame }, -- pose frame -> part frame, for the parts whose axes differ (the legs)
		parts: { [string]: BasePart }, -- by pose name (Pelvis, Torso, LeftThigh ...): the R15 part each pose drives
		order: { BasePart },
		names: { string },
		collider: BasePart,
		phase: number,
		ragdoll: { Instance }?, -- the constraints and welds Ragdoll.start created, while the ragdoll is active
		getUpFrom: { [string]: CFrame }?, -- ragdoll pose frozen at the start of a get-up
		posture: Posture.State, -- smoothed neck and waist angles that follow the camera aim
		arms: ArmBalance.State, -- spring state of the arms' balance reaction
		armPose: ArmBalance.Pose, -- the arm angles drawn this frame (frozen while the robot is down)
		leanView: Vector3, -- body lean low-passed for drawing
		pushOff: Vector3, -- lean into the current acceleration (push-off and braking), smoothed; visual only
		swordGrip: CFrame?, -- Pass 3: while swinging, the held sword's grip point with the sword's own axes
		armReachShort: number, -- studs the drawn holding arm fell short of the swing's wrist this frame (0 when reached)
		-- Phase 4: broken regions' parts are hidden (Transparency 1) and left out of the ragdoll.
		hidden: { [string]: boolean }, -- pose names hidden now
		baseTransparency: { [string]: number },
		brokenKey: string, -- the broken regions last applied, to change parts only when they change
		-- Pass 4 Phase 4: a short colour flash on a struck region (RobotView.flashRegion), faded back over `flashTotal`.
		flashParts: { string },
		flashColor: Color3,
		flashLeft: number,
		flashTotal: number,
		flashBase: { [string]: Color3 },
		-- Pass 4 Phase 9: the holding arm's recoil after a rock broke the preparation (RobotView.jolt), decaying over joltTotal.
		joltLeft: number,
		joltTotal: number,
		-- Pass 4 Phase 10: the two-handed shove (RobotView.push), drawn over pushTotal seconds.
		pushLeft: number,
		pushTotal: number,
	},
	RobotView
))

local BODY_COLOR = Color3.fromRGB(196, 200, 206)
local LIMB_COLOR = Color3.fromRGB(120, 126, 136)
local JOINT_TRANSPARENCY = 0.5
local ACCENT_LEFT = Color3.fromRGB(70, 140, 220)
local ACCENT_RIGHT = Color3.fromRGB(230, 120, 60)
-- Phase 4: the pose parts a broken region takes away. The shoulder ball stays as the stump; a lost torso is not
-- hidden (it ends the attempt: the robot goes down).
local REGION_PARTS: { [string]: { string } } = {
	Head = { "Head", "Visor" },
	Torso = {},
	LeftArm = { "LeftUpperArm", "LeftForeArm", "LeftHand", "LeftElbow", "LeftWrist" },
	RightArm = { "RightUpperArm", "RightForeArm", "RightHand", "RightElbow", "RightWrist" },
	LeftLeg = { "LeftThigh", "LeftShin", "LeftFoot" },
	RightLeg = { "RightThigh", "RightShin", "RightFoot" },
}

local function makePart(model: Model, name: string, size: Vector3, color: Color3, shape: Enum.PartType?): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Size = size
	part.Color = color
	part.Material = Enum.Material.SmoothPlastic
	if color == LIMB_COLOR and (shape == Enum.PartType.Ball or name == "Pelvis") then
		part.Transparency = JOINT_TRANSPARENCY -- the grey joints (and pelvis) are half see-through; the legs are solid
	end
	part.Shape = shape or Enum.PartType.Block
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.Parent = model
	return part
end

RobotView.MODEL_NAME = MODEL_NAME

local LOCAL_ATTRIBUTE = "ShearForceLocal" -- set on the client's own working copy of the robot
local REPLICATION_WAIT = 10 -- seconds to wait for the Workspace robot to arrive before building one

-- Pose name (what uprightPose and Ragdoll call each part) -> the R15 part that carries it.
local R15_PART: { [string]: string } = { Pelvis = "LowerTorso", Torso = "UpperTorso", Head = "Head", Visor = "Visor" }
-- The pose names whose part runs along a different axis in R15 (legs: Y, where the pose's run along Z).
local FRAMES: { [string]: CFrame } = {}
for _, side in { "Left", "Right" } do
	R15_PART[side .. "UpperArm"] = side .. "UpperArm"
	R15_PART[side .. "ForeArm"] = side .. "LowerArm"
	R15_PART[side .. "Hand"] = side .. "Hand"
	R15_PART[side .. "Shoulder"] = side .. "ShoulderBall"
	R15_PART[side .. "Elbow"] = side .. "ElbowBall"
	R15_PART[side .. "Wrist"] = side .. "WristBall"
	R15_PART[side .. "Thigh"] = side .. "UpperLeg"
	R15_PART[side .. "Shin"] = side .. "LowerLeg"
	R15_PART[side .. "Foot"] = side .. "Foot"
	FRAMES[side .. "Thigh"] = RobotR15.LEG_FRAME
	FRAMES[side .. "Shin"] = RobotR15.LEG_FRAME
end
local KEPT_ATTACHMENTS =
	{ "HatAttachment", "HairAttachment", "FaceFrontAttachment", "FaceCenterAttachment", "BodyFrontAttachment", "BodyBackAttachment" }

-- Build the robot model (every limb a primitive part, all anchored and non-colliding) into `parent`. This is how the
-- robot gets into the place in Edit mode; at runtime the one already in the Workspace is used (RobotView.new).
function RobotView.build(parent: Instance): Model
	local model = Instance.new("Model")
	model.Name = MODEL_NAME
	-- The prototype has no Roblox Character to provide a streaming focus.
	model.ModelStreamingMode = Enum.ModelStreamingMode.Persistent
	local parts: { [string]: BasePart } = {}
	local thick = Rig.LegThickness
	parts.Pelvis = makePart(model, "Pelvis", Rig.PelvisSize, LIMB_COLOR)
	parts.Torso = makePart(model, "Torso", Rig.TorsoSize, BODY_COLOR)
	parts.Head = makePart(model, "Head", Rig.HeadSize, BODY_COLOR)
	parts.Visor = makePart(model, "Visor", Vector3.new(Rig.HeadSize.X * 0.8, 0.25, 0.1), Color3.fromRGB(40, 220, 255))
	parts.Visor.Material = Enum.Material.Neon
	for _, side in { "Left", "Right" } do
		local color = if side == "Left" then ACCENT_LEFT else ACCENT_RIGHT
		local armThick = Rig.ArmThickness
		makePart(model, side .. "UpperArm", Vector3.new(armThick, Rig.UpperArmLength, armThick), color)
		makePart(model, side .. "ForeArm", Vector3.new(armThick, Rig.ForeArmLength, armThick), color)
		for _, joint in { "Shoulder", "Elbow" } do
			local size = Vector3.new(Rig.JointSize, Rig.JointSize, Rig.JointSize)
			makePart(model, side .. joint, size, LIMB_COLOR, Enum.PartType.Ball)
		end
		local wristSize = Vector3.new(Rig.WristSize, Rig.WristSize, Rig.WristSize)
		makePart(model, side .. "Wrist", wristSize, LIMB_COLOR, Enum.PartType.Ball)
		local hand = makePart(model, side .. "Hand", Rig.HandSize, color)
		-- One grip transform per hand: the palm centre. Read it with RobotView.getGrip (it follows the ragdoll too).
		local grip = Instance.new("Attachment")
		grip.Name = "Grip"
		grip.Position = Tuning.Arm.GripOffset
		grip.Parent = hand
		makePart(model, side .. "Thigh", Vector3.new(thick, thick, Rig.ThighLength), LIMB_COLOR)
		makePart(model, side .. "Shin", Vector3.new(thick, thick, Rig.ShinLength), LIMB_COLOR)
		makePart(model, side .. "Foot", Rig.FootSize, color)
	end
	local collider: BasePart = makePart(
		model,
		"BodyCollider",
		Vector3.new(Rig.BodyHeight - Rig.BodyClearance, Rig.BodyRadius * 2, Rig.BodyRadius * 2),
		Color3.fromRGB(255, 60, 60),
		Enum.PartType.Cylinder
	)
	collider.Transparency = 1
	model.PrimaryPart = parts.Pelvis
	model.Parent = parent
	return model
end

-- The R15 part for every pose name, or nil and the name of the first R15 part missing.
local function collectParts(model: Instance): ({ [string]: BasePart }?, string)
	local parts: { [string]: BasePart } = {}
	for poseName, r15Name in R15_PART do
		local part = model:FindFirstChild(r15Name)
		if part == nil or not part:IsA("BasePart") then
			return nil, r15Name
		end
		parts[poseName] = part
	end
	return parts, ""
end

local function isLeftover(descendant: Instance): boolean
	if descendant:IsA("WeldConstraint") or descendant:IsA("HingeConstraint") then
		return true -- decoration welds (posed individually here) and an earlier ragdoll's joints
	end
	if descendant:IsA("BallSocketConstraint") then
		return descendant.Name ~= "BallSocketConstraint" -- the rig's own (disabled, unnamed) sockets stay
	end
	if descendant:IsA("Attachment") then
		local keep = string.find(descendant.Name, "RigAttachment", 1, true) ~= nil
			or string.find(descendant.Name, "GripAttachment", 1, true) ~= nil
			or table.find(KEPT_ATTACHMENTS, descendant.Name) ~= nil
		return not keep
	end
	return false
end

-- The robot is the R15 rig saved in the Workspace (RobotR15): the one in the place is the one used, and it is only
-- built fresh (with a warning) if it is missing or incomplete. The saved model is server-owned, so its parts cannot be
-- simulated from here (a ragdoll needs physics the client owns): the client makes a local clone of it, uses that, and
-- removes the original from its own view (the server and other clients still have it). A restarted script finds that
-- local clone, marked LOCAL_ATTRIBUTE, and keeps using it. The rig's Humanoid and joints stay in the model but do
-- nothing: every part is anchored and posed from the simulation, the AnimationConstraints are disabled, and the state
-- machine is off. Leftovers of an earlier ragdoll are cleared and every part is put back to anchored and
-- non-colliding, so a restarted script always begins from a clean robot.
-- Pass 4: the saved rig, taken out of this client's Workspace by the first keyed view (the duel draws two robots, each
-- a clone of it).
local cachedTemplate: Instance? = nil

local function isComplete(model: Instance): boolean
	return collectParts(model) ~= nil and model:FindFirstChild("HumanoidRootPart") ~= nil
end

-- The working copy for `key` (named "<rig>_<key>", attribute LOCAL_ATTRIBUTE = key): the one a restarted script left,
-- or a fresh clone of the saved rig. nil when there is nothing to clone from.
local function keyedModel(key: string): Model?
	local name = R15_NAME .. "_" .. key
	local existing = workspace:FindFirstChild(name)
	if existing ~= nil then
		if existing:IsA("Model") and existing:GetAttribute(LOCAL_ATTRIBUTE) == key and isComplete(existing) then
			return existing
		end
		existing:Destroy()
	end
	local template = cachedTemplate
	if template == nil then
		local found = workspace:WaitForChild(R15_NAME, REPLICATION_WAIT)
		if found ~= nil and found:GetAttribute(LOCAL_ATTRIBUTE) == nil then
			for _, partName in R15_PART do
				found:WaitForChild(partName, REPLICATION_WAIT)
			end
			found:WaitForChild("HumanoidRootPart", REPLICATION_WAIT)
			if isComplete(found) then
				template = found
				cachedTemplate = found
				found.Parent = nil -- local to this client: only the keyed copies are drawn here
			end
		end
	end
	if template == nil then
		-- A restarted script: the saved rig already left this client's Workspace. Copy another fighter's working copy.
		for _, child in workspace:GetChildren() do
			if child:IsA("Model") and typeof(child:GetAttribute(LOCAL_ATTRIBUTE)) == "string" and isComplete(child) then
				template = child
				break
			end
		end
	end
	if template == nil then
		return nil
	end
	local copy = template:Clone() :: Model
	copy.Name = name
	copy:SetAttribute(LOCAL_ATTRIBUTE, key)
	copy.Parent = workspace
	return copy
end

-- `key` (Pass 4) gives this view its own working copy, so one client can draw several robots; without it the client's
-- single robot is used as before.
function RobotView.new(key: string?): RobotView
	local model: Model? = nil
	local parts: { [string]: BasePart }? = nil
	local found: any = nil
	if key ~= nil then
		model = keyedModel(key)
		if model ~= nil then
			parts = (collectParts(model))
		end
	else
		-- The server's copy replicates to the client a moment after the scripts start: wait for it and its parts.
		found = workspace:WaitForChild(R15_NAME, REPLICATION_WAIT)
		if found ~= nil then
			for _, name in R15_PART do
				found:WaitForChild(name, REPLICATION_WAIT)
			end
			found:WaitForChild("HumanoidRootPart", REPLICATION_WAIT)
		end
	end
	if found ~= nil then
		local missing: string
		parts, missing = collectParts(found)
		if parts == nil or found:FindFirstChild("HumanoidRootPart") == nil then
			warn(`[ShearForce] {R15_NAME} in the Workspace has no part {missing}; building a fresh one`)
			found:Destroy()
			parts = nil
		elseif found:GetAttribute(LOCAL_ATTRIBUTE) then
			model = found :: Model
		else
			local copy = found:Clone()
			copy:SetAttribute(LOCAL_ATTRIBUTE, true)
			found:Destroy() -- local to this client: the template stays in the place and on the server
			copy.Parent = workspace
			model = copy
			parts = (collectParts(copy))
		end
	else
		warn(`[ShearForce] {R15_NAME} is missing from the Workspace; built one. Save the place to keep it.`)
	end
	-- The code-built primitive robot of earlier versions is not used: hide it here, and borrow its look if the R15 rig
	-- has to be built.
	local oldRobot = workspace:FindFirstChild(MODEL_NAME)
	if model ~= nil and parts == nil then
		model:Destroy()
		model = nil
	end
	if model == nil or parts == nil then
		local lookFrom: Model? = if oldRobot and oldRobot:IsA("Model") then oldRobot else nil
		local temporary: Model? = nil
		if lookFrom == nil then
			temporary = RobotView.build(workspace)
			lookFrom = temporary
		end
		local built = RobotR15.build(lookFrom, workspace, Vector3.zero)
		if temporary then
			temporary:Destroy()
		end
		if key ~= nil then
			built.Name = R15_NAME .. "_" .. key
			built:SetAttribute(LOCAL_ATTRIBUTE, key)
		else
			built:SetAttribute(LOCAL_ATTRIBUTE, true)
		end
		model = built
		parts = (collectParts(built))
	end
	if oldRobot ~= nil then
		oldRobot:Destroy()
	end
	local robotModel = model :: Model
	local robotParts = parts :: { [string]: BasePart }
	for _, descendant in robotModel:GetDescendants() do
		if isLeftover(descendant) then
			descendant:Destroy()
		elseif descendant:IsA("AnimationConstraint") then
			descendant.Enabled = false -- the pose is set from outside; these must not hold an unanchored ragdoll rigid
		end
	end
	local root = robotModel:FindFirstChild("HumanoidRootPart") :: BasePart
	for _, part in robotModel:GetDescendants() do
		if part:IsA("BasePart") then
			part.Anchored = true
			part.CanCollide = false
			part.CanQuery = false
			part.CanTouch = false
			part.Massless = false
		end
	end
	local humanoid = robotModel:FindFirstChildOfClass("Humanoid")
	if humanoid ~= nil then
		humanoid.EvaluateStateMachine = false -- the simulation moves the body, not the Humanoid
		humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
		humanoid.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff
	end
	robotModel.PrimaryPart = root

	-- The debug outline of the logical body (a cylinder), not part of the R15 rig.
	local colliderPart: BasePart
	local existing = robotModel:FindFirstChild("BodyCollider")
	if existing ~= nil and existing:IsA("BasePart") then
		colliderPart = existing
	else
		colliderPart = makePart(
			robotModel,
			"BodyCollider",
			Vector3.new(Rig.BodyHeight - Rig.BodyClearance, Rig.BodyRadius * 2, Rig.BodyRadius * 2),
			Color3.fromRGB(255, 60, 60),
			Enum.PartType.Cylinder
		)
		colliderPart.Transparency = 1
	end
	robotParts.BodyCollider = colliderPart

	local names = {}
	local order = {}
	local baseTransparency: { [string]: number } = {}
	for name, part in robotParts do
		table.insert(names, name)
		table.insert(order, part)
		baseTransparency[name] = part.Transparency
	end
	return setmetatable({
		model = robotModel,
		root = root,
		frames = FRAMES,
		parts = robotParts,
		order = order,
		names = names,
		collider = colliderPart,
		phase = 0,
		ragdoll = nil,
		getUpFrom = nil,
		posture = Posture.new(),
		arms = ArmBalance.new(),
		armPose = ArmBalance.rest(),
		leanView = Vector3.zero,
		pushOff = Vector3.zero,
		swordGrip = nil,
		armReachShort = 0,
		hidden = {},
		baseTransparency = baseTransparency,
		brokenKey = "",
		flashParts = {},
		flashColor = Color3.new(1, 1, 1),
		flashLeft = 0,
		flashTotal = 0.4,
		flashBase = {},
		joltLeft = 0,
		joltTotal = 0.35,
		pushLeft = 0,
		pushTotal = 0.3,
	}, RobotView)
end

-- Phase 4: hide the parts of every broken region (by region ID: Head, LeftArm ...) and show the rest again. Cheap
-- when nothing changed: call it every frame.
function RobotView.setBroken(self: RobotView, broken: { [string]: boolean })
	local regions = {}
	for region, isBroken in broken do
		if isBroken then
			table.insert(regions, region)
		end
	end
	table.sort(regions)
	local key = table.concat(regions, ",")
	if key == self.brokenKey then
		return
	end
	self.brokenKey = key
	table.clear(self.hidden)
	for _, region in regions do
		local names = REGION_PARTS[region]
		if names then
			for _, name in names do
				self.hidden[name] = true
			end
		end
	end
	for name, part in self.parts do
		if name ~= "BodyCollider" then
			part.Transparency = if self.hidden[name] then 1 else self.baseTransparency[name]
		end
	end
end

-- Pass 4 Phase 4: the pose parts a flash tints for each region (the torso has none in REGION_PARTS, so it names its own).
local FLASH_PARTS: { [string]: { string } } = {
	Head = { "Head" },
	Torso = { "Torso" },
	LeftArm = REGION_PARTS.LeftArm,
	RightArm = REGION_PARTS.RightArm,
	LeftLeg = REGION_PARTS.LeftLeg,
	RightLeg = REGION_PARTS.RightLeg,
}

local function endFlash(self: RobotView)
	for name, color in self.flashBase do
		local part = self.parts[name]
		if part then
			part.Color = color
		end
	end
	table.clear(self.flashBase)
	self.flashLeft = 0
end

-- Flash a struck region's parts in `color`, fading back over `seconds`. A new flash replaces the one in force.
function RobotView.flashRegion(self: RobotView, region: string, color: Color3, seconds: number)
	local names = FLASH_PARTS[region]
	if names == nil then
		return
	end
	endFlash(self)
	self.flashParts, self.flashColor, self.flashLeft, self.flashTotal = names, color, seconds, seconds
	for _, name in names do
		local part = self.parts[name]
		if part then
			self.flashBase[name] = part.Color
		end
	end
end

-- Pass 4 Phase 9: a rock knocked the sword arm: the holding arm (`side` -1 the left, else the right) recoils back and up
-- with a short shake while its swing pose is drawn (the interrupted Recovery), and flashes pale. Decays over 0.35 s.
function RobotView.jolt(self: RobotView, side: number)
	self.joltLeft, self.joltTotal = 0.35, 0.35
	self:flashRegion(if side < 0 then "LeftArm" else "RightArm", Color3.fromRGB(235, 245, 255), 0.35)
end

-- Pass 4 Phase 10: a shove. Both hands thrust forward from the shoulders and come back (a short push pose over 0.3 s). It
-- is drawn over the carry pose, with or without an item in hand (the item stays in the hand and goes with it).
function RobotView.push(self: RobotView)
	self.pushLeft, self.pushTotal = 0.3, 0.3
end

-- Drop any active flash and restore the parts' own colours (a hidden or reassigned view never carries a tint).
function RobotView.clearFlash(self: RobotView)
	endFlash(self)
	self.joltLeft, self.pushLeft = 0, 0 -- a recoil or push never carries to a reassigned or hidden view
end

-- Fade the flash toward the parts' own colours (called once a frame).
local function stepFlash(self: RobotView, dt: number)
	if self.flashLeft <= 0 then
		return
	end
	self.flashLeft -= dt
	if self.flashLeft <= 0 then
		endFlash(self)
		return
	end
	local u = self.flashLeft / self.flashTotal
	for name, base in self.flashBase do
		local part = self.parts[name]
		if part then
			part.Color = base:Lerp(self.flashColor, u)
		end
	end
end

function RobotView.setColliderVisible(self: RobotView, visible: boolean)
	self.collider.Transparency = if visible then 0.75 else 1
end

-- CFrame for a box of length along its Z axis spanning a to b.
local function segment(a: Vector3, b: Vector3, forwardHint: Vector3): CFrame
	local mid = (a + b) * 0.5
	local direction = b - a
	if direction.Magnitude < 1e-4 then
		return CFrame.new(mid)
	end
	local up = forwardHint
	if math.abs(direction.Unit:Dot(up)) > 0.99 then
		up = UP
	end
	return CFrame.lookAt(mid, b, up)
end

-- Overrides while falling, so the stumble pose fades out instead of snapping: torso pitch (radians about
-- tiltAxis), crouch (studs) and the arm pose.
type PoseOptions = {
	tilt: number?,
	tiltAxis: Vector3?,
	crouch: number?,
	arms: ArmBalance.Pose?,
	facing: Vector3?,
	posture: Posture.State?,
}

-- Upright pose in world space for a body at `base` (support point) with optional overrides.
local function uprightPose(
	self: RobotView,
	state: Controller.State,
	base: Vector3,
	feetWorld: { Vector3 }?,
	options: PoseOptions?,
	swing: Swing.Pose? -- upright only: the torso blends toward the swing's combat torso by its weight
): { [string]: CFrame }
	local facing = if options and options.facing then options.facing else state.facing
	local right = Vector3.new(-facing.Z, 0, facing.X)
	local lean = if options == nil then self.leanView + self.pushOff else state.lean
	if swing ~= nil then
		lean = lean:Lerp(FighterBody.leanOf(state), math.clamp(swing.weight, 0, 1))
	end
	local leanMagnitude = lean.Magnitude
	local tiltAxis = if leanMagnitude > 1e-4 then UP:Cross(lean.Unit) else right
	local tilt = math.min(leanMagnitude * Tuning.Balance.TorsoPitchPerLean, 1.2)
	-- The crouch the simulation's stance frame needs (so every planted foot is in reach), plus the stumble crouch.
	local crouch = Rig.StumbleCrouch * state.stumbleBlend
	if options == nil then
		crouch += state.crouch
	end
	if options then
		tiltAxis = options.tiltAxis or tiltAxis
		tilt = options.tilt or tilt
		crouch = options.crouch or crouch
	end
	local pelvisPos = base + UP * (Rig.HipHeight - crouch)
	local heading = CFrame.lookAt(pelvisPos, pelvisPos + facing)
	local tiltRotation = CFrame.fromAxisAngle(tiltAxis, tilt)
	-- Turning body language (upright and stumbling only): the whole body banks into the turn, the torso twists
	-- toward it and the head leads further, so the pelvis (the facing) visibly lags behind where the robot looks.
	local bank, twist, headTwist = 0, 0, 0
	if options == nil then
		local movement = Tuning.Movement
		bank = state.bank
		twist = math.clamp(state.turnRate * movement.TorsoTwistPerTurnRate, -movement.TwistMax, movement.TwistMax)
		headTwist = math.clamp(state.turnRate * movement.HeadTwistPerTurnRate, -movement.TwistMax, movement.TwistMax)
	end
	-- The pelvis stays level and turns with the facing, so the hips are exactly the stance frame's hip joints; the
	-- torso tilts (the simulation's pendulum on the hips) and banks above it from the waist.
	local yaw = heading - heading.Position
	local pelvis = CFrame.new(pelvisPos) * yaw
	local waist = pelvisPos + UP * (Rig.PelvisSize.Y * 0.5)
	local upper = CFrame.new(waist) * tiltRotation * yaw * CFrame.Angles(0, 0, bank)

	local pose: { [string]: CFrame } = {}
	pose.Pelvis = pelvis
	-- Waist: the torso rotates about a pivot on top of the pelvis (yaw, then forward bend); the shoulders hang
	-- from the torso, while the hips stay on the pelvis. Neck: the head rotates about the top of the torso.
	local posture = if options and options.posture then options.posture else self.posture
	if options and options.posture == nil then
		posture = Posture.new() -- the standing pose a get-up blends toward carries no aim posture
	end
	if swing ~= nil then
		posture = FighterBody.blendPosture(posture, FighterBody.combatPosture(state, swing.forward, swing.pitch), swing.weight)
	end
	pose.Torso = upper * CFrame.Angles(-posture.waistPitch, twist + posture.waistYaw, 0) * CFrame.new(0, Rig.TorsoSize.Y * 0.5, 0)
	local headCFrame = pose.Torso
		* CFrame.new(0, Rig.TorsoSize.Y * 0.5, 0)
		* CFrame.Angles(-posture.neckPitch, headTwist + posture.neckYaw, 0)
		* CFrame.new(0, Rig.HeadSize.Y * 0.5 + 0.05, 0)
	pose.Head = headCFrame
	pose.Visor = headCFrame * CFrame.new(0, 0.1, -Rig.HeadSize.Z * 0.5 - 0.02)

	-- Arms: the balance reaction (ArmBalance) already carries the run swing and the lean response; the chain
	-- shoulder -> upper arm -> elbow -> forearm -> wrist -> hand hangs from the torso.
	local armPoses = if options and options.arms then options.arms else self.armPose
	for _, sideSign in { -1, 1 } do
		local side = if sideSign < 0 then "Left" else "Right"
		local chain = ArmChain.solve(sideSign, if sideSign < 0 then armPoses.Left else armPoses.Right)
		local function place(armSegment: ArmChain.Segment): CFrame
			local rotation = armSegment.rotation
			return pose.Torso * CFrame.fromMatrix(armSegment.position, rotation.x, rotation.y, rotation.z)
		end
		pose[side .. "Shoulder"] = pose.Torso * CFrame.new(chain.shoulder)
		pose[side .. "UpperArm"] = place(chain.upperArm)
		pose[side .. "Elbow"] = pose.Torso * CFrame.new(chain.elbow)
		pose[side .. "ForeArm"] = place(chain.foreArm)
		pose[side .. "Wrist"] = pose.Torso * CFrame.new(chain.wrist)
		pose[side .. "Hand"] = place(chain.hand)
	end

	-- Legs to the foot contacts.
	for index, sideSign in { -1, 1 } do
		local side = if sideSign < 0 then "Left" else "Right"
		local sole = if feetWorld then feetWorld[index] else state.feet[index].position
		-- The same hip joint and leg solution the simulation checks reach with (Legs): a planted foot is drawn where
		-- it is planted, and the knee bends forward and out over it, never across the other leg.
		local hip = Legs.hipJoint(base, facing, sideSign, crouch)
		local footFacing = if options == nil then state.feet[index].facing else facing
		local leg = Legs.solve(hip, sole, facing, footFacing, sideSign)
		sole = leg.sole
		pose[side .. "Thigh"] = segment(hip, leg.knee, facing)
		pose[side .. "Shin"] = segment(leg.knee, leg.ankle, facing)
		local footCenter = sole + UP * (Rig.FootSize.Y * 0.5) + footFacing * Rig.FootForward
		pose[side .. "Foot"] = CFrame.lookAt(footCenter, footCenter + footFacing)
	end

	local colliderBase = base + UP * Rig.BodyClearance
	local colliderLength = Rig.BodyHeight - Rig.BodyClearance
	pose.BodyCollider = CFrame.new(colliderBase + UP * (colliderLength * 0.5)) * CFrame.Angles(0, 0, math.pi / 2)
	return pose
end

local function rotateAbout(pose: { [string]: CFrame }, pivot: Vector3, rotation: CFrame)
	local about = CFrame.new(pivot) * rotation * CFrame.new(-pivot)
	for name, cframe in pose do
		pose[name] = about * cframe
	end
end

-- Pose for Fallen/GettingUp without physics: the upright pose rotated about the support point.
local function kinematicFallPose(self: RobotView, state: Controller.State): { [string]: CFrame }
	local base: Vector3
	local direction: Vector3
	local angle: number
	if state.mode == "Fallen" then
		local fall = state.fall :: Controller.FallState
		base, direction, angle = fall.pivot, fall.direction, fall.angle
	else
		local getUp = state.getUp :: Controller.GetUpState
		local u = math.clamp(getUp.elapsed / Tuning.Fall.GetUpTime, 0, 1)
		local eased = 1 - (1 - u) * (1 - u)
		base, direction, angle = state.position, getUp.direction, getUp.fromAngle * (1 - eased)
	end
	local right = Vector3.new(-direction.Z, 0, direction.X)
	local fall = state.fall :: Controller.FallState
	-- Carry the stumble over: the feet stay where they were, and the torso pitch and crouch fade out
	-- as the body rotates (torso pitch + body angle stays continuous until the body passes the entry pitch).
	local fade = if fall.entryTilt > 1e-3 and state.mode == "Fallen" then math.clamp(1 - angle / fall.entryTilt, 0, 1) else 0
	local stanceOffsets = { -right * Rig.StanceHalfWidth, right * Rig.StanceHalfWidth }
	local blend = 0
	if state.mode == "GettingUp" then
		local getUp = state.getUp :: Controller.GetUpState
		local u = math.clamp(getUp.elapsed / Tuning.Fall.GetUpTime, 0, 1)
		blend = 1 - (1 - u) * (1 - u)
	end
	local feetWorld = {}
	for index = 1, 2 do
		feetWorld[index] = base + fall.footOffsets[index]:Lerp(stanceOffsets[index], blend)
	end
	-- The aim posture (frozen when the fall began) fades out with the body angle, so the fall starts from the
	-- bent-over pose the robot was standing in and stays connected.
	local posture = Posture.scaled(self.posture, if state.mode == "Fallen" then math.clamp(1 - angle / 0.6, 0, 1) else 0)
	local pose = uprightPose(self, state, base, feetWorld, {
		posture = posture,
		tilt = fall.entryTilt * fade,
		tiltAxis = -right,
		crouch = if fall.entryStumble then 0.25 * fade else 0,
		-- The arms hold the pose they were in and relax as the body goes down.
		arms = if state.mode == "Fallen"
			then ArmBalance.lerp(ArmBalance.rest(), self.armPose, math.clamp(1 - angle / 0.6, 0, 1))
			else ArmBalance.rest(),
	})
	-- Lift the pivot slightly as the body goes flat so limbs rest on the surface rather than in it.
	local lift = math.sin(angle) * (Rig.TorsoSize.Z * 0.5)
	rotateAbout(pose, base, CFrame.fromAxisAngle(right, -angle))
	for name, cframe in pose do
		pose[name] = cframe + UP * lift
	end
	return pose
end

-- Standing pose a get-up blends toward: feet in a neat stance under the (moving) get-up position.
local function standingPose(self: RobotView, state: Controller.State): { [string]: CFrame }
	local getUp = state.getUp :: Controller.GetUpState
	local base = state.position
	local right = Vector3.new(-getUp.direction.Z, 0, getUp.direction.X)
	local feetWorld = {
		base - right * Rig.StanceHalfWidth,
		base + right * Rig.StanceHalfWidth,
	}
	return uprightPose(
		self,
		state,
		base,
		feetWorld,
		{ tilt = 0, crouch = 0, arms = ArmBalance.rest(), facing = getUp.direction, posture = Posture.new() }
	)
end

-- What a view draws from: a Controller, or anything with the same three calls (Pass 4: the opponent's replicated pose,
-- or the duel's own predicted robot, whose ragdoll is drawn but not fed back).
export type Source = {
	getState: (any) -> Controller.State,
	attachRagdoll: (any) -> boolean,
	feedRagdoll: (any, Vector3, number) -> (),
}

-- A Source that only shows `getState()`: the ragdoll is drawn, but the state it is drawn from never hears about it.
function RobotView.viewOnly(getState: () -> Controller.State): Source
	return {
		getState = function(_self: any): Controller.State
			return getState()
		end,
		attachRagdoll = function(_self: any): boolean
			return true
		end,
		feedRagdoll = function(_self: any, _position: Vector3, _speed: number) end,
	}
end

-- Pass 4: show or hide the whole robot on this client (an empty duel slot). A hidden view is not posed.
function RobotView.setVisible(self: RobotView, visible: boolean)
	local parent = if visible then workspace else nil
	if not visible then
		endFlash(self)
		self.joltLeft, self.pushLeft = 0, 0
	end
	if self.model.Parent ~= parent then
		if not visible then
			self:endRagdoll(false)
		end
		self.model.Parent = parent
	end
end

function RobotView.isVisible(self: RobotView): boolean
	return self.model.Parent ~= nil
end

-- Pass 4: the visor's colour (each duel slot has its own, so the two fighters differ at a glance).
function RobotView.setVisorColor(self: RobotView, color: Color3)
	local visor: BasePart? = self.parts.Visor
	if visor ~= nil and visor.Color ~= color then
		visor.Color = color
	end
end

-- Turn the robot into a ragdoll, launched from the pose it was just in. Returns false (and leaves the robot as an
-- anchored presentation) if anything fails, so the kinematic fall still works.
function RobotView.beginRagdoll(self: RobotView, controller: Source, state: Controller.State): boolean
	local fall = state.fall :: Controller.FallState
	local ok, created = pcall(function()
		local pose = kinematicFallPose(self, state)
		-- The body goes down with the angular velocity the torso physics measured (about the support point).
		local omega = fall.angularVelocity
		return Ragdoll.start(self.parts, pose, fall.pivot, state.velocity, omega, self.frames, self.hidden)
	end)
	if not ok then
		warn("[ShearForce] ragdoll failed, using the kinematic fall: " .. tostring(created))
		Ragdoll.stop(self.parts, {})
		return false
	end
	self.ragdoll = created :: { Instance }
	self.getUpFrom = nil
	controller:attachRagdoll()
	return true
end

-- Remove the ragdoll. With `freeze`, remember where the parts lay so a get-up can blend from there.
function RobotView.endRagdoll(self: RobotView, freeze: boolean)
	local created = self.ragdoll
	if created == nil then
		return
	end
	local frozen: { [string]: CFrame }? = nil
	if freeze then
		frozen = {}
		for name, part in self.parts do
			(frozen :: { [string]: CFrame })[name] = part.CFrame * (self.frames[name] or CFrame.identity):Inverse()
		end
	end
	Ragdoll.stop(self.parts, created)
	self.ragdoll = nil
	self.getUpFrom = frozen
end

local function armSegment(top: Vector3, bottom: Vector3, reference: Vector3): CFrame
	local axis = top - bottom
	local y = if axis.Magnitude > 1e-6 then axis.Unit else UP
	local x = reference:Cross(y)
	if x.Magnitude < 1e-4 then
		x = UP:Cross(y)
		if x.Magnitude < 1e-4 then
			x = Vector3.new(1, 0, 0)
		end
	end
	return CFrame.fromMatrix((top + bottom) * 0.5, x.Unit, y)
end

-- The hand's grip offset: Tuning.Arm.GripOffset on the right hand, mirrored across the palm on the left.
local function gripOffsetFor(side: string): Vector3
	local offset = Tuning.Arm.GripOffset
	return if side == "Left" then Vector3.new(-offset.X, offset.Y, offset.Z) else offset
end

-- Pass 3: put the holding arm (the right, or Phase 4's left when the right is lost) and the held sword on the swing's
-- attack pose, blended from the carry pose by its weight. The swing's end of the blend is the resolved pose
-- (Swing.solve from FighterBody.combatShoulder): the same hand and sword the sweep sweeps and FighterBody poses, so
-- at weight 1 (the whole active window) they are drawn exactly there, on a torso whose shoulder is that shoulder.
-- Part way, the elbow is solved from the drawn shoulder to the blended wrist; a wrist out of reach there brings the
-- hand and sword in (armReachShort says by how much). The rock recoil (jolt) is presentation on top.
local function applySwing(self: RobotView, pose: { [string]: CFrame }, state: Controller.State, swingPose: Swing.Pose)
	local def = Pickups.findDef(Tuning.Swing.Item)
	if def == nil then
		return
	end
	local side = if swingPose.side < 0 then "Left" else "Right"
	local w = math.clamp(swingPose.weight, 0, 1)
	local gripOffset = CFrame.new(gripOffsetFor(side))
	local carryHand = pose[side .. "Hand"]
	local carryHandGrip = carryHand * gripOffset
	local carrySwordGrip = carryHandGrip * CFrame.fromMatrix(Vector3.zero, def.HoldRight, def.HoldUp)
	local shoulder = pose[side .. "Shoulder"].Position
	local resolved = if swingPose.elbow
		then swingPose
		else Swing.solve(swingPose, FighterBody.combatShoulder(state, swingPose, swingPose.side))
	local swingSwordGrip = CFrame.fromMatrix(resolved.grip, resolved.edge, resolved.blade)
	local swingHandGrip = CFrame.fromMatrix(resolved.grip, resolved.handRight, resolved.handUp)
	local swordGrip = carrySwordGrip:Lerp(swingSwordGrip, w)
	local hand = carryHandGrip:Lerp(swingHandGrip, w) * gripOffset:Inverse()
	local carryWrist = carryHand.Position + carryHand.UpVector * (Rig.HandSize.Y * 0.5)
	local wrist = hand.Position + hand.UpVector * (Rig.HandSize.Y * 0.5)
	-- Between the carry pose and the swing the blended wrist is solved again, so the segments keep their lengths all the
	-- way; the elbow bends from the carry side toward the swing's hint with the weight.
	-- The recoil of a rock hit: the hand is knocked back and up, shaking as it fades; the arm solves to the moved wrist.
	if self.joltLeft > 0 then
		local u = self.joltLeft / self.joltTotal
		local kick = (-swingPose.forward * 0.9 + Vector3.new(0, 0.45, 0)) * u
			+ swingPose.forward:Cross(Vector3.new(0, 1, 0)) * (math.sin(self.joltLeft * 70) * 0.18 * u)
		wrist += kick
		hand += kick
		swordGrip += kick
	end
	local carryBend = pose[side .. "Elbow"].Position - (shoulder + carryWrist) * 0.5
	local pole = Swing.elbowPole(swingPose.forward, swingPose.side, shoulder, wrist)
	local hint = pole
	if w < 1 and carryBend.Magnitude > 1e-4 then
		hint = carryBend.Unit:Lerp(pole.Unit, w)
	end
	local elbow, _, reachedWrist = ArmChain.reachTo(shoulder, wrist, hint)
	local shift = reachedWrist - wrist
	if shift.Magnitude > 1e-6 then
		wrist = reachedWrist
		hand += shift
		swordGrip += shift
	end
	self.swordGrip = swordGrip
	self.armReachShort = shift.Magnitude
	local reference = swingPose.forward
	pose[side .. "UpperArm"] = armSegment(shoulder, elbow, reference)
	pose[side .. "Elbow"] = CFrame.new(elbow)
	pose[side .. "ForeArm"] = armSegment(elbow, wrist, reference)
	pose[side .. "Wrist"] = CFrame.new(wrist)
	pose[side .. "Hand"] = hand
end

-- The push pose: each hand reaches toward `forward` from its shoulder and returns, blended in by the push's own envelope.
local function applyPush(self: RobotView, pose: { [string]: CFrame }, forward: Vector3)
	local fwd = Vector3.new(forward.X, 0, forward.Z)
	if fwd.Magnitude < 1e-4 then
		return
	end
	fwd = fwd.Unit
	local u = 1 - self.pushLeft / self.pushTotal
	local envelope = math.sin(math.pi * math.clamp(u, 0, 1))
	local reach = (Rig.UpperArmLength + Rig.ForeArmLength) * 0.9
	local across = Vector3.new(0, 1, 0):Cross(fwd).Unit
	for _, side in { "Left", "Right" } do
		local sign = if side == "Left" then 1 else -1
		local shoulder = pose[side .. "Shoulder"].Position
		local current = pose[side .. "Wrist"].Position
		local goal = shoulder + fwd * reach + Vector3.new(0, -0.35, 0)
		local wrist = current:Lerp(goal, envelope)
		local elbow, _, reached = ArmChain.reachTo(shoulder, wrist, across * (-sign * 0.8) + Vector3.new(0, -0.6, 0))
		wrist = reached
		local handPose = CFrame.fromMatrix(wrist + fwd * (Rig.HandSize.Y * 0.5), across, -fwd)
		pose[side .. "UpperArm"] = armSegment(shoulder, elbow, fwd)
		pose[side .. "Elbow"] = CFrame.new(elbow)
		pose[side .. "ForeArm"] = armSegment(elbow, wrist, fwd)
		pose[side .. "Wrist"] = CFrame.new(wrist)
		pose[side .. "Hand"] = pose[side .. "Hand"]:Lerp(handPose, envelope)
	end
end

-- The held sword's grip (grip point, sword axes) while a swing poses it this frame, else nil (the item is held at the
-- hand's grip as in Pass 2). The sword's pivot is this * CFrame.new(-GripPoint).
function RobotView.getSwordGrip(self: RobotView): CFrame?
	return self.swordGrip
end

-- `aim` is the camera look direction: its planar yaw and vertical pitch drive the neck and waist.
export type Aim = { direction: Vector3, pitch: number }

-- `swing` (Pass 3) is the sword's attack pose this frame, or nil when no swing is under way. `controller` is the
-- Controller, or (Pass 4) any Source: the duel draws the opponent from replicated poses, and its own predicted robot
-- without feeding the ragdoll back (the server's fall decides where the body lies).
function RobotView.update(self: RobotView, source: Source | Controller.Controller, dt: number, aim: Aim?, swing: Swing.Pose?)
	local controller = source :: Source
	self.swordGrip = nil
	self.armReachShort = 0
	local state = controller:getState()
	local speed = state.velocity.Magnitude
	-- Arm swing phase advances with distance travelled (one cycle per two strides, roughly).
	self.phase = (self.phase + dt * (2 + speed * 0.9)) % (math.pi * 2)

	local mode = state.mode
	if mode == "Fallen" and Tuning.Ragdoll.Enabled then
		if self.ragdoll == nil then
			self:beginRagdoll(controller, state)
		end
		if self.ragdoll ~= nil then
			-- Physics drives the parts; tell the Controller where the pelvis is and how fast the body is moving.
			local position, partSpeed = Ragdoll.sample(self.parts)
			self.root.CFrame = self.parts.Pelvis.CFrame * RobotR15.ROOT_FROM_PELVIS
			controller:feedRagdoll(position, partSpeed)
			local pivot = (state.fall :: Controller.FallState).pivot
			local colliderLength = Rig.BodyHeight - Rig.BodyClearance
			self.collider.CFrame = CFrame.new(pivot + UP * (Rig.BodyClearance + colliderLength * 0.5)) * CFrame.Angles(0, 0, math.pi / 2)
			return
		end
	end

	local pose: { [string]: CFrame }
	if mode == "GettingUp" then
		if self.ragdoll ~= nil then
			self:endRagdoll(true)
		end
		Posture.reset(self.posture) -- standing up starts from a neutral head and torso, and relaxed arms
		ArmBalance.reset(self.arms)
		self.armPose = ArmBalance.rest()
		self.leanView = Vector3.zero
		self.pushOff = Vector3.zero
		local from = self.getUpFrom
		if from ~= nil then
			local getUp = state.getUp :: Controller.GetUpState
			local u = math.clamp(getUp.elapsed / Tuning.Fall.GetUpTime, 0, 1)
			local eased = 1 - (1 - u) * (1 - u)
			pose = standingPose(self, state)
			for name, target in pose do
				local start = from[name]
				if start then
					pose[name] = start:Lerp(target, eased)
				end
			end
		else
			pose = kinematicFallPose(self, state)
		end
	elseif mode == "Fallen" then
		pose = kinematicFallPose(self, state)
	else
		-- Upright or stumbling (including right after a reset): presentation parts again.
		if self.ragdoll ~= nil then
			self:endRagdoll(false)
		end
		self.getUpFrom = nil
		-- Feet are drawn exactly where the simulation planted them: nothing smooths or drags a planted foot, so it
		-- cannot slide. The pelvis leads and settles just low enough for each leg to reach its foot instead.
		local feetWorld = {}
		for index, foot in state.feet do
			feetWorld[index] = foot.position
		end
		-- Lean for drawing: it rises quickly and falls back more slowly, so a trip or a recovery never snaps the
		-- torso or arms. The arms react to it in the robot's own frame.
		local armSettings = Tuning.Arm
		local leanGoal = state.lean
		local sharpness = if leanGoal.Magnitude > self.leanView.Magnitude
			then armSettings.LeanRiseSharpness
			else armSettings.LeanFallSharpness
		self.leanView = self.leanView:Lerp(leanGoal, 1 - math.exp(-sharpness * dt))
		-- Push-off: the torso leans into the body's acceleration (and back when braking), so a start is visible.
		-- The torso leads: it also leans into the direction of travel in proportion to speed, so the body (not the
		-- legs) goes first and the feet follow.
		local pushGoal = state.accel * Tuning.Footing.PushOffLean + state.velocity * (Tuning.Footing.RunLean / Tuning.Movement.SprintSpeed)
		-- Moving or starting backward the torso does not lean back with the motion: it tips a little forward over
		-- the feet reaching behind it, more on the first push than once the backpedal is under way.
		local facingNow = state.facing
		local backSpeed = math.max(0, -state.velocity:Dot(facingNow))
		local backPush = math.max(0, -state.accel:Dot(facingNow))
		if backSpeed > 0.5 or (backPush > 1 and state.velocity:Dot(facingNow) < 0.5) then
			local along = pushGoal:Dot(facingNow)
			local footing = Tuning.Footing
			local forward = footing.BackpedalLean * math.clamp(backSpeed / Tuning.Movement.WalkSpeed, 0, 1)
				+ footing.BackStartLean * math.clamp(backPush / Tuning.Movement.Acceleration, 0, 1)
			pushGoal += facingNow * (math.max(0, -along) + forward)
		end
		self.pushOff = self.pushOff:Lerp(pushGoal, 1 - math.exp(-Tuning.Footing.PushOffSharpness * dt))
		local facing = state.facing
		ArmBalance.step(
			self.arms,
			self.leanView:Dot(facing),
			self.leanView:Dot(Vector3.new(-facing.Z, 0, facing.X)),
			state.stumbleBlend,
			dt
		)
		self.armPose = ArmBalance.pose(self.arms, self.phase, math.clamp(speed / Tuning.Movement.SprintSpeed, 0, 1))
		if aim ~= nil then
			local aimYaw = math.atan2(-aim.direction.X, -aim.direction.Z)
			local facingYaw = math.atan2(-state.facing.X, -state.facing.Z)
			Posture.step(self.posture, aimYaw - facingYaw, aim.pitch, state.stumbleBlend, dt)
		end
		pose = uprightPose(self, state, state.position, feetWorld, nil, swing)
		if swing ~= nil then
			applySwing(self, pose, state, swing)
		end
		if self.pushLeft > 0 and not (swing ~= nil and swing.weight > 0) then -- a posed sword keeps the swing
			applyPush(self, pose, state.facing)
		end
	end

	local cframes = table.create(#self.order)
	for index, name in self.names do
		local posed = pose[name]
		cframes[index] = if posed then posed * (self.frames[name] or CFrame.identity) else self.order[index].CFrame
	end
	workspace:BulkMoveTo(self.order, cframes, Enum.BulkMoveMode.FireCFrameChanged)
	stepFlash(self, dt)
	self.joltLeft = math.max(0, self.joltLeft - dt)
	self.pushLeft = math.max(0, self.pushLeft - dt)
	self.root.CFrame = pose.Pelvis * RobotR15.ROOT_FROM_PELVIS
end

-- World transform of a hand's grip (the palm centre): the rig's <Side>GripAttachment, or, if the rig has none, the
-- same offset (Tuning.Arm.GripOffset) from the hand as posed this frame. It follows the ragdoll too. side is "Left"
-- or "Right".
function RobotView.getGrip(self: RobotView, side: string): CFrame
	local hand = self.parts[side .. "Hand"]
	local grip = hand:FindFirstChild(side .. "GripAttachment")
	if grip ~= nil and grip:IsA("Attachment") then
		return grip.WorldCFrame
	end
	return hand.CFrame * CFrame.new(gripOffsetFor(side))
end

-- The head as posed this frame (the first-person eye).
function RobotView.getHead(self: RobotView): CFrame
	return self.parts.Head.CFrame
end

-- Hide the head and visor from this client only (first person), or show them again.
function RobotView.setHeadHidden(self: RobotView, hidden: boolean)
	local modifier = if hidden then 1 else 0
	for _, name in { "Head", "Visor" } do
		local part: BasePart? = self.parts[name]
		if part ~= nil and part.LocalTransparencyModifier ~= modifier then
			part.LocalTransparencyModifier = modifier
			for _, descendant in part:GetDescendants() do
				if descendant:IsA("Decal") then
					descendant.LocalTransparencyModifier = modifier
				end
			end
		end
	end
end

-- Tearing the view down takes apart a live ragdoll, shows the head again, and leaves the client's working copy where
-- it is: a restarted script finds it again (the saved robot in the place is never touched from here).
function RobotView.destroy(self: RobotView)
	self:setHeadHidden(false)
	self:endRagdoll(false)
end

return RobotView
