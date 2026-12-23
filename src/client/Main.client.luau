--!strict
-- Shear-Force client entry point. Owns exactly one Controller (the movement owner), one Pickups state (Pass 2: the
-- sword and rock, the only owner of item state and flight, stepped with the Controller on the same fixed step), one
-- robot view, one pickup view, one throw view (reticle, charge meter, trajectory preview), one camera rig, one debug view and one render-step binding. Everything is torn down
-- when this script is destroyed (a Rojo live sync replaces it) and leftovers from an earlier copy are removed on start, so
-- reloads and resets never stack controllers or connections.
--
-- The robot is local to this client: Pass 1 is single-player. Players.CharacterAutoLoads is off (project
-- file and server script), so there is no default character or Humanoid competing for movement.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("ShearForce")
local Tuning = require(Shared:WaitForChild("Tuning"))
local World = require(Shared:WaitForChild("World"))
local Arena = require(Shared:WaitForChild("Arena"))
local Controller = require(Shared:WaitForChild("Controller"))
local FixedStep = require(Shared:WaitForChild("FixedStep"))
local Pickups = require(Shared:WaitForChild("Pickups"))
local PickupAssets = require(Shared:WaitForChild("PickupAssets"))
local ItemFlight = require(Shared:WaitForChild("ItemFlight"))

local Input = require(script.Parent:WaitForChild("Input"))
local CameraRig = require(script.Parent:WaitForChild("CameraRig"))
local RobotView = require(script.Parent:WaitForChild("RobotView"))
local DebugView = require(script.Parent:WaitForChild("DebugView"))
local PickupView = require(script.Parent:WaitForChild("PickupView"))
local ThrowView = require(script.Parent:WaitForChild("ThrowView"))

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
local pickupView = PickupView.new()
local pickups = Pickups.new(world, pickupView.available)
local throwView = ThrowView.new()
local prediction: ItemFlight.Prediction = { points = {}, contact = nil, normal = nil } -- reused every frame
local target: Pickups.Target? = nil -- what the camera centre selected last frame
local targetReasons: { [string]: string } = {}
local pickupNotice = ""
local frameRate = 60

local function resetToSpawn()
	controller:reset()
	fixed:reset()
	cameraRig:snap(Tuning.Arena.SpawnFacing)
	pickups:reset()
	target = nil
	pickupNotice = ""
end

local function pickUp()
	local chosen = target
	if chosen == nil then
		pickupNotice = "nothing targeted"
		return
	end
	local ok, why = pickups:pickUp(chosen.id)
	pickupNotice = if ok then "picked up " .. chosen.id else why
end

local function onFeet(): boolean
	local mode = controller:getState().mode
	return mode == "Upright" or mode == "Stumble"
end

-- The launch of the held item at `charge`, from where the hand holds it now toward the camera centre's aim: the
-- throw and its preview both come from here.
local function heldLaunch(item: Pickups.Item, charge: number): ItemFlight.Launch
	local held = PickupAssets.heldCFrame(item.def, robot:getGrip("Right"))
	local view = workspace.CurrentCamera.CFrame
	local aim = { origin = view.Position, direction = view.LookVector }
	return pickups:tossLaunch(item, held.Position, held.RightVector, held.UpVector, aim, controller:getState().velocity, charge)
end

-- The robot is down: cancel any charge and drop the held item from where the hand holds it, with the body's velocity.
local function dropOnFall()
	local dropped = pickups:dropOnFall(function(item)
		local held = PickupAssets.heldCFrame(item.def, robot:getGrip("Right"))
		return ItemFlight.dropLaunch(item.def, held.Position, held.RightVector, held.UpVector, controller:getState().velocity)
	end)
	if dropped ~= nil then
		pickupNotice = "dropped " .. dropped.id .. " (fell)"
	end
end

-- Right button down: start charging (only on the feet with the cursor locked, so the crosshair aims), or, with a
-- power already set, cancel it.
local function powerPressed()
	if not onFeet() or cameraRig.cursorFree then
		pickups:cancelThrow()
		return
	end
	if pickups:beginCharge() == "cancelled" then
		pickupNotice = "power throw cancelled"
	end
