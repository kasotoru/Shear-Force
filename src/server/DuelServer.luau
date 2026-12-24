--!strict
-- Pass 4: the duel's server side (Tuning.Duel.Mode = "Duel"). Arena.server starts it with the arena's collision layout.
-- The session (Shared/DuelSession.luau) owns both fighters; this script only connects it to players and remotes:
--
--   ReplicatedStorage.ShearForceDuel.Input    UnreliableRemoteEvent, client -> server: DuelNet input packets
--   ReplicatedStorage.ShearForceDuel.Pose     UnreliableRemoteEvent, server -> every client: DuelNet pose snapshots
--   ReplicatedStorage.ShearForceDuel.Control  RemoteEvent (reliable), server -> one client: assign, correction, waiting
--
-- Items (Phase 2): the sword and the rock are one server-owned pool (DuelItems, inside the session), one per authored
-- asset Arena.server found in the Workspace. The server never clones or moves those instances: each client poses its own
-- copy from the Pose snapshots (every fighter's hand and every item's status and pose).
--
-- Players join in order: the first two get slots 1 and 2, a third waits. Leaving (or disconnecting) frees the slot, its
-- queued input and checks go with it, and the first waiting player takes it.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("ShearForce")
local Tuning = require(Shared:WaitForChild("Tuning"))
local World = require(Shared:WaitForChild("World"))
local DuelNet = require(Shared:WaitForChild("DuelNet"))
local DuelSession = require(Shared:WaitForChild("DuelSession"))
local Pickups = require(Shared:WaitForChild("Pickups"))
local PickupAssets = require(Shared:WaitForChild("PickupAssets"))

local FOLDER_NAME = "ShearForceDuel"

return function(layout: { World.LayoutBox }, spawn: Vector3)
	local world = World.fromLayout(layout)
	local center = Vector3.new(0, 0, 0)
	for _, entry in layout do
		if entry.kind == "crate" then
			center = entry.center
			break
		end
	end
	-- An item exists only when its authored asset does (Arena.server reports and sets aside the rest).
	local available: { string } = {}
	for _, def in Pickups.defs() do
		if PickupAssets.find(def, workspace) ~= nil then
			table.insert(available, def.id)
		end
	end
	local session = DuelSession.new(world, DuelSession.spawnsFor(spawn, Tuning.Arena.SpawnFacing, center), available)

	local old = ReplicatedStorage:FindFirstChild(FOLDER_NAME)
	if old then
		old:Destroy()
	end
	local folder = Instance.new("Folder")
	folder.Name = FOLDER_NAME
	local inputRemote = Instance.new("UnreliableRemoteEvent")
	inputRemote.Name = "Input"
	inputRemote.Parent = folder
	local poseRemote = Instance.new("UnreliableRemoteEvent")
	poseRemote.Name = "Pose"
	poseRemote.Parent = folder
	local control = Instance.new("RemoteEvent")
	control.Name = "Control"
	control.Parent = folder
	folder.Parent = ReplicatedStorage

	local byId: { [number]: Player } = {}
	local rejected = 0
	local lastHello: { [number]: number } = {}

	local function flush()
		for _, message in session:drain() do
			local player: Player? = byId[message.to]
			if player ~= nil and player.Parent ~= nil then
				control:FireClient(player, message)
			end
		end
	end

	local function joined(player: Player)
		byId[player.UserId] = player
		local slot = session:join(player.UserId, player.DisplayName)
		print(
			if slot
				then `[ShearForce] duel: {player.Name} is fighter {Tuning.Duel.SlotNames[slot]}`
				else `[ShearForce] duel: {player.Name} waits for a free slot`
		)
		flush()
	end

	Players.PlayerAdded:Connect(joined)
	for _, player in Players:GetPlayers() do
		joined(player)
	end
	Players.PlayerRemoving:Connect(function(player: Player)
		local slot = session:leave(player.UserId)
		byId[player.UserId] = nil
		lastHello[player.UserId] = nil
		if slot then
			print(`[ShearForce] duel: {player.Name} left; slot {Tuning.Duel.SlotNames[slot]} is free`)
		end
		flush()
	end)

	-- A client that (re)started asks for its fighter: it gets an assignment with the current state.
	control.OnServerEvent:Connect(function(player: Player, request: any)
		local now = os.clock()
		if request == "hello" and byId[player.UserId] == player and now - (lastHello[player.UserId] or -math.huge) >= 1 then
			lastHello[player.UserId] = now
			session:resync(player.UserId)
			flush()
		end
	end)

	inputRemote.OnServerEvent:Connect(function(player: Player, data: any)
		local packet, why = DuelNet.decodeInput(data)
		if packet == nil then
			rejected += 1
			if rejected <= 5 then
				warn(`[ShearForce] duel: dropped a malformed input packet from {player.Name} ({why})`)
			end
			return
		end
		session:receive(player.UserId, packet)
	end)

	local poseEvery = 1 / Tuning.Duel.PoseRate
	local sincePose = 0
	RunService.Heartbeat:Connect(function(dt: number)
		session:step(math.min(dt, Tuning.Simulation.MaxFrameTime))
		flush()
		sincePose += dt
		if sincePose >= poseEvery then
			sincePose = math.min(sincePose - poseEvery, poseEvery)
			poseRemote:FireAllClients(DuelNet.encodePose(workspace:GetServerTimeNow(), session:poseSources(), session:poseItems()))
		end
	end)
end
