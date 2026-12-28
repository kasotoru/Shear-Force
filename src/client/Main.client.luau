--!strict
-- Shear-Force client entry point. Owns exactly one Controller (the movement owner), one Pickups state (Pass 2: the
-- sword and rock, the only owner of item state and flight, stepped with the Controller on the same fixed step), one
-- Swing state (Pass 3: sword cuts on the left button, stepped right after Pickups), one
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
local Swing = require(Shared:WaitForChild("Swing"))
local FighterBody = require(Shared:WaitForChild("FighterBody"))
local Strike = require(Shared:WaitForChild("Strike"))
local Damage = require(Shared:WaitForChild("Damage"))
local PracticeTarget = require(Shared:WaitForChild("PracticeTarget"))
local PlayerInjury = require(Shared:WaitForChild("PlayerInjury"))

local Input = require(script.Parent:WaitForChild("Input"))
local CameraRig = require(script.Parent:WaitForChild("CameraRig"))
local RobotView = require(script.Parent:WaitForChild("RobotView"))
local DebugView = require(script.Parent:WaitForChild("DebugView"))
local PickupView = require(script.Parent:WaitForChild("PickupView"))
local ThrowView = require(script.Parent:WaitForChild("ThrowView"))
local TargetView = require(script.Parent:WaitForChild("TargetView"))
local StrikeView = require(script.Parent:WaitForChild("StrikeView"))

local RENDER_STEP_NAME = "ShearForcePass1"
local player = Players.LocalPlayer

-- Pass 4: in duel mode (Tuning.Duel.Mode) the server owns movement and the Duel client runs instead of the practice
-- build below (one client-local robot, the practice target, F3 damage keys, R reset).
if Tuning.Duel.Mode == "Duel" then
	local DuelClient = require(script.Parent:WaitForChild("Duel")) :: any
	DuelClient.run(script)
	return
