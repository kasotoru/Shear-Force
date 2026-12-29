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
-- Phase 2: the sword and the rock are shared. E, the right button and the left button become edges inside the same
-- records (DuelNet flags); the server owns the items (DuelItems). This client only predicts its own hand (a ring of its
-- records replayed over each server snapshot), draws every item from server-confirmed state, shows a pickup cue and the
-- throw preview. The practice robot and its debug keys do not exist here.
-- Phase 6: on touch (UserInputService.PreferredInput) TouchControls adds a two-thumb layout whose buttons call the very same
-- handlers as the keys and mouse buttons below, and whose aim drag joins the mouse delta in CameraRig.sampleInput.
-- Phase 3 (Pass 4): the left button is one primary edge pair (down, up) inside the same records; the server decides a throw
-- (a power is pending) or a sword cut, owns the blade sweep and the contacts, and replicates each fighter's Swing state and
-- last hit. This client predicts its own cut (a Swing with no scene, stepped by the same records and rebuilt from the server's
-- Swing at the snapshot's lastSeq), draws the opponent's cut from its replicated state, and shows each fighter's hit cue once.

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
local Pickups = require(Shared:WaitForChild("Pickups"))
local PickupAssets = require(Shared:WaitForChild("PickupAssets"))
local ItemFlight = require(Shared:WaitForChild("ItemFlight"))
local DuelItems = require(Shared:WaitForChild("DuelItems"))
local DuelEdges = require(Shared:WaitForChild("DuelEdges"))
local Swing = require(Shared:WaitForChild("Swing"))
local FighterBody = require(Shared:WaitForChild("FighterBody"))
local DuelInjury = require(Shared:WaitForChild("DuelInjury"))
local PracticeTarget = require(Shared:WaitForChild("PracticeTarget"))
local Damage = require(Shared:WaitForChild("Damage"))
local ReleaseSample = require(Shared:WaitForChild("ReleaseSample"))
local SwingCue = require(Shared:WaitForChild("SwingCue"))
local Shove = require(Shared:WaitForChild("Shove"))

local Input = require(script.Parent:WaitForChild("Input"))
local CameraRig = require(script.Parent:WaitForChild("CameraRig"))
local RobotView = require(script.Parent:WaitForChild("RobotView"))
local DebugView = require(script.Parent:WaitForChild("DebugView"))
local ThrowView = require(script.Parent:WaitForChild("ThrowView"))
local PickupView = require(script.Parent:WaitForChild("PickupView"))
local StrikeView = require(script.Parent:WaitForChild("StrikeView"))
local TouchControls = require(script.Parent:WaitForChild("TouchControls"))

local Duel = Tuning.Duel
local RENDER_STEP_NAME = "ShearForceDuel"
local TAG_NAME = "ShearForceDuelTag"

local DuelClient = {}

-- One own record kept for replaying the hand: what was stepped, with the dt and whether the robot was on its feet then.
-- (with the swing's pivot, `waist`, so a replay sweeps the same trail)
-- `body` is a copy of the state after the step, for the swing's combat shoulder.
type HandRecord = DuelEdges.Record & { body: Controller.State }

local function slotName(slot: number): string
	return Duel.SlotNames[slot] or ("P" .. slot)
end

local function slotColor(slot: number): Color3
	local rgb = Duel.VisorColors[slot] or { 255, 255, 255 }
	return Color3.fromRGB(rgb[1], rgb[2], rgb[3])
end

-- A pose fighter's six component damages in PracticeTarget.REGIONS order (zeros from a server that sends none).
local function damageOf(fighter: DuelNet.PoseFighter): { number }
	return fighter.damage or { 0, 0, 0, 0, 0, 0 }
end

-- The grip hand's name for an injury: "Right", "Left", and "Right" when no arm is left (nothing is held then).
local function gripName(injury: DuelInjury.DuelInjury): string
	return if injury:gripSide() == -1 then "Left" else "Right"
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
	local cameraRig = CameraRig.new(Tuning.Arena.SpawnFacing, Tuning.Camera.Duel)
	cameraRig:setWorld(world)
	local debugView = DebugView.new(true)
	local throwView = ThrowView.new()
	local pickupView = PickupView.new()
	-- A display-only mirror of the item pool: its items' status, position and axes are overwritten each frame from the
	-- server's snapshots (never stepped here), so PickupView, the solo findTarget and the preview reuse the Pickups code.
	local mirror = Pickups.new(world, pickupView.available)
	local itemByOrder: { [number]: Pickups.Item } = {}
	for _, item in mirror.items do
		itemByOrder[item.order] = item
	end
	local heldPoses: { [string]: CFrame } = {} -- reused every frame
	local previewPath: ItemFlight.Prediction = { points = {}, contact = nil, normal = nil } -- reused every frame
	local pickupTarget: Pickups.Target? = nil -- what the camera centre selected last frame (confirmed-eligible only)
	local poses = PoseBuffer.new()
	local views: { [number]: RobotView.RobotView } = {}
	-- Per opponent slot: the state drawn this frame, and the view-only source reading it (made once).
	local shown: { [number]: Controller.State } = {}
	local sources: { [number]: RobotView.Source } = {}
	-- Per opponent slot: the server's assignment id its view last drew, so a replacement (or reconnected) fighter starts
	-- from a neutral posture with no ragdoll or get-up left over.
	local drawnAssignment: { [number]: number } = {}

	local mySlot: number? = nil
	local myAssignment: number? = nil -- the server's assignment id for this client's current fighter
	local controller: Controller.Controller? = nil
	local prediction: Prediction.Prediction? = nil
	local status = "connecting to the duel..."
	local notice = ""
	local pendingRecover = false
	local sinceSend = 0
	local sent = 0
	local frameRate = 60

	-- Own hand. `hand` is the prediction: the server's hand at the newest snapshot's lastSeq with this client's later
	-- records replayed through DuelItems.stepHand (the same function the server steps). `ring` keeps those records by seq.
	local hand = DuelItems.newHand()
	local ring: { [number]: HandRecord } = {}
	local reconciledFrom: DuelNet.PoseFighter? = nil -- the snapshot `hand` was last rebuilt from
	local handDirty = false -- a correction changed the ring: rebuild
	-- Pass 4 Phase 9: the server swing's `interrupts` counter (a rock broke a preparation) last seen per fighter; a rise plays
	-- the recoil cue once. The own fighter's flag is set at the reconcile and consumed by the own view's update.
	local interruptSeen: { [number]: number } = {}
	local ownInterrupts: number? = nil
	local ownInterrupted = false
	local interruptLine = "" -- the debug panel's note on the newest interruption
	-- Pass 4 Phases 10-11: the owner's Shove timers (stepped by DuelEdges.stepFighter through each record, restored from the
	-- server's pose), the F / SHOVE edge waiting for the next record, and the shove counters last seen per fighter (key 0:
	-- the own fighter) so each shove and each shoved-on is cued once.
	local shove = Shove.new()
	local pendingShove = false
	local ownShoveStarted = false -- the predicted record just started a shove: the push pose plays at once
	local shoveSeen: { [number]: { shoves: number, shoved: number } } = {}
	local shoveLine = "" -- the debug panel's note: timers and the newest result
	local function byteRose(seen: number, now: number): boolean
		local gain = (now - seen) % 256
		return gain >= 1 and gain < 128
	end
	local function interruptRose(seen: number?, now: number): boolean
		local gain = if seen == nil then 0 else (now - seen) % 65536
		return gain >= 1 and gain < 32768
	end
	-- Edges waiting for the next record (each goes into exactly one), and the power key's level.
	local pendingDown, pendingUp, pendingThrow = false, false, false
	local pendingPickup = 0 -- item index of the cue target when E was pressed
	local pendingFeint = false -- Phase 7: Throw Prep pressed while the cut is still drawn (Held): cancel the preparation
	local cancelPending = false -- cancel the pending power (cursor freed, focus lost): up if charging, then down if set
	local powerKeyDown = false
	local handNotice = ""
	-- The launch sample of each throw record, filled once (ReleaseSample) and resent unchanged with every batch that carries
	-- it (keyed by the record's seq; bounded like `ring`). A step only marks the throw; the frame fills it after the camera
	-- update from that same camera. `previewReport` is the quantized body-frame report the throw preview used.
	local throwSamples: { [number]: DuelNet.HandReport } = {}
	local releaseSamples = ReleaseSample.new()
	local previewReport: DuelNet.HandReport? = nil
	-- Phase 3. The own predicted cut (no scene: the server owns contacts) and the left button's release edge.
	local swing = Swing.new(nil)
	-- Pass 4 Phase 9 pose pass: no routine swing words on screen. SwingCue's words are diagnostics only (the debug panel's
	-- swing line): the own fighter's, and the first opponent cut worth naming.
	local cueWord = ""
	local oppCueWord = ""
	local pendingPrimaryUp = false
	local strikeView = StrikeView.new()
	local oppSwings: { [number]: Swing.Swing } = {} -- per opponent slot: the replicated swing state, restored for drawing
	local cueSeen: { [number]: number } = {} -- per slot: the newest hit serial already shown (a first sighting shows nothing)
	local cueCounter = 0
	-- Pass 4 Phase 4: the cut cue of each fighter (own, and per opponent slot, made on first sight), and the newest item
	-- impact serial already shown per item (a first sighting only records it; the server alone says an item hit anything).
	local ownCue = strikeView:newCue(false)
	local oppCues: { [number]: StrikeView.CutCue } = {}
	local impactSeen: { [number]: number } = {}
	local cueLine = "no hits yet"
	-- Pass 4 Task 1: injuries. `injury` is this client's own, from the server's damage array at the newest own snapshot
	-- (reset to intact by an assignment or a rebase until a newer snapshot arrives; `injurySkip` is the snapshot a rebase
	-- superseded, never applied again). Opponents' are cached per pose. `damageSeen` keeps each slot's two newest
	-- distinct damage arrays, so a hit cue can show what it did.
	local injury = DuelInjury.new()
	local injurySkip: DuelNet.PoseFighter? = nil
	local destroyedAt: number? = nil -- os.clock() when this client first saw its own fighter destroyed
	local oppInjury: { [number]: { pose: DuelNet.PoseFighter, injury: DuelInjury.DuelInjury } } = {}
	local damageSeen: { [number]: { pose: DuelNet.PoseFighter, previous: { number }, current: { number } } } = {}

	local function onFeetMode(mode: string): boolean
		return mode == "Upright" or mode == "Stumble"
	end

	-- One record through the hand AND the cut, in the server's order (DuelEdges.stepFighter, shared with the offline specs).
	-- A throw leaves the hand empty; the item itself is drawn only when the server confirms it.
	local function stepFighterWith(target: DuelItems.Hand, cut: Swing.Swing, record: HandRecord): string
		cut.shoulderSource = function(aim: Swing.Aim, side: number): Vector3
			return FighterBody.combatShoulder(record.body, aim, side)
		end
		return DuelEdges.stepFighter(target, cut, record)
	end

	-- Whether this record is a throw as the server will decide it (the hand steps, on a copy, to a throw).
	local function predictsThrow(record: HandRecord): boolean
		return DuelEdges.predictsThrow(hand, swing, record)
	end

	-- The hand report: the held item's pivot pose (PickupAssets.heldCFrame at the own robot's right grip) and the camera
	-- origin, in the body frame of `state` (the predicted state). The preview maps it back through the wire's own
	-- quantization (DuelNet.quantizeHand), so it computes with what the server decodes.
	local function handReport(
		state: { position: Vector3, facing: Vector3 },
		item: Pickups.Item,
		ownView: RobotView.RobotView
	): DuelNet.HandReport
		local pivot = PickupAssets.heldCFrame(item.def, ownView:getGrip(gripName(injury)))
		local at, facing = state.position, state.facing
		return {
			item = DuelNet.toBody(at, facing, pivot.Position, true),
			right = DuelNet.toBody(at, facing, pivot.RightVector, false),
			up = DuelNet.toBody(at, facing, pivot.UpVector, false),
			view = DuelNet.toBody(at, facing, workspace.CurrentCamera.CFrame.Position, true),
		}
	end

	local function resetHandPrediction()
		table.clear(ring)
		table.clear(throwSamples)
		releaseSamples:clear()
		previewReport = nil
		hand = DuelItems.newHand()
		swing = Swing.new(nil)
		strikeView:clear()
		StrikeView.clearCue(ownCue)
		reconciledFrom = nil
		handDirty = false
		ownInterrupts, ownInterrupted = nil, false
		interruptLine, shoveLine = "", ""
		Shove.reset(shove)
		pendingShove, ownShoveStarted = false, false
		shoveSeen[0] = nil
		pendingDown, pendingUp, pendingThrow, pendingPickup = false, false, false, 0
		pendingPrimaryUp = false
		pendingFeint = false
		cancelPending = false
		injury = DuelInjury.new()
		injurySkip = nil
		destroyedAt = nil
	end

	-- Rebuild the hand from the newest snapshot of this fighter: its hand at lastSeq, then every own record after it.
	local function reconcileHand(serverSelf: DuelNet.PoseFighter, own: Prediction.Prediction)
		reconciledFrom = serverSelf
		handDirty = false
		hand = DuelItems.copyHand(serverSelf.hand)
		-- The injuries in force at lastSeq (a snapshot a rebase superseded is not applied): the legs and destruction go into
		-- the predicted controller, the limits into the cut and the throw cap into every replayed record.
		if serverSelf ~= injurySkip then
			injury = DuelInjury.fromDamage(damageOf(serverSelf))
			own:mirrorInjury(serverSelf.legMissing, serverSelf.destroyed or injury:destroyed(), tostring(injury.damage.downBy))
			if injury:destroyed() then
				destroyedAt = destroyedAt or os.clock()
			else
				destroyedAt = nil
			end
		end
		local cap = injury:throwCap()
		-- The cut: the server's Swing at lastSeq (a server without one leaves it Idle), then the same records on top.
		local snapshot: any = (serverSelf :: any).swing
		if snapshot ~= nil then
			Swing.restore(swing, snapshot)
			-- A rock broke the preparation: the restored swing is the interrupted Recovery and the replay below cannot start a
			-- cut on it (a release does nothing outside Held, a press needs a new edge), so no predicted cut survives.
			local interrupts: number = (snapshot :: any).interrupts or 0
			if interruptRose(ownInterrupts, interrupts) then
				ownInterrupted = true
			end
			ownInterrupts = interrupts
		else
			swing:cancel("no server swing")
		end
		swing:setLimits(injury:gripSide() or 1, injury:canCommit(), injury:canSwing())
		-- The shove timers at lastSeq (the server's), then the same records on top.
		local pose: any = (serverSelf :: any).shove
		-- A pose no newer than the last correction never overrides its timers (poses carry no generation: one from
		-- before a rebase can arrive after it). Behind a correction its timers only start the replay below.
		local fresh = pose ~= nil and own:acceptsPose(serverSelf.lastSeq)
		if pose ~= nil and (fresh or own.authority ~= nil) then
			Shove.restore(shove, pose.cooldown, pose.recovery)
		end
		for seq = serverSelf.lastSeq + 1, own.seq do
			local record = ring[seq]
			if record ~= nil then
				record.cap = cap
				local authority = own.authority
				if authority ~= nil and seq == authority.seq + 1 then
					Shove.restore(shove, authority.cooldown, authority.recovery) -- newer than this (stale) pose
				end
				local cooldownBefore = shove.cooldown
				stepFighterWith(hand, swing, record)
				own:noteShove(seq, shove.cooldown > cooldownBefore + 1e-6)
			end
		end
		-- After the records noted their shoves: scales (and, if a replayed one changed, the body) from the server's timers.
		if fresh then
			own:rescale(serverSelf.lastSeq, pose.cooldown, pose.recovery)
		end
		-- A rejected pose with nothing to replay past the correction leaves its own timers standing.
		local timers = own.timers
		local authority = own.authority
		if timers ~= nil and (fresh or (authority ~= nil and own.seq <= authority.seq)) then
			Shove.restore(shove, timers.cooldown, timers.recovery)
		end
	end

	-- This client's own fighter in the newest snapshot, only if it is the current assignment: a late snapshot of the
	-- previous occupant (this player before a rejoin) never feeds the new fighter's hand, items or reconcile.
	local function ownLatest(): DuelNet.PoseFighter?
		if mySlot == nil then
			return nil
		end
		local latest = poses:latest(mySlot :: number)
		if latest ~= nil and myAssignment ~= nil and latest.assignment ~= myAssignment then
			return nil
		end
		return latest
	end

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
	local touchControls: TouchControls.TouchControls? = nil -- made after the input handlers below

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
				resetHandPrediction()
				if touchControls ~= nil then
					touchControls:cancelAll() -- after the reset: held buttons' releases reach the new fighter's handlers once
				end
				if mySlot ~= nil and mySlot ~= slot and views[mySlot] then
					setTag(views[mySlot], nil, slotColor(mySlot))
					views[mySlot]:clearFlash()
				end
				if views[slot] then
					views[slot]:clearFlash() -- a reused view starts untinted for the new fighter
				end
				mySlot = slot
				injurySkip = poses:latest(slot) -- a snapshot from before this assignment never feeds its injuries
				-- The slot's previous occupant's cue serial and damage history never carry over (a first sighting shows nothing).
				cueSeen[slot], damageSeen[slot], oppInjury[slot] = nil, nil, nil
				-- impactSeen is kept: item impact serials are per item for the whole server session, so an observer that
				-- continues across a reassignment must still draw the next fresh serials.
				myAssignment = if type(message.assignment) == "number" then message.assignment else nil
				fixed:reset()
				cameraRig:snap(facing)
				notice = "assigned " .. slotName(slot)
			elseif message.kind == "correction" then
				local own = prediction
				if own ~= nil then
					local applied = own.corrections
					local rebasedBefore = own.rebases
					local moved = own:correct(
						message.seq :: number,
						message.state,
						message.generation :: number,
						message.rebase == true,
						nil,
						message.shove
					)
					if own.corrections > applied then
						local timers = own.timers
						if timers ~= nil then
							Shove.restore(shove, timers.cooldown, timers.recovery) -- the next live step's, before the next pose
						end
						-- The correction renumbered or dropped records: keep the ring in step with Prediction.ticks (a rebase drops
						-- every unconfirmed record; a replay keeps those up to own.seq).
						if own.rebases > rebasedBefore then
							-- A rebase carries the server's state. When it holds fewer losses than the snapshot in force (the
							-- 5 s restore), that snapshot must not re-apply them: start intact until a newer one arrives.
							local newest = if mySlot then poses:latest(mySlot) else nil
							if newest ~= nil then
								local cs = own.controller:getState()
								local poseValues = DuelInjury.fromDamage(damageOf(newest)):values()
								if
									DuelEdges.supersededBy(
										DuelEdges.rebaseValues(poseValues, cs.destroyed ~= nil, cs.legMissing),
										poseValues
									)
								then
									injury = DuelInjury.new()
									injurySkip = newest
									destroyedAt = nil
								end
							end
							table.clear(ring)
							table.clear(throwSamples)
						else
							for seq in ring do
								if seq > own.seq then
									ring[seq] = nil
								end
							end
							for seq in throwSamples do
								if seq > own.seq then
									throwSamples[seq] = nil
								end
							end
						end
						handDirty = true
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

	local handlers: { [string]: () -> () } = {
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
			if cameraRig:toggleCursor() then
				-- Cancellation wins over queued input: drop the queued charge, release and throw edges.
				pendingDown, pendingUp, pendingThrow, pendingPrimaryUp = false, false, false, false
				pendingFeint, pendingShove = false, false
				powerKeyDown = false
				cancelPending = true
			end
		end,
		onViewToggle = function()
			cameraRig:toggleView()
		end,
		-- E: pick up the cue's target (the render step sets it, and only with a server-confirmed empty hand on the feet).
		onPickUp = function()
			local chosen = pickupTarget
			local item = if chosen then mirror.byId[chosen.id] else nil
			if item == nil then
				handNotice = "nothing to pick up"
				return
			end
			pendingPickup = item.order
			handNotice = "pick up " .. item.id
		end,
		-- Right button: power charge (edge down), power set (edge up). Only on the feet with the cursor locked.
		onPowerPressed = function()
			powerKeyDown = true
			local own = controller
			if own == nil or not onFeetMode(own:getState().mode) or cameraRig.cursorFree then
				pendingDown, pendingThrow = false, false
				cancelPending = true
				return
			end
			local outcome = DuelEdges.throwPrepPress(swing.phase, pendingPrimaryUp)
			if outcome == "feint" then
				-- Phase 7: before the release the preparation can be taken back. The press only cancels (no charge starts).
				pendingFeint = true
				handNotice = "cut cancelled"
				return
			elseif outcome == "committed" or outcome == "busy" then
				handNotice = "throw blocked: cut committed"
				return
			end
			pendingDown = true
		end,
		onPowerReleased = function()
			powerKeyDown = false
			pendingUp = true
		end,
		-- F: shove (a short push). Only Upright (the server's rule: not while stumbling) with the cursor locked; the server
		-- decides whether it reaches anyone.
		onShove = function()
			local own = controller
			if own ~= nil and own:getState().mode == "Upright" and not cameraRig.cursorFree then
				pendingShove = true
			end
		end,
		-- Left button down: always the primary edge when the robot can act; the server (and this client's prediction of it)
		-- throws from a pending power and otherwise starts a cut with the sword.
		onThrow = function()
			local own = controller
			if own ~= nil and onFeetMode(own:getState().mode) and not cameraRig.cursorFree then
				pendingThrow = true
			end
		end,
		-- Left button up: a tap lets the quick cut go, a hold the committed cut (the server decides from the held time).
		onThrowReleased = function()
			if DuelEdges.acceptsPrimaryUp(pendingFeint) then
				pendingPrimaryUp = true
			end
		end,
	}
	local input = Input.new(handlers, nil)
	-- Focus loss: drop every queued edge and cancel a pending power. Touch fingers follow (the reset first, then their releases).
	local function focusReset()
		pendingRecover = false
		pendingDown, pendingUp, pendingThrow, pendingPickup = false, false, false, 0
		pendingPrimaryUp = false
		pendingFeint, pendingShove = false, false
		powerKeyDown = false
		cancelPending = true
	end
	-- The touch layout calls the same functions as the InputActions above (one press or release each).
	local touch = TouchControls.new(handlers, focusReset)
	touchControls = touch
	input:setTouchSource(touch.gestures)
	table.insert(
		connections,
		UserInputService.WindowFocusReleased:Connect(function()
			focusReset()
			touch:cancelAll()
		end)
	)

	-- A fighter's injuries: this client's own, or an opponent's built once per snapshot from its damage array.
	local function injuryOf(slot: number, fighter: DuelNet.PoseFighter): DuelInjury.DuelInjury
		if slot == mySlot then
			return injury
		end
		local cached = oppInjury[slot]
		if cached == nil or cached.pose ~= fighter then
			cached = { pose = fighter, injury = DuelInjury.fromDamage(damageOf(fighter)) }
			oppInjury[slot] = cached
		end
		return cached.injury
	end

	-- Keep each slot's two newest distinct damage arrays (a hit cue's outcome is the change between them).
	local function trackDamage(slot: number, fighter: DuelNet.PoseFighter)
		local seen = damageSeen[slot]
		local current = damageOf(fighter)
		if seen == nil then
			damageSeen[slot] = { pose = fighter, previous = current, current = current }
		elseif seen.pose ~= fighter then
			seen.pose, seen.previous, seen.current = fighter, seen.current, current
		end
	end

	-- What a hit by `attacker` on `region` did, from the other fighter's damage arrays before and after (nil when unknown).
	local function outcomeOf(attacker: number, cue: any): Damage.Event?
		for slot, seen in damageSeen do
			if slot ~= attacker then
				local event = DuelEdges.cueDamage(seen.previous, seen.current, cue.region)
				if event ~= nil then
					event.result, event.cut = cue.result, cue.cut
					return event
				end
			end
		end
		return nil
	end

	-- One short phrase for F3: what a fighter has lost.
	local function describeInjury(fighterInjury: DuelInjury.DuelInjury): string
		local lost = {}
		for _, id in PracticeTarget.REGIONS do
			if fighterInjury:isBroken(id) then
				table.insert(lost, id)
			end
		end
		return if #lost == 0 then "intact" else "lost " .. table.concat(lost, "+")
	end

	-- The own fighter's HUD line: what is lost and how that plays; the destruction countdown.
	local function injuryText(): (string, boolean)
		local destroyed = injury:destroyed()
		local seen = if destroyed then os.clock() - (destroyedAt or os.clock()) else nil
		return DuelEdges.injuryNotice(injury:values(), seen), destroyed
	end

	-- A fighter's newest hit (PoseFighter.lastHit), once per new serial: the impact marker and its label, on every client.
	-- The first snapshot of a fighter only records its serial (a hit from before this client saw it is not replayed).
	local function showCue(slot: number, fighter: DuelNet.PoseFighter)
		local cue: any = (fighter :: any).lastHit
		local seen = cueSeen[slot]
		if seen == nil then
			cueSeen[slot] = if cue then cue.serial else 0
			return
		end
		if cue == nil or cue.serial == seen then
			return
		end
		cueSeen[slot] = cue.serial
		cueCounter += 1
		local hit: any = {
			serial = cueCounter, -- one counter for every fighter's cues: StrikeView shows each serial once
			region = cue.region,
			part = cue.part,
			result = cue.result,
			point = cue.point,
			cut = cue.cut,
		}
		strikeView:showHit(hit, outcomeOf(slot, cue))
		cueLine = string.format(
			"%s %s cut #%d: %s  (%s)",
			slotName(slot),
			string.lower(cue.cut),
			cue.swing,
			if cue.region then cue.region .. " " .. cue.result else "stopped by " .. cue.part, -- result: clean | glance | hilt
			cue.part
		)
	end

	-- Pass 4 Phase 4: an item's impact, from the server's cue only (PoseItem.impacts), each new serial once, in order, on every
	-- client alike. On a fighter: the burst, "ROCK -> HEAD" and a flash on the struck region; the arena: a dust puff. The
	-- duel draws no local impact reaction of its own, so one physical impact gives one reaction. A first sighting only
	-- records the serial; a lower serial (the item was reset) records without showing.
	local function showItemImpacts(items: { [number]: DuelNet.PoseItem }?)
		if items == nil then
			return
		end
		for key, item in items do
			local impacts: { DuelEdges.ImpactInfo }? = item.impacts or (if item.impact then { item.impact } else nil)
			local seen, list = DuelEdges.impactSteps(impactSeen[key], impacts)
			if seen ~= nil then
				impactSeen[key] = seen
			end
			for _, fresh in list do
				local onFighter = fresh.target ~= 0
				strikeView:showImpact(
					fresh.point,
					onFighter,
					DuelEdges.impactLabel(item.id, fresh.target, fresh.region),
					DuelEdges.impactStrength(fresh.speed)
				)
				-- The region flash only for the fighter the impact hit: a replacement in a reused slot has another assignment.
				local current: number? = if fresh.target == mySlot then myAssignment else drawnAssignment[fresh.target]
				local struck: RobotView.RobotView? = if onFighter and DuelEdges.impactAttributed(fresh, current)
					then views[fresh.target]
					else nil
				if struck ~= nil and fresh.region ~= nil then
					struck:flashRegion(fresh.region, Color3.fromRGB(150, 210, 255), 0.35)
				end
			end
		end
	end

	local function swingText(): string
		local phase = swing.phase
		local own = if phase == "Idle" then "idle" else string.format("%s%s", phase, if swing.kind then " " .. swing.kind else "")
		local server = ownLatest()
		local replicated: any = if server then (server :: any).swing else nil
		local theirs = {}
		for slot, scratch in oppSwings do
			if scratch.phase ~= "Idle" then
				table.insert(theirs, string.format("%s %s", slotName(slot), scratch.phase))
			end
		end
		return string.format(
			'swing     you %s%s  quick %d committed %d  opponents %s  cue "%s" / foe "%s"  rock: %s  shove cd %.2f rec %.2f (%s)  last hit: %s',
			own,
			if replicated ~= nil then string.format("  (server %s)", tostring(replicated.phase)) else "",
			swing.quick,
			swing.committed,
			if #theirs > 0 then table.concat(theirs, ", ") else "idle",
			cueWord,
			oppCueWord,
			if interruptLine ~= "" then interruptLine else "-",
			shove.cooldown,
			shove.recovery,
			if shoveLine ~= "" then shoveLine else "-",
			cueLine
		)
	end

	local function netLine(): string
		local own = prediction
		if own == nil or mySlot == nil then
			return "duel      " .. status
		end
		local serverSelf = ownLatest()
		local itemParts = {}
		for _, item in mirror.items do
			table.insert(itemParts, item.id .. " " .. string.lower(item.status))
		end
		local def = if hand.held ~= 0 then Pickups.defs()[hand.held] else nil
		local handLine = string.format(
			"hand %s %s %.0f%%  (server held %d)  items %s  %s",
			if def then def.id else "empty",
			hand.mode,
			(if def then DuelItems.charge(hand, def, injury:throwCap()) else 0) * 100,
			if serverSelf then serverSelf.hand.held else 0,
			table.concat(itemParts, ", "),
			handNotice
		)
		local oppInjuryParts = {}
		for slot in poses.slots do
			local latest = poses:latest(slot)
			if slot ~= mySlot and latest then
				table.insert(oppInjuryParts, string.format("%s %s", slotName(slot), describeInjury(injuryOf(slot, latest))))
			end
		end
		local injuryLine = string.format(
			"injury    you %s%s  opponents %s",
			describeInjury(injury),
			if injury:destroyed() then "" else string.format(", throw cap %d%%", math.floor(injury:throwCap() * 100 + 0.5)),
			if #oppInjuryParts > 0 then table.concat(oppInjuryParts, ", ") else "none"
		)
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
				.. "          opponents %s  (%s)\n"
				.. "          %s\n"
				.. "          %s\n"
				.. "          %s",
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
			notice,
			handLine,
			swingText(),
			injuryLine
		)
	end

	RunService:BindToRenderStep(RENDER_STEP_NAME, Enum.RenderPriority.Camera.Value + 1, function(frameTime: number)
		if frameTime > 0 then
			frameRate += (1 / frameTime - frameRate) * 0.05
		end
		-- Aim sampling rule: the mouse (and the touch aim drag) is sampled ONCE, here at the start of the frame. Every record
		-- made this frame (zero, one or many fixed steps) carries this same aim, the camera renders it (CameraRig.update does
		-- not re-read the mouse), and the preview uses it. A release is the throw record's own tick; its launch origin is the
		-- camera that rendered that same sample (post-update, including a shortened boom or the first-person eye): a step
		-- only marks the throw, and releaseSamples:fill below builds the sample after the camera update.
		cameraRig:addAimDelta(touch:takeAimDelta())
		cameraRig:sampleInput()
		local move2 = input:getMove()
		local forward, right = cameraRig:basis()
		local move = forward * move2.Y + right * move2.X
		local sprint = input:isSprinting()
		local pitch = cameraRig:aimPitch()

		-- Own fighter: predict each fixed step with the record that is sent.
		local own = prediction
		if own ~= nil then
			fixed:advance(frameTime, function(dt: number)
				-- This record's edges (each goes into exactly one record); DuelEdges decides them, and a pending cancel
				-- beats any queued charge or throw (see DuelEdges).
				local actions: DuelNet.Actions?
				actions, cancelPending = DuelEdges.build({
					pendingDown = pendingDown,
					pendingUp = pendingUp,
					pendingThrow = pendingThrow,
					pendingPickup = pendingPickup,
					cancelPending = cancelPending,
					powerKeyDown = powerKeyDown,
					handMode = hand.mode,
					held = hand.held,
					pendingPrimaryUp = pendingPrimaryUp,
					swingPhase = swing.phase,
					pendingFeint = pendingFeint,
					pendingShove = pendingShove,
				})
				pendingDown, pendingUp, pendingThrow, pendingPickup = false, false, false, 0
				pendingPrimaryUp = false
				pendingFeint = false
				pendingShove = false
				local tick = DuelNet.quantize(move, sprint, forward, pitch, pendingRecover, actions)
				pendingRecover = false
				-- The shove's recovery slows the mover: the scale in force before this record steps the timers (Shove.moveScale).
				own:step(tick, dt, Shove.moveScale(shove))
				local after = own.controller:getState()
				local record: HandRecord = {
					tick = tick,
					dt = dt,
					onFeet = onFeetMode(after.mode),
					waist = Swing.waist(after.position, after.crouch, after.stumbleBlend),
					cap = injury:throwCap(),
					shove = shove,
					upright = after.mode == "Upright",
					body = table.clone(after),
				}
				ring[own.seq] = record
				ring[own.seq - Duel.ReplayTicks] = nil
				throwSamples[own.seq] = nil -- a record number is never reused with a stale sample
				throwSamples[own.seq - Duel.ReplayTicks] = nil
				if predictsThrow(record) then
					-- Mark only: the sample is built after this frame's camera update, in the body frame of THIS record's own
					-- post-step state (what the server decodes with), for the item held before it.
					releaseSamples:mark(own.seq, after.position, after.facing, hand.held)
				end
				local cooldownBefore = shove.cooldown
				stepFighterWith(hand, swing, record)
				own:noteShove(own.seq, shove.cooldown > cooldownBefore + 1e-6)
				if shove.cooldown > cooldownBefore + 1e-6 then
					ownShoveStarted = true -- a shove began in this record: the push pose plays now, not a round trip later
				end
			end)
			if mySlot then
				local serverSelf = ownLatest()
				if serverSelf then
					own:acknowledge(serverSelf.lastSeq)
					for seq in throwSamples do
						if seq <= serverSelf.lastSeq then
							throwSamples[seq] = nil
						end
					end
					if serverSelf ~= reconciledFrom or handDirty then
						reconcileHand(serverSelf, own)
					end
				end
			end
		end

		-- Each slot's damage arrays (every fighter's snapshot, own from the current assignment only), for the cue outcome.
		for slot in poses.slots do
			local fighter = if slot == mySlot then ownLatest() else poses:latest(slot)
			if fighter then
				trackDamage(slot, fighter)
			end
		end

		-- Every fighter in a snapshot that is not this client's is drawn from the snapshots; empty slots are hidden.
		local renderTime = poses:renderTime(os.clock())
		oppCueWord = ""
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
						view:clearFlash() -- the old fighter's tint never carries to the new one
						view.getUpFrom = nil
						Posture.reset(view.posture)
						drawnAssignment[slot] = latest.assignment
						cueSeen[slot] = nil
						oppSwings[slot] = nil
						interruptSeen[slot] = nil
						shoveSeen[slot] = nil
						interruptLine, shoveLine = "", ""
						if oppCues[slot] then
							StrikeView.clearCue(oppCues[slot])
						end
						damageSeen[slot] = nil
						oppInjury[slot] = nil
					end
					-- The opponent's cut from its replicated Swing state (phase, angle, aim), posed on the drawn body.
					local oppPose: Swing.Pose? = nil
					local oppWaist: Vector3? = nil
					local replicated: any = (latest :: any).swing
					if replicated ~= nil and onFeetMode(state.mode) then
						local restored: Swing.Swing = oppSwings[slot] or Swing.new(nil)
						oppSwings[slot] = restored
						Swing.restore(restored, replicated)
						local interrupts: number = (replicated :: any).interrupts or 0
						local rose = interruptRose(interruptSeen[slot], interrupts)
						interruptSeen[slot] = interrupts
						oppWaist = Swing.waist(state.position, state.crouch, state.stumbleBlend)
						oppPose = restored:pose(oppWaist :: Vector3, FighterBody.combatShoulder(state, restored.aim, restored.side))
						local strikeCue = oppCues[slot]
						if strikeCue == nil then
							strikeCue = strikeView:newCue(true)
							oppCues[slot] = strikeCue
						end
						if rose then
							StrikeView.clearCue(strikeCue :: StrikeView.CutCue)
							view:jolt(restored.side)
							interruptLine = string.format("%s knocked", slotName(slot))
						end
						StrikeView.updateCue(strikeCue :: StrikeView.CutCue, restored, oppPose, oppWaist, frameTime, os.clock())
						-- Phase 8: the attacker's cut Recovery names a hilt jam or a cover stop (from its replicated newest hit,
						-- matched to this swing).
						if oppCueWord == "" then
							oppCueWord = SwingCue.opponent(restored :: any, (latest :: any).lastHit).word
						end
					elseif oppCues[slot] then
						StrikeView.clearCue(oppCues[slot])
					end
					local theirShove: any = (latest :: any).shove
					if theirShove ~= nil then
						local seen = shoveSeen[slot]
						if seen == nil then
							shoveSeen[slot] = { shoves = theirShove.shoves, shoved = theirShove.shoved }
						else
							if byteRose(seen.shoves, theirShove.shoves) then
								view:push()
								if theirShove.result == 2 then -- cover: a small puff where the push met the crate
									strikeView:showImpact(state.position + state.facing * 2.4 + Vector3.new(0, 1.2, 0), false, nil, 0.3)
								end
								shoveLine = string.format("%s shove result %d", slotName(slot), theirShove.result)
							end
							if byteRose(seen.shoved, theirShove.shoved) then
								view:flashRegion("Torso", Color3.fromRGB(255, 225, 160), 0.3) -- shoved: the stagger itself comes from the body
							end
							seen.shoves, seen.shoved = theirShove.shoves, theirShove.shoved
						end
					end
					view:setBroken(injuryOf(slot, latest):broken())
					view:update(source :: RobotView.Source, frameTime, aim, oppPose)
					showCue(slot, latest)
					setTag(view, slotName(slot) .. " · " .. displayName(latest.userId), slotColor(slot))
				elseif views[slot] then
					drawnAssignment[slot] = nil
					if oppCues[slot] then
						StrikeView.clearCue(oppCues[slot])
					end
					views[slot]:setVisible(false)
				end
			end
		end

		local state = if controller then (controller :: Controller.Controller):getState() else nil
		local standing = state ~= nil and (state.mode == "Upright" or state.mode == "Stumble")
		local swingPose: Swing.Pose? = nil
		if state ~= nil and mySlot ~= nil and cachedOwnSource ~= nil then
			local view = viewFor(mySlot :: number)
			view:setVisible(true)
			local ownPose: Swing.Pose? = nil
			swingPose = nil
			if standing and swing:busy() then
				ownPose = swing:pose(
					Swing.waist(state.position, state.crouch, state.stumbleBlend),
					FighterBody.combatShoulder(state, swing.aim, swing.side)
				)
				swingPose = ownPose
			end
			if ownInterrupted then
				-- Pass 4 Phase 9: the server broke the preparation. Nothing of the old cut may linger: the queued feint goes, the
				-- cut cue and its trail go, and the arm recoils (the reconcile already made the swing the interrupted Recovery).
				ownInterrupted = false
				pendingFeint = false
				StrikeView.clearCue(ownCue)
				view:jolt(swing.side)
				interruptLine = "you knocked"
			end
			if ownShoveStarted then
				ownShoveStarted = false
				view:push()
			end
			local mine: any = if mySlot ~= nil then ownLatest() else nil
			if mine ~= nil and mine.shove ~= nil then
				local seen = shoveSeen[0]
				if seen == nil then
					shoveSeen[0] = { shoves = mine.shove.shoves, shoved = mine.shove.shoved }
				else
					if byteRose(seen.shoves, mine.shove.shoves) then
						if mine.shove.result == 2 then
							strikeView:showImpact(state.position + state.facing * 2.4 + Vector3.new(0, 1.2, 0), false, nil, 0.3)
						end
						shoveLine = string.format("you shove result %d", mine.shove.result)
					end
					if byteRose(seen.shoved, mine.shove.shoved) then
						view:flashRegion("Torso", Color3.fromRGB(255, 225, 160), 0.3)
					end
					seen.shoves, seen.shoved = mine.shove.shoves, mine.shove.shoved
				end
			end
			view:setBroken(injury:broken())
			view:update(cachedOwnSource :: RobotView.Source, frameTime, { direction = forward, pitch = pitch }, ownPose)
			cameraRig:update(frameTime, state.position, state.facing, standing, state.velocity.Magnitude, view:getHead())
			view:setHeadHidden(cameraRig:isFirstPerson())
		else
			local spawn = Arena.spawnFrom(arena) or Tuning.Arena.SpawnPosition
			cameraRig:update(frameTime, spawn, Tuning.Arena.SpawnFacing, false, 0, nil)
		end

		-- Items, from the server's snapshots at the same render time as the poses. An item the own fighter holds (or just
		-- threw) is taken from the newest snapshot, so a confirmed pickup or throw shows without the interpolation delay.
		-- A held item is drawn at its holder's grip (own robot or the opponent's view); one live instance of each asset.
		local ownFighter = if mySlot then ownLatest() else nil
		if mySlot ~= nil and ownFighter ~= nil then
			showCue(mySlot :: number, ownFighter)
		end
		strikeView:update(swing, frameTime)
		do
			-- The own cut cue (the predicted swing follows the server's rule) and its HUD word while busy.
			local ownWaist: Vector3? = nil
			if state ~= nil and standing then
				ownWaist = Swing.waist(state.position, state.crouch, state.stumbleBlend)
			end
			StrikeView.updateCue(ownCue, swing, if standing then swingPose else nil, ownWaist, frameTime, os.clock())
			-- The cue words (SwingCue) go to the debug panel only.
			local touchPreferred = UserInputService.PreferredInput == Enum.PreferredInput.Touch
			local ownContact: any = (if mySlot ~= nil then ownLatest() else nil)
			ownContact = if ownContact ~= nil and ownContact.lastHit ~= nil then ownContact.lastHit else (swing :: any).hit
			cueWord = SwingCue.own(swing :: any, touchPreferred, false, ownContact).word
		end
		showItemImpacts(poses:latestItems())
		local sampledItems = poses:sampleItems(renderTime)
		local newestItems = poses:latestItems()
		table.clear(heldPoses)
		local function holderGrip(holder: number): string
			local fighter = if holder == mySlot then ownFighter else poses:latest(holder)
			return if fighter then gripName(injuryOf(holder, fighter)) else "Right"
		end
		for _, item in mirror.items do
			local shownItem = sampledItems[item.order]
			local newestItem = if newestItems then newestItems[item.order] else nil
			if
				newestItem ~= nil
				and mySlot ~= nil
				and (newestItem.holder == mySlot or (shownItem ~= nil and shownItem.holder == mySlot))
			then
				shownItem = newestItem
			end
			if shownItem ~= nil then
				item.status = shownItem.status
				if shownItem.status == "Held" then
					local holderView: RobotView.RobotView? = views[shownItem.holder]
					if holderView ~= nil then
						-- A cut under way poses the sword itself (the view's swordGrip); otherwise it sits in the right hand.
						local swordGrip = holderView:getSwordGrip()
						heldPoses[item.id] = if swordGrip ~= nil
							then swordGrip * CFrame.new(-item.def.GripPoint)
							else PickupAssets.heldCFrame(item.def, holderView:getGrip(holderGrip(shownItem.holder)))
					end
				else
					item.position, item.right, item.up = shownItem.position, shownItem.right, shownItem.up
				end
			end
		end

		-- The pickup cue: the camera centre ray picks a grounded item, only while the server-confirmed hand is empty and the
		-- fighter is on its feet (predicted and confirmed).
		if state ~= nil and standing and ownFighter ~= nil and ownFighter.hand.held == 0 and onFeetMode(ownFighter.mode) then
			local camera = workspace.CurrentCamera.CFrame
			pickupTarget = mirror:findTarget({ origin = camera.Position, direction = camera.LookVector, body = state.position })
		else
			pickupTarget = nil
		end
		local ownView: RobotView.RobotView? = if mySlot then views[mySlot :: number] else nil
		touch:setContext(
			state ~= nil and state.mode == "Fallen" and state.destroyed == nil,
			pickupTarget ~= nil,
			state ~= nil
				and state.mode == "Upright"
				and shove.cooldown <= 1e-9
				and swing.phase == "Idle"
				and hand.mode == "Idle"
				and not pendingThrow
		)
		pickupView:update(mirror, if ownView then ownView:getGrip(gripName(injury)) else CFrame.new(), pickupTarget, false, nil, heldPoses)

		-- HUD: the crosshair, the meter and the throw preview from the predicted hand (the server's hand plus this client's
		-- later records), and who is who. The preview is the launch the server will compute at a throw: the held item's pose,
		-- the quantized aim sample of this frame, the predicted velocity and the local charge. It clears the moment the
		-- hand goes Idle or empty (a confirmed throw, a cancel, a fall or a correction that drops the pending power).
		local heldItem = if hand.held ~= 0 then itemByOrder[hand.held] else nil
		-- The preview look is this frame's aim sample (the frame-start mouse sample the camera renders): equal to the newest
		-- record's aim when steps ran, and what the next record (so a release) carries when none ran.
		local lookTick = DuelNet.quantize(Vector3.new(0, 0, 0), false, forward, pitch, false, nil)
		-- The report is cached whenever a power is pending (drawn or not): a throw record captures it as its launch sample.
		if state ~= nil and heldItem ~= nil and hand.mode ~= "Idle" and ownView ~= nil then
			previewReport = DuelNet.quantizeHand(handReport(state, heldItem, ownView))
		else
			previewReport = nil
		end
		-- Fill every throw record marked this frame (also when no preview is drawn) from this frame's camera, once each.
		releaseSamples:fill(throwSamples, function(entry: ReleaseSample.Entry): DuelNet.HandReport?
			local item = itemByOrder[entry.item]
			if item == nil or ownView == nil then
				return nil -- the server uses its default hold
			end
			return DuelNet.quantizeHand(handReport(entry, item, ownView))
		end)
		local report = previewReport
		if standing and state ~= nil and heldItem ~= nil and hand.mode ~= "Idle" and own ~= nil and ownView ~= nil and report ~= nil then
			local charge = DuelItems.charge(hand, heldItem.def, injury:throwCap())
			local _, power = ItemFlight.power(heldItem.def, charge)
			local launch = DuelItems.throwLaunch(world, heldItem.def, state, report, lookTick, charge)
			ItemFlight.predict(world, heldItem.def, launch, fixed.step, Tuning.Pickups.Preview.MaxTime, previewPath)
			throwView:update(power, previewPath, heldItem.id, hand.mode)
		else
			throwView:update(nil, nil, if heldItem then heldItem.id else nil, "Idle")
		end

		-- Send the input (after the views, so the hand report is built from this frame's grip and camera).
		if own ~= nil then
			sinceSend += frameTime
			if sinceSend >= 1 / Duel.SendRate then
				sinceSend = 0
				local packet = own:packet()
				if packet then
					-- While the server-confirmed hand holds an item: its pivot pose and the camera origin in the body frame of
					-- the predicted state, which is what the server launches or drops from.
					local confirmed = if ownFighter then ownFighter.hand.held else 0
					local held = if confirmed ~= 0 then itemByOrder[confirmed] else nil
					if held ~= nil and state ~= nil and ownView ~= nil then
						packet.hand = handReport(state, held, ownView)
					end
					-- Each throw record's own launch sample, exactly as captured (never rebuilt from this frame).
					local entries: { DuelNet.ThrowSample } = {}
					for seq = packet.first, packet.first + #packet.ticks - 1 do
						local sample = throwSamples[seq]
						if sample ~= nil then
							table.insert(entries, { seq = seq, hand = sample })
						end
					end
					packet.throws = if #entries > 0 then entries else nil
					inputRemote:FireServer(DuelNet.encodeInput(packet))
					sent += 1
				end
			end
		end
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
		local injuryHud, injuryAlert = injuryText()
		if injuryAlert then
			throwView:setInjury(injuryHud, true)
		else
			throwView:setInjury(if injuryHud ~= "" then status .. "\n" .. injuryHud else status, false)
		end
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
		touch:destroy() -- releases held buttons through the handlers, restores the default touch controls
		input:destroy()
		throwView:destroy()
		strikeView:destroy()
		pickupView:destroy()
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
