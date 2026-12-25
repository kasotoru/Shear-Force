--!strict
-- Builds the Pass 1 graybox arena from Tuning.Arena when the server starts. The client's collision World is
-- built from the same table, so the parts here and the movement queries always agree. Rebuilding replaces
-- any earlier copy (safe after a Rojo live sync). Also keeps the default character from spawning: the
-- robot is a client-side, single-player prototype in Pass 1.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Tuning = require(ReplicatedStorage:WaitForChild("ShearForce"):WaitForChild("Tuning"))

local ARENA_NAME = "ShearForceArena"

Players.CharacterAutoLoads = false
for _, player in Players:GetPlayers() do
	if player.Character then
		player.Character:Destroy()
	end
end

local STYLE: { [string]: { color: Color3, material: Enum.Material } } = {
	floor = { color = Color3.fromRGB(92, 96, 104), material = Enum.Material.Concrete },
	crate = { color = Color3.fromRGB(176, 128, 72), material = Enum.Material.WoodPlanks },
	wall = { color = Color3.fromRGB(60, 64, 72), material = Enum.Material.Metal },
}

local function box(parent: Instance, name: string, size: Vector3, position: Vector3, color: Color3, material: Enum.Material): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Anchored = true
	part.Size = size
	part.Position = position
	part.Color = color
	part.Material = material
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.Parent = parent
	return part
end

local function marking(parent: Instance, name: string, size: Vector3, position: Vector3, color: Color3)
	local part = box(parent, name, size, position, color, Enum.Material.SmoothPlastic)
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
end

local existing = workspace:FindFirstChild(ARENA_NAME)
if existing then
	existing:Destroy()
end

-- The prototype has no Roblox Character to provide a streaming focus.
local arena = Instance.new("Model")
arena.ModelStreamingMode = Enum.ModelStreamingMode.Persistent
arena.Name = ARENA_NAME

for _, entry in Tuning.Arena.Boxes do
	local style = STYLE[entry.kind] or STYLE.wall
	box(arena, entry.name, entry.size, entry.center, style.color, style.material)
end

-- Visual lane: two edge lines along the spawn heading, plus a spawn pad.
local spawn = Tuning.Arena.SpawnPosition
local laneHalf = Tuning.Arena.LaneWidth * 0.5
local laneLength = Tuning.Arena.LaneLength
local laneColor = Color3.fromRGB(230, 220, 120)
for _, sideSign in { -1, 1 } do
	marking(
		arena,
		if sideSign < 0 then "LaneLeft" else "LaneRight",
		Vector3.new(0.2, 0.02, laneLength),
		Vector3.new(spawn.X + sideSign * laneHalf, 0.01, spawn.Z - laneLength * 0.5 + 4),
		laneColor
	)
end
marking(arena, "SpawnPad", Vector3.new(3, 0.02, 3), Vector3.new(spawn.X, 0.011, spawn.Z), Color3.fromRGB(80, 200, 255))

-- Template content in the place (a Baseplate whose top is also at Y = 0, a SpawnLocation near the origin)
-- would z-fight with the floor or sit inside the crate. Hide anything overlapping the arena for this play
-- session only: play-mode changes are discarded when the session stops, so the saved place is untouched.
-- The movement simulation never queries these parts either way; it uses Tuning.Arena.Boxes.
local arenaMin = Vector3.new(math.huge, math.huge, math.huge)
local arenaMax = -arenaMin
for _, entry in Tuning.Arena.Boxes do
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

arena.Parent = workspace
