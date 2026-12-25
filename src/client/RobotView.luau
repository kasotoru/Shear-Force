--!strict
-- Graybox robot presentation. Every limb is an anchored, non-colliding, non-queryable primitive posed each
-- frame from Controller state, so the gait never fights the movement owner: collision is the logical body
-- cylinder in Controller, drawn here only as an optional debug outline.
--
-- Upright and Stumble: pelvis over the support height, torso pitched toward the lean, legs solved with
-- two-bone IK to the simulated foot contacts, arms counter-swinging (and flailing out while stumbling).
-- Arms have two joints each: a shoulder (torso to upper arm) and an elbow (upper arm to forearm), drawn as
-- small joint caps.
-- Fallen: a physics ragdoll (Ragdoll.luau) launched from the pose the robot was in, so the fall continues the stumble.
-- The Controller follows the ragdoll through feedRagdoll. GettingUp: the ragdoll is frozen and blended to a
-- standing pose. If Tuning.Ragdoll.Enabled is false, or building the ragdoll fails, the old kinematic fall pose
-- (the upright pose rotated about the support point) is used instead.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("ShearForce")
local Tuning = require(Shared:WaitForChild("Tuning"))
local Controller = require(Shared:WaitForChild("Controller"))
local Ragdoll = require(script.Parent:WaitForChild("Ragdoll"))

local Rig = Tuning.Rig
local MODEL_NAME = "ShearForceRobot"
local UP = Vector3.new(0, 1, 0)

local RobotView = {}
RobotView.__index = RobotView

export type RobotView = typeof(setmetatable(
	{} :: {
		model: Model,
		parts: { [string]: BasePart },
		order: { BasePart },
		names: { string },
		collider: BasePart,
		phase: number,
		ragdoll: { Instance }?, -- the constraints and welds Ragdoll.start created, while the ragdoll is active
		getUpFrom: { [string]: CFrame }?, -- ragdoll pose frozen at the start of a get-up
		smoothFeet: { Vector3 }?, -- low-passed foot contacts used for drawing
	},
	RobotView
))

local BODY_COLOR = Color3.fromRGB(196, 200, 206)
local LIMB_COLOR = Color3.fromRGB(120, 126, 136)
local JOINT_TRANSPARENCY = 0.5
local FOOT_SMOOTHING = 26 -- 1/s
local ACCENT_LEFT = Color3.fromRGB(70, 140, 220)
local ACCENT_RIGHT = Color3.fromRGB(230, 120, 60)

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

function RobotView.removeStale()
	local stale = workspace:FindFirstChild(MODEL_NAME)
	if stale then
		stale:Destroy()
	end
end

function RobotView.new(): RobotView
	RobotView.removeStale()
	local model = Instance.new("Model")
	model.Name = MODEL_NAME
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
		parts[side .. "UpperArm"] = makePart(model, side .. "UpperArm", Vector3.new(armThick, Rig.UpperArmLength, armThick), color)
		parts[side .. "ForeArm"] = makePart(model, side .. "ForeArm", Vector3.new(armThick, Rig.ForeArmLength, armThick), color)
		for _, joint in { "Shoulder", "Elbow" } do
			local size = Vector3.new(Rig.JointSize, Rig.JointSize, Rig.JointSize)
			parts[side .. joint] = makePart(model, side .. joint, size, LIMB_COLOR, Enum.PartType.Ball)
		end
		parts[side .. "Thigh"] = makePart(model, side .. "Thigh", Vector3.new(thick, thick, Rig.ThighLength), LIMB_COLOR)
		parts[side .. "Shin"] = makePart(model, side .. "Shin", Vector3.new(thick, thick, Rig.ShinLength), LIMB_COLOR)
		parts[side .. "Foot"] = makePart(model, side .. "Foot", Rig.FootSize, color)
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
	model.Parent = workspace

	local names = {}
	local order = {}
	for name, part in parts do
		table.insert(names, name)
		table.insert(order, part)
	end
	table.insert(names, "BodyCollider")
	table.insert(order, collider)
	return setmetatable({
		model = model,
		parts = parts,
		order = order,
		names = names,
		collider = collider,
		phase = 0,
		ragdoll = nil,
		getUpFrom = nil,
	}, RobotView)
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

-- Two-bone IK: knee position for a leg from hip to ankle bending toward `bend`.
local function solveKnee(hip: Vector3, ankle: Vector3, bend: Vector3): Vector3
	local a, b = Rig.ThighLength, Rig.ShinLength
	local toAnkle = ankle - hip
	local d = math.clamp(toAnkle.Magnitude, 1e-3, a + b - 1e-3)
	local dir = toAnkle.Unit
	local along = (a * a - b * b + d * d) / (2 * d)
	local height = math.sqrt(math.max(0, a * a - along * along))
	local perpendicular = bend - dir * bend:Dot(dir)
	if perpendicular.Magnitude < 1e-4 then
		perpendicular = UP:Cross(dir)
	end
	return hip + dir * along + perpendicular.Unit * height
