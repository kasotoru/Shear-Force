--!strict
-- The camera. The mouse is locked to the centre and its movement sets the AIM direction (M frees the cursor); the
-- robot turns to face the aim. Two views (Q toggles):
--   third person: over the right shoulder, the robot offset left of the centre reticle (Tuning.Camera ShoulderRight,
--     ShoulderUp). Practice hooks the view to the robot's eased facing; the duel profile (ViewFollowsAim) renders the
--     mouse aim itself, so the reticle, the throw preview and the release share one aim;
--   first person: from the robot's head, turning with the mouse directly (the robot follows); only while on the
--     feet: while the robot is down the third-person view is used.
-- While the robot is down (fall, get-up) the camera eases to the aim instead. The camera follows a smoothed focus
-- point with time-based easing and owns the camera exclusively by keeping it Scriptable.
-- Aim sampling: a caller that records the aim (the duel) calls sampleInput once at the start of the frame; update then
-- renders that same sample instead of reading the mouse again. Touch aim joins the same path: addAimDelta accumulates the
-- right-thumb drag and sampleInput consumes it with the mouse delta. Without sampleInput (practice) update reads the mouse itself.

local UserInputService = game:GetService("UserInputService")

local Tuning = require(game:GetService("ReplicatedStorage"):WaitForChild("ShearForce"):WaitForChild("Tuning"))

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("ShearForce")
local CameraFraming = require(Shared:WaitForChild("CameraFraming"))

local Settings = Tuning.Camera

-- The shoulder fields a profile may override (the duel framing); everything else stays Tuning.Camera.
local PROFILE_FIELDS =
	{ "Distance", "Height", "ShoulderRight", "ShoulderUp", "StartPitch", "MinPitch", "MaxPitch", "BaseFov", "ViewFollowsAim" }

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
		firstPerson: boolean, -- the chosen view (Q)
		firstPersonActive: boolean, -- the view used last frame (first person only while hooked)
		eye: Vector3?, -- smoothed first-person eye
		profile: { [string]: any }, -- the shoulder settings in use (Tuning.Camera, or the duel profile merged over it)
		world: any?, -- arena collision World; the boom shortens against it only when set (the duel, not practice)
		boom: number, -- 0..1 share of the shoulder offset in use
		sampled: boolean, -- sampleInput already consumed this frame's mouse delta
		touchDx: number, -- right-thumb drag pixels since the last sample (addAimDelta; the duel's touch layout)
		touchDy: number,
	},
	CameraRig
))

local function yawOf(direction: Vector3): number
	return math.atan2(-direction.X, -direction.Z)
end

function CameraRig.new(facing: Vector3, override: { [string]: any }?): CameraRig
	local profile: { [string]: any } = {}
	for _, field in PROFILE_FIELDS do
		local value = if override ~= nil then override[field] else nil
		profile[field] = if value ~= nil then value else (Settings :: any)[field]
	end
	return setmetatable({
		yaw = yawOf(facing),
		viewYaw = yawOf(facing),
		pitch = profile.StartPitch,
		profile = profile,
		world = nil,
		boom = 1,
		sampled = false,
		touchDx = 0,
		touchDy = 0,
		focus = nil,
		fovBoost = 0,
		fovVelocity = 0,
		cursorFree = false,
		firstPerson = false,
		firstPersonActive = false,
		eye = nil,
	}, CameraRig)
end

-- Give the third-person view the arena to collide with (Tuning.Camera.Duel collision settings). Practice never calls this.
function CameraRig.setWorld(self: CameraRig, world: any?)
	self.world = world
	self.boom = 1
end

-- Free or re-lock the cursor. Returns true when the cursor is now free.
function CameraRig.toggleCursor(self: CameraRig): boolean
	self.cursorFree = not self.cursorFree
	return self.cursorFree
end

-- Switch between first person and the shoulder view. Returns true when first person is now chosen.
function CameraRig.toggleView(self: CameraRig): boolean
	self.firstPerson = not self.firstPerson
	self.eye = nil
	return self.firstPerson
end