end

-- Right button up: the meter keeps the power reached.
local function powerReleased()
	pickups:holdCharge()
end

-- Any interruption (focus lost, the cursor freed): the pending throw is dropped; a later click throws nothing.
local function cancelThrow(why: string)
	if pickups:charging() then
		pickupNotice = "throw cancelled (" .. why .. ")"
	end
	pickups:cancelThrow()
end

-- Left click: throw the held item once at the set (or charging) power along the arc through the crosshair. Only on
-- the feet with the cursor locked; with no power set it does nothing.
local function throwNow()
	if not onFeet() or cameraRig.cursorFree then
		return
	end
	local launch, charge = pickups:fire(heldLaunch)
	if launch ~= nil then
		target = nil
		pickupNotice = string.format(
			"%s at %.0f studs/s%s",
			if charge > 0 then string.format("thrown (charge %d%%)", math.floor(charge * 100 + 0.5)) else "tossed",
			launch.velocity.Magnitude,
			if launch.aimHit then "" else " (open sky)"
		)
	end
end

local function pickupLine(): string
	local parts = {}
	for _, item in pickups.items do
		local why = targetReasons[item.id]
		local status = if item.status == "Held"
			then "held"
			elseif item.status == "InFlight" then string.format("flying %.1fs", item.flightTime)
			elseif why == "" then "TARGET"
			else why or "-"
		local impact = if item.lastImpact ~= "" then " [" .. item.lastImpact .. "]" else ""
		table.insert(parts, item.id .. ": " .. status .. impact)
	end
	local charge = if pickups:charging()
		then string.format("   power %s %d%%", pickups.throwMode, math.floor(pickups:charge() * 100 + 0.5))
		else ""
	return string.format("pickup    %s   (%s)%s", table.concat(parts, ", "), pickupNotice, charge)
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
		if cameraRig:toggleCursor() then
			cancelThrow("cursor freed")
		end
	end,
	onPickUp = pickUp,
	onPowerPressed = powerPressed,
	onPowerReleased = powerReleased,
	onThrow = throwNow,
	onViewToggle = function()
		cameraRig:toggleView()
	end,
})
local focusLost = UserInputService.WindowFocusReleased:Connect(function()
	cancelThrow("focus lost")
end)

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
		pickups:step(dt)
	end)

	local state = controller:getState()
	robot:update(controller, frameTime, { direction = forward, pitch = cameraRig:aimPitch() })
	local standing = state.mode == "Upright" or state.mode == "Stumble"
	cameraRig:update(frameTime, state.position, state.facing, standing, state.velocity.Magnitude, robot:getHead())
	robot:setHeadHidden(cameraRig:isFirstPerson())
	if not standing then
		dropOnFall()
	end

	-- Pickups: the camera's centre ray selects a target (only while on the feet), then the items are drawn, a held one
	-- at the right hand's grip as the robot was posed this frame.
	if standing then
		local view = workspace.CurrentCamera.CFrame
		target, targetReasons = pickups:findTarget({ origin = view.Position, direction = view.LookVector, body = state.position })
	else
		target, targetReasons = nil, {}
	end
	pickupView:update(pickups, robot:getGrip("Right"), target, pickups.held ~= nil)

	-- A throw pending (charging or set): the meter, and the thrown item's own predicted path from the hand's pose and the
	-- crosshair this frame, so the arc follows the view in both camera modes.
	local heldItem = pickups:heldItem()
	if standing and heldItem ~= nil and pickups:charging() then
		local charge = pickups:charge()
		local _, power = ItemFlight.power(heldItem.def, charge)
		ItemFlight.predict(world, heldItem.def, heldLaunch(heldItem, charge), fixed.step, Tuning.Pickups.Preview.MaxTime, prediction)
		throwView:update(power, prediction, heldItem.id, pickups.throwMode)
	else
		throwView:update(nil, nil, if heldItem then heldItem.id else nil, "Idle")
	end
	debugView:update(state, math.floor(frameRate + 0.5), pickupLine())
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
	focusLost:Disconnect()
	input:destroy()
	pickupView:destroy()
	throwView:destroy()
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
