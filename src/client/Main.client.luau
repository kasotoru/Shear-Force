--!strict
-- Shear-Force Pass 1 client entry point. Owns exactly one Controller (the movement owner), one robot view,
-- one camera rig, one debug view and one render-step binding. Everything is torn down when this script is
-- destroyed (a Rojo live sync replaces it) and leftovers from an earlier copy are removed on start, so
-- reloads and resets never stack controllers or connections.
--
-- The robot is local to this client: Pass 1 is single-player. Players.CharacterAutoLoads is off (project
-- file and server script), so there is no default character or Humanoid competing for movement.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("ShearForce")
local Tuning = require(Shared:WaitForChild("Tuning"))
local World = require(Shared:WaitForChild("World"))
local Arena = require(Shared:WaitForChild("Arena"))
local Controller = require(Shared:WaitForChild("Controller"))
local FixedStep = require(Shared:WaitForChild("FixedStep"))

local Input = require(script.Parent:WaitForChild("Input"))
local CameraRig = require(script.Parent:WaitForChild("CameraRig"))
local RobotView = require(script.Parent:WaitForChild("RobotView"))
local DebugView = require(script.Parent:WaitForChild("DebugView"))

local RENDER_STEP_NAME = "ShearForcePass1"
local player = Players.LocalPlayer

-- A previous copy of this script may have left a binding behind if it was removed without Destroying firing.
pcall(function()
	RunService:UnbindFromRenderStep(RENDER_STEP_NAME)
end)

-- Wait until the persistent arena arrives before moving over its local collision layout.
local arena = workspace:WaitForChild(Arena.NAME)
arena:WaitForChild("Floor")
arena:WaitForChild("Crate")

-- The arena in the Workspace is the arena: its parts are the collision. Tuning.Arena.Boxes is only the fallback
-- if the model somehow holds no usable layout.
local layout, layoutReason = Arena.layoutFrom(arena)
if layout == nil then
	warn(`[ShearForce] arena layout unusable ({layoutReason}); using Tuning.Arena.Boxes`)
end
local world = World.fromLayout(layout or Tuning.Arena.Boxes)
local controller = Controller.new(world, Arena.spawnFrom(arena) or Tuning.Arena.SpawnPosition, Tuning.Arena.SpawnFacing)
local fixed = FixedStep.new()
local robot = RobotView.new()
local cameraRig = CameraRig.new(Tuning.Arena.SpawnFacing)
local debugView = DebugView.new()
local frameRate = 60

local function resetToSpawn()
	controller:reset()
	fixed:reset()
	cameraRig:snap(Tuning.Arena.SpawnFacing)
end

local input = Input.new({
	onRecover = function()
		controller:requestRecover()
	end,
	onReset = resetToSpawn,
	onDebugToggle = function()
		robot:setColliderVisible(debugView:toggle())
	end,
	onCursorToggle = function()
		cameraRig:toggleCursor()
	end,
})

RunService:BindToRenderStep(RENDER_STEP_NAME, Enum.RenderPriority.Camera.Value + 1, function(frameTime: number)
	if frameTime > 0 then
		frameRate += (1 / frameTime - frameRate) * 0.05
	end
	-- Camera-relative intent from WASD.
	local move2 = input:getMove()
	local forward, right = cameraRig:basis()
	local move = forward * move2.Y + right * move2.X
	local intent = { move = move, sprint = input:isSprinting(), aim = forward }
	fixed:advance(frameTime, function(dt: number)
		controller:step(intent, dt)
	end)

	local state = controller:getState()
	robot:update(controller, frameTime, { direction = forward, pitch = cameraRig:aimPitch() })
	cameraRig:update(frameTime, state.position, state.facing, state.mode == "Upright" or state.mode == "Stumble", state.velocity.Magnitude)
	debugView:update(state, math.floor(frameRate + 0.5))
end)

local cleaned = false
local function cleanup()
	if cleaned then
		return
	end
	cleaned = true
	pcall(function()
		RunService:UnbindFromRenderStep(RENDER_STEP_NAME)
	end)
	input:destroy()
	debugView:destroy()
	robot:destroy()
	cameraRig:release()
end

script.Destroying:Connect(cleanup)
player.AncestryChanged:Connect(function(_, parent)
	if parent == nil then
		cleanup()
	end
end)