end

-- Overrides while falling, so the stumble pose fades out instead of snapping: torso pitch (radians about
-- tiltAxis), crouch (studs) and arm flail (radians).
type PoseOptions = { tilt: number?, tiltAxis: Vector3?, crouch: number?, flail: number?, facing: Vector3? }

-- Upright pose in world space for a body at `base` (support point) with optional overrides.
local function uprightPose(
	self: RobotView,
	state: Controller.State,
	base: Vector3,
	feetWorld: { Vector3 }?,
	options: PoseOptions?
): { [string]: CFrame }
	local facing = if options and options.facing then options.facing else state.facing
	local right = Vector3.new(-facing.Z, 0, facing.X)
	local leanMagnitude = state.lean.Magnitude
	local tiltAxis = if leanMagnitude > 1e-4 then UP:Cross(state.lean.Unit) else right
	local tilt = math.min(leanMagnitude * Tuning.Balance.TorsoPitchPerLean, 0.9)
	local crouch = 0.25 * state.stumbleBlend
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
	local upper = CFrame.new(pelvisPos) * tiltRotation * (heading - heading.Position) * CFrame.Angles(0, 0, bank)

	local pose: { [string]: CFrame } = {}
	pose.Pelvis = upper
	pose.Torso = upper * CFrame.new(0, Rig.PelvisSize.Y * 0.5 + Rig.TorsoSize.Y * 0.5, 0) * CFrame.Angles(0, twist, 0)
	local headCFrame = pose.Torso * CFrame.new(0, Rig.TorsoSize.Y * 0.5 + Rig.HeadSize.Y * 0.5 + 0.05, 0) * CFrame.Angles(0, headTwist, 0)
	pose.Head = headCFrame
	pose.Visor = headCFrame * CFrame.new(0, 0.1, -Rig.HeadSize.Z * 0.5 - 0.02)

	-- Arms: counter-swing with the stride; flail outward while stumbling.
	local speed = state.velocity.Magnitude
	local swing = math.sin(self.phase) * math.clamp(speed / Tuning.Movement.SprintSpeed, 0, 1) * 0.9
	local flail = 0.08 + (0.9 + 0.2 * math.sin(self.phase * 3) - 0.08) * state.stumbleBlend
	if options and options.flail then
		flail = options.flail
	end
	local runFraction = math.clamp(speed / Tuning.Movement.SprintSpeed, 0, 1)
	local flailAmount = math.clamp((flail - 0.08) / 0.82, 0, 1)
	for _, sideSign in { -1, 1 } do
		local side = if sideSign < 0 then "Left" else "Right"
		-- Shoulder joint on the torso's side; the upper arm hangs from it and swings with the stride.
		local shoulder = pose.Torso
			* CFrame.new(sideSign * (Rig.TorsoSize.X * 0.5 + Rig.ArmThickness * 0.5 + 0.05), Rig.TorsoSize.Y * 0.5 - 0.2, 0)
		local shoulderTurn = shoulder * CFrame.Angles(swing * sideSign, 0, flail * sideSign)
		pose[side .. "Shoulder"] = shoulder
		pose[side .. "UpperArm"] = shoulderTurn * CFrame.new(0, -Rig.UpperArmLength * 0.5, 0)
		-- Elbow joint at the end of the upper arm; the forearm bends forward only. It bends more on the forward
		-- swing of a run, and loosely while the arms flail.
		local elbow = shoulderTurn * CFrame.new(0, -Rig.UpperArmLength, 0)
		local runBend = 0.15 + runFraction * (0.5 + 0.7 * math.max(0, math.sin(self.phase) * sideSign))
		local flailBend = 0.7 + 0.5 * math.sin(self.phase * 4 + sideSign)
		local bend = runBend + (flailBend - runBend) * flailAmount
		pose[side .. "Elbow"] = elbow
		pose[side .. "ForeArm"] = elbow * CFrame.Angles(bend, 0, 0) * CFrame.new(0, -Rig.ForeArmLength * 0.5, 0)
	end

	-- Legs to the foot contacts.
	for index, sideSign in { -1, 1 } do
		local side = if sideSign < 0 then "Left" else "Right"
		local sole = if feetWorld then feetWorld[index] else state.feet[index].position
		local hip = (upper * CFrame.new(sideSign * Rig.StanceHalfWidth, -Rig.PelvisSize.Y * 0.5, 0)).Position
		local ankle = sole + UP * Rig.FootSize.Y
		-- The bones have a fixed length: an ankle out of reach is pulled in, and the foot stays attached to it,
		-- so the leg can never separate or stretch.
		-- A foot left behind (or ahead) is dragged along the floor toward the hip rather than lifted: only its
		-- horizontal offset is shortened, so it stays on the ground whenever the leg can reach down to it.
		local maxReach = (Rig.ThighLength + Rig.ShinLength) * 0.98
		local offset = ankle - hip
		if offset.Magnitude > maxReach then
			local vertical = offset.Y
			local horizontal = Vector3.new(offset.X, 0, offset.Z)
			if math.abs(vertical) < maxReach then
				local allowed = math.sqrt(maxReach * maxReach - vertical * vertical)
				ankle = hip + Vector3.new(0, vertical, 0) + horizontal.Unit * allowed
			else
				ankle = hip + offset.Unit * maxReach
			end
			sole = ankle - UP * Rig.FootSize.Y
		end
		local knee = solveKnee(hip, ankle, facing + UP * 0.1)
		pose[side .. "Thigh"] = segment(hip, knee, facing)
		pose[side .. "Shin"] = segment(knee, ankle, facing)
		pose[side .. "Foot"] = CFrame.lookAt(sole + UP * (Rig.FootSize.Y * 0.5), sole + UP * (Rig.FootSize.Y * 0.5) + facing)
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
	-- Carry the stumble over: the feet stay where they were, and the torso pitch, crouch and arm flail fade out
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
	local stumbleFlail = 0.9 + 0.2 * math.sin(self.phase * 3)
	local pose = uprightPose(self, state, base, feetWorld, {
		tilt = fall.entryTilt * fade,
		tiltAxis = -right,
		crouch = if fall.entryStumble then 0.25 * fade else 0,
		flail = if fall.entryStumble then 0.08 + (stumbleFlail - 0.08) * fade else 0.08,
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
	return uprightPose(self, state, base, feetWorld, { tilt = 0, crouch = 0, flail = 0.08, facing = getUp.direction })
end

-- Turn the robot into a ragdoll, launched from the pose it was just in. Returns false (and leaves the robot as an
-- anchored presentation) if anything fails, so the kinematic fall still works.
function RobotView.beginRagdoll(self: RobotView, controller: Controller.Controller, state: Controller.State): boolean
	local fall = state.fall :: Controller.FallState
	local ok, created = pcall(function()
		local pose = kinematicFallPose(self, state)
		local right = Vector3.new(-fall.direction.Z, 0, fall.direction.X)
		-- The kinematic fall rotates about `right` by -angle, so the body tips about -right.
		local omega = -right * Tuning.Fall.StartAngularSpeed
		return Ragdoll.start(self.parts, pose, fall.pivot, state.velocity, omega)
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
			(frozen :: { [string]: CFrame })[name] = part.CFrame
		end
	end
	Ragdoll.stop(self.parts, created)
	self.ragdoll = nil
	self.getUpFrom = frozen
end

function RobotView.update(self: RobotView, controller: Controller.Controller, dt: number)
	local state = controller:getState()
	local speed = state.velocity.Magnitude
	-- Arm swing phase advances with distance travelled (one cycle per two strides, roughly).
	self.phase = (self.phase + dt * (2 + speed * 0.9)) % (math.pi * 2)

	local mode = state.mode
	if mode ~= "Upright" and mode ~= "Stumble" then
		self.smoothFeet = nil
	end
	if mode == "Fallen" and Tuning.Ragdoll.Enabled then
		if self.ragdoll == nil then
			self:beginRagdoll(controller, state)
		end
		if self.ragdoll ~= nil then
			-- Physics drives the parts; tell the Controller where the pelvis is and how fast the body is moving.
			local position, partSpeed = Ragdoll.sample(self.parts)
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
		-- Draw the feet through a short low-pass so a swing blends into the body's motion instead of
		-- starting and stopping abruptly (the simulated contacts themselves are unchanged).
		local smoothed = self.smoothFeet
		local keep = 1 - math.exp(-FOOT_SMOOTHING * dt)
		local feetWorld = {}
		for index, foot in state.feet do
			local previous: Vector3 = foot.position
			if smoothed ~= nil and (smoothed[index] - foot.position).Magnitude <= 4 then
				previous = smoothed[index]
			end
			feetWorld[index] = previous:Lerp(foot.position, keep)
		end
		self.smoothFeet = feetWorld
		pose = uprightPose(self, state, state.position, feetWorld)
	end

	local cframes = table.create(#self.order)
	for index, name in self.names do
		cframes[index] = pose[name] or self.order[index].CFrame
	end
	workspace:BulkMoveTo(self.order, cframes, Enum.BulkMoveMode.FireCFrameChanged)
end

function RobotView.destroy(self: RobotView)
	self.model:Destroy()
end

return RobotView