end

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
-- Pass 3: the practice robot and what the blade can hit (the arena and the target's parts).
local practiceTarget = PracticeTarget.default(world)
local strikeScene = Strike.scene(world, practiceTarget)
local swing = Swing.new(strikeScene)
-- The blade is swept from the posed shoulder of the robot holding it, the one the view draws the arm from.
swing.shoulderSource = function(aim: Swing.Aim, side: number): Vector3
	return FighterBody.combatShoulder(controller:getState(), aim, side)
end
-- Phase 4: the player's own components, under the same damage rules; F3's debug keys pick one and damage it.
local injury = PlayerInjury.new(controller, pickups, swing)
local debugRegion = 1 -- index into PracticeTarget.REGIONS
local targetView = TargetView.new(practiceTarget)
local strikeView = StrikeView.new()
local hitsShown = 0
-- Phase 3: the target's component damage. Applied on the fixed step, once per hit (by serial).
local targetDamage = Damage.new()
local damageSerial = 0
local lastDamage: Damage.Event? = nil -- what hit `damageSerial` did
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
	swing:reset()
	injury:reset()
	targetDamage:reset()
	Strike.restore(strikeScene)
	lastDamage = nil
	targetView:restore()
	strikeView:clear()
	target = nil
	pickupNotice = ""
end

local function pickUp()
	if not injury:canPickUp() then
		pickupNotice = if injury:destroyed() then "destroyed: press R" else "no hand to pick up with"
		return
	end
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
-- Where the held item is this frame: at the hand's grip, or where a swing poses the sword.
local function heldPose(item: Pickups.Item): CFrame
	local swordGrip = robot:getSwordGrip()
	if swordGrip ~= nil then
		return swordGrip * CFrame.new(-item.def.GripPoint)
	end
	return PickupAssets.heldCFrame(item.def, robot:getGrip(injury:gripName() or "Right"))
end

local function heldLaunch(item: Pickups.Item, charge: number): ItemFlight.Launch
	local held = heldPose(item)
	local view = workspace.CurrentCamera.CFrame
	local aim = { origin = view.Position, direction = view.LookVector }
	return pickups:tossLaunch(item, held.Position, held.RightVector, held.UpVector, aim, controller:getState().velocity, charge)
end

-- The robot is down: cancel any charge and drop the held item from where the hand holds it, with the body's velocity.
local function dropOnFall()
	if swing:cancel("fell") then
		pickupNotice = "swing cancelled (fell)"
	end
	local dropped = pickups:dropOnFall(function(item)
		local held = heldPose(item)
		return ItemFlight.dropLaunch(item.def, held.Position, held.RightVector, held.UpVector, controller:getState().velocity)
	end)
	if dropped ~= nil then
		pickupNotice = "dropped " .. dropped.id .. " (fell)"
	end
end

-- Right button down: start charging (only on the feet with the cursor locked, so the crosshair aims), or, with a
-- power already set, cancel it. A swing under way blocks it until its recovery ends.
local function powerPressed()
	if not onFeet() or cameraRig.cursorFree then
		pickups:cancelThrow()
		return
	end
	local result = swing:powerPress(pickups)
	if result == "cancelled" then
		pickupNotice = "power throw cancelled"
	elseif result == "blocked" then
		pickupNotice = "throw blocked: swinging"
	end
end

-- Right button up: the meter keeps the power reached.
local function powerReleased()
	pickups:holdCharge()
end

-- Any interruption (focus lost, the cursor freed): the pending throw and any swing are dropped; a later click or
-- release does nothing.
local function cancelThrow(why: string)
	if pickups:charging() then
		pickupNotice = "throw cancelled (" .. why .. ")"
	end
	pickups:cancelThrow()
	if swing:cancel(why) then
		pickupNotice = "swing cancelled (" .. why .. ")"
	end
end

-- Left press: the press chooses its action. A pending throw (charging or set) throws the held item once along the
-- arc through the crosshair; otherwise, with the sword in hand, a cut starts drawing (Swing). Only on the feet with
-- the cursor locked; with the rock or an empty hand and no power set it does nothing.
local function leftPressed()
	local action, launch, charge = swing:press(pickups, onFeet() and not cameraRig.cursorFree, heldLaunch)
	if action == "throw" and launch ~= nil then
		target = nil
		pickupNotice = string.format(
			"%s at %.0f studs/s%s",
			if charge > 0 then string.format("thrown (charge %d%%)", math.floor(charge * 100 + 0.5)) else "tossed",
			launch.velocity.Magnitude,
			if launch.aimHit then "" else " (open sky)"
		)
	end
end

-- Left release: a tap lets the quick cut go, a hold the committed cut. A throw's release or a cancelled gesture does
-- nothing.
local function leftReleased()
	swing:release()
end

-- Phase 4's debug control (F3 shown only): 1-6 pick a player component, Z/X/C hit it with a glance, a clean quick
-- cut or a clean committed cut, through the same rules a sword hit uses.
local function debugSelect(index: number)
	if not debugView.visible then
		return
	end
	debugRegion = index
	pickupNotice = "debug: selected " .. PracticeTarget.REGIONS[index]
end

local function debugDamage(kind: string)
	if not debugView.visible then
		return
	end
	local region = PracticeTarget.REGIONS[debugRegion]
	local result = if kind == "glance" then "glance" else "clean"
	local cut = if kind == "committed" then "Committed" else "Quick"
	local outcome = injury:apply(region, result, cut, function(item)
		local held = heldPose(item)
		return ItemFlight.dropLaunch(item.def, held.Position, held.RightVector, held.UpVector, controller:getState().velocity)
	end)
	pickupNotice = "debug " .. kind .. ": " .. outcome.notice
end

-- The HUD line for what the player has lost, and whether the attempt is over.
local function injuryText(): (string, boolean)
	if injury:destroyed() then
		return string.format("DESTROYED (%s lost)  ·  press R to reset", tostring(injury.damage.downBy)), true
	end
	local lost = {}
	for _, id in PracticeTarget.REGIONS do
		if injury.damage:isBroken(id) then
			table.insert(lost, (string.gsub(id, "(%l)(%u)", "%1 %2")))
		end
	end
	if #lost == 0 then
		return "", false
	end
	local legs = injury:legs()
	local how = if legs == 0 then "crawling, light throws only" elseif legs == 1 then "hopping, quick cuts only" else ""
	if injury:gripSide() == nil then
		how = (if how ~= "" then how .. ", " else "") .. "no hands"
	elseif not injury:canCommit() and how == "" then
		how = "quick cuts only"
	end
	return "LOST: " .. table.concat(lost, ", ") .. (if how ~= "" then "  ·  " .. how else ""), false
end

local function injuryLine(): string
	return string.format(
		"player    %s\n          debug [%d %s]  1-6 select, %s glance, %s quick, %s committed  drops %d  %s",
		injury:summary(),
		debugRegion,
		PracticeTarget.REGIONS[debugRegion],
		Tuning.Injury.DebugGlance,
		Tuning.Injury.DebugQuick,
		Tuning.Injury.DebugCommitted,
		injury.drops,
		injury.notice
	)
end

local function damageLine(): string
	local event = lastDamage
	local last = if event == nil
		then "no damage yet"
		else string.format(
			"last %s %s %s: %s%s",
			event.cut,
			event.result,
			event.region,
			if event.ignored
				then "nothing (" .. event.ignored .. ")"
				else string.format("+%d -> %d/%d", event.dealt, event.after, event.threshold),
			if event.down then "  TARGET DOWN" elseif event.broke then "  BROKEN" else ""
		)
	return "damage    " .. targetDamage:summary() .. "\n          " .. last
end

local function swingLine(): string
	local phase = swing.phase
	local detail = if phase == "Idle"
		then ""
		else string.format(
			"%s%s  aim pitch %+.0f deg%s",
			phase,
			if swing.kind then " " .. swing.kind else "",
			math.deg(swing.aim.pitch),
			if swing.locked then " (locked)" else ""
		)
	local short = robot.armReachShort
	local hit = swing.hit
	local hitLine = if hit
		then string.format(
			"hit       %s cut #%d: %s  (part %s, edge %.2f, bite %.2f studs, %.2f along the blade)",
			hit.cut,
			hit.swing,
			swing.outcome,
			hit.part,
			hit.edge,
			hit.bite,
			hit.along
		)
		else "hit       " .. (if swing.outcome ~= "" then swing.outcome else "no cut yet")
	return string.format(
		"swing     %s  [%s]  quick %d  committed %d  cancelled %d  contacts %d%s\n%s",
		if detail ~= "" then detail else "idle",
		swing.lastEvent,
		swing.quick,
		swing.committed,
		swing.cancels,
		swing.hits,
		if short > 0.01 then string.format("  ARM SHORT %.2f", short) else "",
		hitLine
	)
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
	onThrow = leftPressed,
	onThrowReleased = leftReleased,
	onViewToggle = function()
		cameraRig:toggleView()
	end,
}, { select = debugSelect, damage = debugDamage })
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
	-- Swing aim: the view's yaw and the crosshair's height ahead of the robot (locked once a cut is active).
	do
		local before = controller:getState()
		local view = workspace.CurrentCamera.CFrame
		local waist = Swing.waist(before.position, before.crouch, before.stumbleBlend)
		local hitDistance = Strike.raycast(strikeScene, view.Position, view.LookVector, 80)
		swing:setAim(forward, Swing.aimPitch(waist, forward, view.Position, view.LookVector, hitDistance))
	end
	fixed:advance(frameTime, function(dt: number)
		controller:step(intent, dt)
		pickups:step(dt)
		local now = controller:getState()
		swing:step(dt, pickups, onFeet(), Swing.waist(now.position, now.crouch, now.stumbleBlend))
		-- Damage the region the blade met first, once per hit; a broken region leaves the blade test.
		local struck = swing.hit
		if struck ~= nil and struck.serial ~= damageSerial then
			damageSerial = struck.serial
			lastDamage = targetDamage:fromHit(struck.region, struck.result, struck.cut)
			local event = lastDamage
			if event ~= nil and event.broke then
				Strike.removeRegion(strikeScene, event.region)
			end
		end
	end)
	-- A new contact: the impact cue and the region's flash, once per hit.
	local hit = swing.hit
	if hit ~= nil and hit.serial ~= hitsShown then
		hitsShown = hit.serial
		strikeView:showHit(hit, if damageSerial == hit.serial then lastDamage else nil)
		if hit.region then
			targetView:flash(hit.region :: string, hit.result, hit.point)
		end
	end
	targetView:sync(targetDamage)
	strikeView:update(swing, frameTime)
	targetView:update(frameTime)

	local state = controller:getState()
	local swingPose = if state.mode == "Upright" or state.mode == "Stumble"
		then swing:pose(
			Swing.waist(state.position, state.crouch, state.stumbleBlend),
			FighterBody.combatShoulder(state, swing.aim, swing.side)
		)
		else nil
	robot:update(controller, frameTime, { direction = forward, pitch = cameraRig:aimPitch() }, swingPose)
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
	local heldNow = pickups:heldItem()
	pickupView:update(
		pickups,
		robot:getGrip(injury:gripName() or "Right"),
		target,
		pickups.held ~= nil,
		if heldNow then heldPose(heldNow) else nil
	)

	-- A throw pending (charging or set): the meter, and the thrown item's own predicted path from the hand's pose and the
	-- crosshair this frame, so the arc follows the view in both camera modes.
	local heldItem = pickups:heldItem()
	if standing and heldItem ~= nil and pickups:charging() then
		local charge = pickups:charge()
		local _, power = ItemFlight.power(heldItem.def, charge)
		ItemFlight.predict(world, heldItem.def, heldLaunch(heldItem, charge), fixed.step, Tuning.Pickups.Preview.MaxTime, prediction)
		throwView:update(power, prediction, heldItem.id, pickups.throwMode)
	else
		local mode = if swing:busy()
			then "Swing"
			elseif Swing.canSwing(heldItem) and swing.enabled then (if swing.allowCommitted then "Sword" else "SwordQuick")
			else "Idle"
		throwView:update(nil, nil, if heldItem then heldItem.id else nil, mode)
	end
	-- Phase 4: what the player has lost, drawn and on the HUD.
	local broken: { [string]: boolean } = {}
	for id, region in injury.damage.regions do
		broken[id] = region.broken
	end
	robot:setBroken(broken)
	throwView:setInjury(injuryText())
	debugView:update(
		state,
		math.floor(frameRate + 0.5),
		pickupLine() .. "\n" .. swingLine() .. "\n" .. damageLine() .. "\n" .. injuryLine()
	)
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
	strikeView:destroy()
	targetView:destroy()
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
