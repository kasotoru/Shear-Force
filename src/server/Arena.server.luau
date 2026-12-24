--!strict
-- Uses the arena that lives in the place: the Workspace model "ShearForceArena" is the arena, always (see
-- Shared/Arena.luau). It is never rebuilt or replaced here; if it has been deleted, a fresh copy is built from
-- Tuning.Arena as a fallback and a warning says so. The client reads its collision boxes from the same parts.
-- Also keeps the default character from spawning (the robot is not a Roblox character), and holds the authored pickup
-- assets (Pass 2) at their spawns. In practice mode the robot is client-side and single-player; in duel mode
-- (Pass 4, Tuning.Duel.Mode) this script also starts DuelServer, which owns both fighters' movement.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("ShearForce")
local Tuning = require(Shared:WaitForChild("Tuning"))
local Arena = require(Shared:WaitForChild("Arena"))
local World = require(Shared:WaitForChild("World"))
local Pickups = require(Shared:WaitForChild("Pickups"))
local PickupAssets = require(Shared:WaitForChild("PickupAssets"))

Players.CharacterAutoLoads = false
for _, player in Players:GetPlayers() do
	if player.Character then
		player.Character:Destroy()
	end
end

local arena = workspace:FindFirstChild(Arena.NAME)
local layout: { any }? = nil
if arena then
	local reason: string
	layout, reason = Arena.layoutFrom(arena)
	if layout == nil then
		warn(`[ShearForce] {Arena.NAME} in the Workspace is unusable ({reason}); building a fresh copy`)
		arena:Destroy()
		arena = nil
	end
end
if arena == nil then
	warn(`[ShearForce] {Arena.NAME} is missing from the Workspace; built one from Tuning.Arena. Save the place to keep it.`)
	arena = Arena.build(workspace)
	layout = (Arena.layoutFrom(arena :: Instance))
end
assert(layout, "arena has no layout")

-- Template content in the place (a Baseplate whose top is also at Y = 0, a SpawnLocation near the origin)
-- would z-fight with the floor or sit inside the crate. Hide anything overlapping the arena for this play
-- session only: play-mode changes are discarded when the session stops, so the saved place is untouched.
-- The movement simulation never queries these parts either way; it uses the arena model's own boxes.
local arenaMin = Vector3.new(math.huge, math.huge, math.huge)
local arenaMax = -arenaMin
for _, entry in layout do
	local half = entry.size * 0.5
	arenaMin = arenaMin:Min(entry.center - half)
	arenaMax = arenaMax:Max(entry.center + half)
end
local pickupAssetNames = {}
for _, def in Pickups.defs() do
	pickupAssetNames[def.Asset] = true
end
local hidden = {}
for _, child in workspace:GetChildren() do
	if child:IsA("BasePart") and not child:IsA("Terrain") and not pickupAssetNames[child.Name] then
		local half = child.Size * 0.5
		local position = child.Position
		local overlaps = position.X - half.X < arenaMax.X
			and position.X + half.X > arenaMin.X
			and position.Y - half.Y < arenaMax.Y
			and position.Y + half.Y > arenaMin.Y
			and position.Z - half.Z < arenaMax.Z
			and position.Z + half.Z > arenaMin.Z
		if overlaps then
			child.Transparency = 1
			child.CanCollide = false
			child.CanQuery = false
			child.CanTouch = false
			child.CastShadow = false
			if child:IsA("SpawnLocation") then
				child.Enabled = false
			end
			for _, decal in child:GetChildren() do
				if decal:IsA("Decal") or decal:IsA("Texture") then
					decal.Transparency = 1
				end
			end
			table.insert(hidden, child.Name)
		end
	end
end
if #hidden > 0 then
	print("[ShearForce] hid for this session (overlapping the arena): " .. table.concat(hidden, ", "))
end

-- Pickups (Pass 2). The authored assets are saved unanchored and away from the arena, so without this they would fall
-- out of the world before the client takes them over, and with streaming on they might never reach the client. For
-- this session only: anchor them, make them inert, and move each by its pivot to its spawn. The client poses them
-- from then on (single player, client-local like the robot). A missing asset is reported, never replaced.
local pickupWorld = World.fromLayout(layout)
for _, def in Pickups.defs() do
	local asset, why = PickupAssets.find(def, workspace)
	if asset == nil then
		warn(PickupAssets.diagnostic(def, why))
	else
		-- One asset per item: extra copies in the Workspace would sit there undriven (seen as a second item that
		-- cannot be picked up), so for this session they are moved to ServerStorage. The saved place is not changed.
		local extra = PickupAssets.duplicates(def, workspace, asset)
		if #extra > 0 then
			local holding = game:GetService("ServerStorage"):FindFirstChild("ShearForceDuplicateAssets")
			if holding == nil then
				holding = Instance.new("Folder")
				holding.Name = "ShearForceDuplicateAssets"
				holding.Parent = game:GetService("ServerStorage")
			end
			for _, copy in extra do
				copy.Parent = holding
			end
			warn(
				`[ShearForce] {#extra + 1} copies of Workspace.{def.Asset} in the place; using one and setting aside `
					.. `{#extra} for this session. Delete the extra copy from the place and save.`
			)
		end
		PickupAssets.makeInert(asset)
		asset:PivotTo(PickupAssets.poseCFrame(Pickups.spawnPose(pickupWorld, def)))
	end
end

-- There is no Character to stream around, so stream around the arena floor: everything in the 80 x 80 arena is
-- within Workspace.StreamingMinRadius (64) of its centre, including a BasePart pickup that cannot be Persistent.
local floor = arena and arena:FindFirstChild("Floor")
local function focusOnArena(player: Player)
	if floor ~= nil and floor:IsA("BasePart") then
		player.ReplicationFocus = floor
	end
end
Players.PlayerAdded:Connect(focusOnArena)
for _, player in Players:GetPlayers() do
	focusOnArena(player)
end

-- Pass 4: the two-player duel runs in this same arena, from the same collision layout the clients read.
if Tuning.Duel.Mode == "Duel" then
	local startDuel = require(script.Parent:WaitForChild("DuelServer")) :: any
	startDuel(layout, (arena and Arena.spawnFrom(arena)) or Tuning.Arena.SpawnPosition)
end
