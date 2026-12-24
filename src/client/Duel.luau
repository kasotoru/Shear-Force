--!strict
-- Pass 4: the duel's client (Tuning.Duel.Mode = "Duel"; Main hands over to this at start).
--
-- The server owns both fighters (DuelServer, DuelSession). This client:
--   * predicts its own fighter with the same Controller and the same quantized record it sends each fixed step
--     (Prediction), so movement and the camera answer at once; a server correction is taken and the later records are
--     replayed on top;
--   * draws every other fighter from the server's pose snapshots, Duel.InterpDelay behind (PoseBuffer);
--   * keeps its own camera on its own robot only. Q, M and F3 are local. Space is sent as part of the record (the
--     server's get-up decides). R does nothing here: a duel has no reset (practice mode keeps it).
-- No item, swing or damage input yet (later phases), and the practice robot and its debug keys do not exist here.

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
local DuelNet = require(Shared:WaitForChild("DuelNet"))
local Prediction = require(Shared:WaitForChild("Prediction"))
local PoseBuffer = require(Shared:WaitForChild("PoseBuffer"))
local Posture = require(Shared:WaitForChild("Posture"))

local Input = require(script.Parent:WaitForChild("Input"))
local CameraRig = require(script.Parent:WaitForChild("CameraRig"))
local RobotView = require(script.Parent:WaitForChild("RobotView"))
local DebugView = require(script.Parent:WaitForChild("DebugView"))
local ThrowView = require(script.Parent:WaitForChild("ThrowView"))

local Duel = Tuning.Duel
local RENDER_STEP_NAME = "ShearForceDuel"
local TAG_NAME = "ShearForceDuelTag"

local DuelClient = {}

local function slotName(slot: number): string
	return Duel.SlotNames[slot] or ("P" .. slot)
end

local function slotColor(slot: number): Color3
	local rgb = Duel.VisorColors[slot] or { 255, 255, 255 }
	return Color3.fromRGB(rgb[1], rgb[2], rgb[3])
end

local function displayName(userId: number): string
	local player = Players:GetPlayerByUserId(userId)
	return if player then player.DisplayName else tostring(userId)
end

-- A name board over an opponent's head (made once per view, retitled when the player in the slot changes).
local function setTag(view: RobotView.RobotView, text: string?, color: Color3)
	local head = view.parts.Head
	local tag = head:FindFirstChild(TAG_NAME) :: BillboardGui?
	if text == nil then
		if tag then
			tag:Destroy()
		end
		return
	end
	if tag == nil then
		local board = Instance.new("BillboardGui")
		board.Name = TAG_NAME
		board.Size = UDim2.fromOffset(160, 28)
		board.StudsOffset = Vector3.new(0, 2.2, 0)
		board.AlwaysOnTop = true
		board.LightInfluence = 0
		local label = Instance.new("TextLabel")
		label.Name = "Label"
		label.BackgroundTransparency = 1
		label.Size = UDim2.fromScale(1, 1)
		label.Font = Enum.Font.GothamBold
		label.TextSize = 16
		label.TextStrokeTransparency = 0.4
		label.Parent = board
		board.Parent = head
		tag = board
	end
	local label = (tag :: BillboardGui):FindFirstChild("Label") :: TextLabel
	if label.Text ~= text then
		label.Text = text :: string
	end
	label.TextColor3 = color
end

function DuelClient.run(script: LuaSourceContainer)
	local player = Players.LocalPlayer
	pcall(function()
		RunService:UnbindFromRenderStep(RENDER_STEP_NAME)
	end)

	local arena = workspace:WaitForChild(Arena.NAME)
	arena:WaitForChild("Floor")
	arena:WaitForChild("Crate")
	local layout, layoutReason = Arena.layoutFrom(arena)
	if layout == nil then
		warn(`[ShearForce] arena layout unusable ({layoutReason}); using Tuning.Arena.Boxes`)
	end
	local world = World.fromLayout(layout or Tuning.Arena.Boxes)

	local folder = ReplicatedStorage:WaitForChild("ShearForceDuel")
	local inputRemote = folder:WaitForChild("Input") :: UnreliableRemoteEvent
	local poseRemote = folder:WaitForChild("Pose") :: UnreliableRemoteEvent
	local control = folder:WaitForChild("Control") :: RemoteEvent

	local fixed = FixedStep.new()
	local cameraRig = CameraRig.new(Tuning.Arena.SpawnFacing)
	local debugView = DebugView.new()
	local throwView = ThrowView.new()
	local poses = PoseBuffer.new()
	local views: { [number]: RobotView.RobotView } = {}
	-- Per opponent slot: the state drawn this frame, and the view-only source reading it (made once).
	local shown: { [number]: Controller.State } = {}
	local sources: { [number]: RobotView.Source } = {}
	-- Per opponent slot: the server's assignment id its view last drew, so a replacement (or reconnected) fighter starts
	-- from a neutral posture with no ragdoll or get-up left over.
	local drawnAssignment: { [number]: number } = {}

	local mySlot: number? = nil
	local controller: Controller.Controller? = nil
	local prediction: Prediction.Prediction? = nil
	local status = "connecting to the duel..."
	local notice = ""
	local pendingRecover = false
	local sinceSend = 0
	local sent = 0
	local frameRate = 60

	local function viewFor(slot: number): RobotView.RobotView
		local existing: RobotView.RobotView? = views[slot]
		if existing ~= nil then
			return existing
		end
		local view = RobotView.new("Duel" .. slot)
		view:setVisorColor(slotColor(slot))
		views[slot] = view
		return view
	end

	local function ownSource(): RobotView.Source?
		local own = controller
		if own == nil then
			return nil
		end
		-- The ragdoll is drawn but never fed back: where the body lies is the server's (kinematic) fall.
		return RobotView.viewOnly(function()
			return own:getState()
		end)
	end
	local cachedOwnSource: RobotView.Source? = nil

	local connections: { RBXScriptConnection } = {}

	table.insert(
		connections,
		control.OnClientEvent:Connect(function(message: any)
			if type(message) ~= "table" then
				return
			end
			if message.kind == "assign" then
				local slot = message.slot :: number
				local spawn = message.spawn :: Vector3
				local facing = message.facing :: Vector3
				local fresh = Controller.new(world, spawn, facing)
				DuelNet.restore(fresh, message.state)
				controller = fresh
				prediction = Prediction.new(fresh, message.seq :: number, message.generation :: number)
				cachedOwnSource = ownSource()
				if mySlot ~= nil and mySlot ~= slot and views[mySlot] then
					setTag(views[mySlot], nil, slotColor(mySlot))
				end
				mySlot = slot
				fixed:reset()
				cameraRig:snap(facing)
				notice = "assigned " .. slotName(slot)
			elseif message.kind == "correction" then
				local own = prediction
				if own ~= nil then
					local applied = own.corrections
					local moved = own:correct(message.seq :: number, message.state, message.generation :: number, message.rebase == true)
					if own.corrections > applied then
						notice = string.format(
							"%s #%d gen %d (%.2f studs, %d replayed)",
							if message.rebase then "rebased at" else "corrected at",
							message.seq,
							message.generation,
							moved,
							own.lastReplay
						)
					end
				end
			elseif message.kind == "waiting" then
				status = "duel full: waiting for a free slot"
			end
		end)
	)
	table.insert(
		connections,
		poseRemote.OnClientEvent:Connect(function(data: any)
			local pose = DuelNet.decodePose(data)
			if pose then
				poses:push(pose, os.clock())
			end
		end)
	)
	control:FireServer("hello")

	-- Every slot's robot exists from the start (hidden until its fighter shows up), so nothing waits for the rig inside
	-- the render step.
	for slot = 1, #Duel.SlotNames do
		viewFor(slot):setVisible(false)
	end

	local input = Input.new({
		onRecover = function()
			pendingRecover = true
		end,
		onReset = function()
			notice = "R: no reset in a duel (practice mode only)"
		end,
		onDebugToggle = function()
			local visible = debugView:toggle()
			if mySlot then
				viewFor(mySlot):setColliderVisible(visible)
			end
		end,
		onCursorToggle = function()
			cameraRig:toggleCursor()
		end,
		onViewToggle = function()
			cameraRig:toggleView()
		end,
	}, nil)
	table.insert(
		connections,
		UserInputService.WindowFocusReleased:Connect(function()
			pendingRecover = false
		end)
	)

	local function netLine(): string
		local own = prediction
		if own == nil or mySlot == nil then
			return "duel      " .. status
		end
		local serverSelf = poses:latest(mySlot :: number)
		local behind = own.seq - own.serverSeq
		local opponents = {}
		for slot in poses.slots do
			if slot ~= mySlot then
				local latest = poses:latest(slot)
				if latest then
					table.insert(
						opponents,
						string.format("%s %s%s", slotName(slot), latest.mode, if latest.stale then " (input stale)" else "")
					)
				end
			end
		end
		return string.format(
			"duel      you %s  seq %d  server at %d (%d behind, %.0f ms)%s  sent %d\n"
				.. "          corrections %d (gen %d, %d rebased, last %.3f studs, %d replayed)  snapshots %d (late %d)  delay %.0f ms\n"
				.. "          opponents %s  (%s)",
			slotName(mySlot :: number),
			own.seq,
			own.serverSeq,
			behind,
			behind / Tuning.Simulation.StepRate * 1000,
			if serverSelf and serverSelf.stale then "  SERVER STEPPING NEUTRAL" else "",
			sent,
			own.corrections,
			own.generation,
			own.rebases,
			own.lastError,
			own.lastReplay,
			poses.received,
			poses.late,
			Duel.InterpDelay * 1000,
			if #opponents > 0 then table.concat(opponents, ", ") else "none",
			notice
		)
	end

	RunService:BindToRenderStep(RENDER_STEP_NAME, Enum.RenderPriority.Camera.Value + 1, function(frameTime: number)
		if frameTime > 0 then
			frameRate += (1 / frameTime - frameRate) * 0.05
		end
		local move2 = input:getMove()
		local forward, right = cameraRig:basis()
		local move = forward * move2.Y + right * move2.X
		local sprint = input:isSprinting()
		local pitch = cameraRig:aimPitch()

		-- Own fighter: predict each fixed step with the record that is sent.
		local own = prediction
		if own ~= nil then
			fixed:advance(frameTime, function(dt: number)
				local tick = DuelNet.quantize(move, sprint, forward, pitch, pendingRecover)
				pendingRecover = false
				own:step(tick, dt)
			end)
			if mySlot then
				local serverSelf = poses:latest(mySlot :: number)
				if serverSelf then
					own:acknowledge(serverSelf.lastSeq)
				end
			end
			sinceSend += frameTime
			if sinceSend >= 1 / Duel.SendRate then
				sinceSend = 0
				local packet = own:packet()
				if packet then
					inputRemote:FireServer(DuelNet.encodeInput(packet))
					sent += 1
				end
			end
		end

		-- Every fighter in a snapshot that is not this client's is drawn from the snapshots; empty slots are hidden.
		local renderTime = poses:renderTime(os.clock())
		for slot = 1, #Duel.SlotNames do
			if slot ~= mySlot then
				local state, latest, aim = poses:sample(slot, renderTime)
				if state ~= nil and latest ~= nil then
					local view = viewFor(slot)
					view:setVisible(true)
					shown[slot] = state
					local source = sources[slot]
					if source == nil then
						source = RobotView.viewOnly(function()
							return shown[slot] :: Controller.State
						end)
						sources[slot] = source
					end
					if drawnAssignment[slot] ~= latest.assignment then
						-- A new slot assignment (another player, or the same one reconnecting, even when this client never
						-- saw the slot empty): never inherit the last fighter's head and torso aim, ragdoll or get-up.
						-- endRagdoll(false), not true: freezing would keep the old body's pose for a get-up blend.
						view:endRagdoll(false)
						view.getUpFrom = nil
						Posture.reset(view.posture)
						drawnAssignment[slot] = latest.assignment
					end
					view:update(source :: RobotView.Source, frameTime, aim, nil)
					setTag(view, slotName(slot) .. " · " .. displayName(latest.userId), slotColor(slot))
				elseif views[slot] then
					drawnAssignment[slot] = nil
					views[slot]:setVisible(false)
				end
			end
		end

		local state = if controller then (controller :: Controller.Controller):getState() else nil
		local standing = state ~= nil and (state.mode == "Upright" or state.mode == "Stumble")
		if state ~= nil and mySlot ~= nil and cachedOwnSource ~= nil then
			local view = viewFor(mySlot :: number)
			view:setVisible(true)
			view:update(cachedOwnSource :: RobotView.Source, frameTime, { direction = forward, pitch = pitch }, nil)
			cameraRig:update(frameTime, state.position, state.facing, standing, state.velocity.Magnitude, view:getHead())
			view:setHeadHidden(cameraRig:isFirstPerson())
		else
			local spawn = Arena.spawnFrom(arena) or Tuning.Arena.SpawnPosition
			cameraRig:update(frameTime, spawn, Tuning.Arena.SpawnFacing, false, 0, nil)
		end

		-- HUD: the crosshair, and who is who.
		throwView:update(nil, nil, nil, "Idle")
		local opponentCount = 0
		for slot in poses.slots do
			if slot ~= mySlot then
				opponentCount += 1
			end
		end
		if mySlot ~= nil then
			status = string.format(
				"DUEL  ·  you are %s%s",
				slotName(mySlot :: number),
				if opponentCount > 0 then "" else "  ·  waiting for an opponent"
			)
		end
		throwView:setInjury(status, false)
		if state ~= nil then
			debugView:update(state, math.floor(frameRate + 0.5), netLine())
		end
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
		for _, connection in connections do
			connection:Disconnect()
		end
		input:destroy()
		throwView:destroy()
		debugView:destroy()
		for _, view in views do
			view:destroy()
		end
		cameraRig:release()
	end
	script.Destroying:Connect(cleanup)
	player.AncestryChanged:Connect(function(_, parent)
		if parent == nil then
			cleanup()
		end
	end)
end

return DuelClient
