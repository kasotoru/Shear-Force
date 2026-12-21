--!strict
-- Third-person orbit camera. The mouse is locked to the centre and its movement orbits the camera around
-- the robot (M frees the cursor). The camera follows a smoothed focus point with time-based easing and owns
-- the camera exclusively by keeping it Scriptable.

local UserInputService = game:GetService("UserInputService")

local Tuning = require(game:GetService("ReplicatedStorage"):WaitForChild("ShearForce"):WaitForChild("Tuning"))

local Settings = Tuning.Camera

local CameraRig = {}
CameraRig.__index = CameraRig

export type CameraRig = typeof(setmetatable(
	{} :: {
		yaw: number,
		pitch: number,
		focus: Vector3?,
		cursorFree: boolean,
	},
	CameraRig
))

local function yawOf(direction: Vector3): number
	return math.atan2(-direction.X, -direction.Z)
end

function CameraRig.new(facing: Vector3): CameraRig
	return setmetatable({ yaw = yawOf(facing), pitch = Settings.StartPitch, focus = nil, cursorFree = false }, CameraRig)
end

function CameraRig.toggleCursor(self: CameraRig)
	self.cursorFree = not self.cursorFree
end

-- Snap behind a facing (used on reset).
function CameraRig.snap(self: CameraRig, facing: Vector3)
	self.yaw = yawOf(facing)
	self.pitch = Settings.StartPitch
	self.focus = nil
end

-- Planar forward and right for camera-relative movement.
function CameraRig.basis(self: CameraRig): (Vector3, Vector3)
	local forward = Vector3.new(-math.sin(self.yaw), 0, -math.cos(self.yaw))
	local right = Vector3.new(-forward.Z, 0, forward.X)
	return forward, right
end

function CameraRig.update(self: CameraRig, dt: number, target: Vector3)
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
	local rotation = CFrame.Angles(0, self.yaw, 0) * CFrame.Angles(self.pitch, 0, 0)
	local position = (focus :: Vector3) + rotation:VectorToWorldSpace(Vector3.new(0, 0, Settings.Distance))
	camera.CFrame = CFrame.lookAt(position, focus :: Vector3)
end

function CameraRig.release(_self: CameraRig)
	UserInputService.MouseBehavior = Enum.MouseBehavior.Default
	UserInputService.MouseIconEnabled = true
	workspace.CurrentCamera.CameraType = Enum.CameraType.Custom
end

return CameraRig
