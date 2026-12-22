--!strict
-- Third-person chase camera. The mouse is locked to the centre and its movement sets the AIM direction (M
-- frees the cursor); the robot turns to face the aim, and the camera is hooked to the robot's back, so it
-- always looks the way the robot is looking. While the robot is down (fall, get-up) the camera eases to the
-- aim instead. The camera follows a smoothed focus point with time-based easing and owns the camera
-- exclusively by keeping it Scriptable.

local UserInputService = game:GetService("UserInputService")

local Tuning = require(game:GetService("ReplicatedStorage"):WaitForChild("ShearForce"):WaitForChild("Tuning"))

local Settings = Tuning.Camera

local CameraRig = {}
CameraRig.__index = CameraRig

export type CameraRig = typeof(setmetatable(
	{} :: {
		yaw: number, -- aim yaw (mouse)
		viewYaw: number, -- the yaw the camera is actually at (the robot's facing while it is on its feet)
		pitch: number,
		focus: Vector3?,
		fovBoost: number, -- 0..1 sprint share, eased by a spring
		fovVelocity: number,
		cursorFree: boolean,
	},
	CameraRig
))

local function yawOf(direction: Vector3): number
	return math.atan2(-direction.X, -direction.Z)
end

function CameraRig.new(facing: Vector3): CameraRig
	return setmetatable({
		yaw = yawOf(facing),
		viewYaw = yawOf(facing),
		pitch = Settings.StartPitch,
		focus = nil,
		fovBoost = 0,
		fovVelocity = 0,
		cursorFree = false,
	}, CameraRig)
end

function CameraRig.toggleCursor(self: CameraRig)
	self.cursorFree = not self.cursorFree
end

-- Snap behind a facing (used on reset).
function CameraRig.snap(self: CameraRig, facing: Vector3)
	self.yaw = yawOf(facing)
	self.viewYaw = self.yaw
	self.pitch = Settings.StartPitch
	self.focus = nil
	self.fovBoost = 0
	self.fovVelocity = 0
end

-- Planar forward and right for camera-relative movement.
function CameraRig.basis(self: CameraRig): (Vector3, Vector3)
	local forward = Vector3.new(-math.sin(self.yaw), 0, -math.cos(self.yaw))
	local right = Vector3.new(-forward.Z, 0, forward.X)
	return forward, right
end

-- Planar unit direction the mouse is aiming at.
function CameraRig.aim(self: CameraRig): Vector3
	return (self:basis())
end

-- Vertical look elevation in radians, positive looking up (the camera sits below the focus when this is positive).
function CameraRig.aimPitch(self: CameraRig): number
	return self.pitch
end

local function wrapAngle(a: number): number
	return (a + math.pi) % (2 * math.pi) - math.pi
end

-- `facing` is the robot's facing; `hooked` is true while the robot is on its feet (camera locked behind it).
function CameraRig.update(self: CameraRig, dt: number, target: Vector3, facing: Vector3, hooked: boolean, speed: number)
	if self.cursorFree then
		UserInputService.MouseBehavior = Enum.MouseBehavior.Default
		UserInputService.MouseIconEnabled = true
	else
		UserInputService.MouseBehavior = Enum.MouseBehavior.LockCenter
		UserInputService.MouseIconEnabled = false
		local delta = UserInputService:GetMouseDelta()
		self.yaw -= delta.X * Settings.Sensitivity
		self.pitch = math.clamp(self.pitch - delta.Y * Settings.Sensitivity, Settings.MinPitch, Settings.MaxPitch)
	end

	if hooked then
		self.viewYaw = yawOf(facing)
	else
		self.viewYaw += wrapAngle(self.yaw - self.viewYaw) * (1 - math.exp(-Settings.DownFollowSharpness * dt))
	end

	local goal = target + Vector3.new(0, Settings.Height, 0)
	local focus = self.focus
	if focus == nil then
		focus = goal
	else
		focus = focus:Lerp(goal, 1 - math.exp(-Settings.FollowSharpness * dt))
	end
	self.focus = focus

	local camera = workspace.CurrentCamera
	camera.CameraType = Enum.CameraType.Scriptable
	-- Field of view widens with sprint speed through a critically damped spring (smooth acceleration).
	local walk, sprint = Tuning.Movement.WalkSpeed, Tuning.Movement.SprintSpeed
	local goalBoost = math.clamp((speed - walk) / (sprint - walk), 0, 1)
	local k = Settings.FovSharpness
	self.fovVelocity += ((goalBoost - self.fovBoost) * k * k - 2 * k * self.fovVelocity) * dt
	self.fovBoost = math.clamp(self.fovBoost + self.fovVelocity * dt, 0, 1)
	camera.FieldOfView = Settings.BaseFov + Settings.SprintFovBoost * self.fovBoost
	local rotation = CFrame.Angles(0, self.viewYaw, 0) * CFrame.Angles(self.pitch, 0, 0)
	local position = (focus :: Vector3) + rotation:VectorToWorldSpace(Vector3.new(0, 0, Settings.Distance))
	camera.CFrame = CFrame.lookAt(position, focus :: Vector3)
end

function CameraRig.release(_self: CameraRig)
	UserInputService.MouseBehavior = Enum.MouseBehavior.Default
	UserInputService.MouseIconEnabled = true
	workspace.CurrentCamera.CameraType = Enum.CameraType.Custom
end

return CameraRig
