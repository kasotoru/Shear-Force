--!strict
-- Uses the arena that lives in the place: the Workspace model "ShearForceArena" is the arena, always (see
-- Shared/Arena.luau). It is never rebuilt or replaced here; if it has been deleted, a fresh copy is built from
-- Tuning.Arena as a fallback and a warning says so. The client reads its collision boxes from the same parts.
-- Also keeps the default character from spawning: the robot is a client-side, single-player prototype.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("ShearForce")
local Arena = require(Shared:WaitForChild("Arena"))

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
local hidden = {}
for _, child in workspace:GetChildren() do
	if child:IsA("BasePart") and not child:IsA("Terrain") then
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