-- Whether the camera was in first person last frame (the robot's head is hidden then).
function CameraRig.isFirstPerson(self: CameraRig): boolean
	return self.firstPersonActive
end

-- Snap behind a facing (used on reset).
function CameraRig.snap(self: CameraRig, facing: Vector3)
	self.yaw = yawOf(facing)
	self.viewYaw = self.yaw
	self.pitch = self.profile.StartPitch
	self.boom = 1
	self.focus = nil
	self.eye = nil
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

-- Touch aim: pixels of right-thumb drag (x right, y down), consumed by the next sampleInput exactly like a mouse delta.
function CameraRig.addAimDelta(self: CameraRig, dx: number, dy: number)
	self.touchDx += dx
	self.touchDy += dy
end

-- Consume this frame's mouse delta (and any touch drag) into the aim (once, at the start of the frame, before the aim is
-- read). update then skips its own read for this frame.
function CameraRig.sampleInput(self: CameraRig)
	local firstPerson = self.firstPerson and self.firstPersonActive
	local fp = Settings.FirstPerson
	local profile = self.profile
	local minPitch = if firstPerson then fp.MinPitch else profile.MinPitch
	local maxPitch = if firstPerson then fp.MaxPitch else profile.MaxPitch
	if self.cursorFree then
		UserInputService.MouseBehavior = Enum.MouseBehavior.Default
		UserInputService.MouseIconEnabled = true
	else
		UserInputService.MouseBehavior = Enum.MouseBehavior.LockCenter
		UserInputService.MouseIconEnabled = false
		local delta = UserInputService:GetMouseDelta()
		self.yaw -= delta.X * Settings.Sensitivity
		self.pitch = self.pitch - delta.Y * Settings.Sensitivity
	end
	-- Touch drag: the same sign convention and the same clamp as the mouse (dragging right turns the view right).
	local touch = Tuning.Touch
	self.yaw -= self.touchDx * touch.AimSensitivity
	self.pitch = self.pitch - self.touchDy * touch.AimSensitivity
	self.touchDx, self.touchDy = 0, 0
	self.pitch = math.clamp(self.pitch, minPitch, maxPitch)
	self.sampled = true
end

-- `facing` is the robot's facing; `hooked` is true while the robot is on its feet (camera locked behind it). `head`
-- is the robot's head as posed this frame (the first-person eye).
function CameraRig.update(self: CameraRig, dt: number, target: Vector3, facing: Vector3, hooked: boolean, speed: number, head: CFrame?)
	local firstPerson = self.firstPerson and hooked and head ~= nil
	self.firstPersonActive = firstPerson
	local fp = Settings.FirstPerson
	local profile = self.profile
	local minPitch = if firstPerson then fp.MinPitch else profile.MinPitch
	local maxPitch = if firstPerson then fp.MaxPitch else profile.MaxPitch
	if not self.sampled then
		if self.cursorFree then
			UserInputService.MouseBehavior = Enum.MouseBehavior.Default
			UserInputService.MouseIconEnabled = true
		else
			UserInputService.MouseBehavior = Enum.MouseBehavior.LockCenter
			UserInputService.MouseIconEnabled = false
			local delta = UserInputService:GetMouseDelta()
			self.yaw -= delta.X * Settings.Sensitivity
			self.pitch = self.pitch - delta.Y * Settings.Sensitivity
		end
	end
	self.sampled = false
	self.pitch = math.clamp(self.pitch, minPitch, maxPitch)

	if firstPerson then
		self.viewYaw = self.yaw -- the view turns with the mouse at once; the robot turns to follow
	elseif hooked then
		self.viewYaw = CameraFraming.viewYaw(profile.ViewFollowsAim == true, self.yaw, facing)
	else
		self.viewYaw += wrapAngle(self.yaw - self.viewYaw) * (1 - math.exp(-Settings.DownFollowSharpness * dt))
	end

	local goal = target + Vector3.new(0, profile.Height, 0)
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
	local baseFov = if firstPerson then fp.Fov else profile.BaseFov
	camera.FieldOfView = baseFov + Settings.SprintFovBoost * self.fovBoost
	local rotation = CFrame.Angles(0, self.viewYaw, 0) * CFrame.Angles(self.pitch, 0, 0)
	if firstPerson then
		local headCFrame = head :: CFrame
		local flat = Vector3.new(-math.sin(self.viewYaw), 0, -math.cos(self.viewYaw))
		local goalEye = headCFrame.Position + flat * fp.EyeForward + Vector3.new(0, fp.EyeUp, 0)
		local eye = self.eye
		eye = if eye == nil then goalEye else eye:Lerp(goalEye, 1 - math.exp(-fp.Sharpness * dt))
		self.eye = eye
		camera.CFrame = CFrame.new(eye :: Vector3) * rotation
		return
	end
	self.eye = nil
	-- Over the shoulder: orbit the focus, shifted to the robot's right and up, looking along the aim.
	local offset = rotation:VectorToWorldSpace(Vector3.new(profile.ShoulderRight, profile.ShoulderUp, profile.Distance))
	local world = self.world
	if world ~= nil then
		-- With an arena: the boom comes in at once when the crate or a wall is in the way and eases back out when clear.
		local duel = Settings.Duel
		local allowed = CameraFraming.clearDistance(world, focus :: Vector3, offset, duel.CollisionRadius, duel.MinFraction)
		self.boom = CameraFraming.ease(self.boom, allowed, dt, duel.RestoreSharpness)
	end
	camera.CFrame = CFrame.new((focus :: Vector3) + offset * self.boom) * rotation
end

function CameraRig.release(_self: CameraRig)
	UserInputService.MouseBehavior = Enum.MouseBehavior.Default
	UserInputService.MouseIconEnabled = true
	workspace.CurrentCamera.CameraType = Enum.CameraType.Custom
end

return CameraRig
