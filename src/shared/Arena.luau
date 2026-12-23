--!strict
-- The arena as it lives in the place: the Workspace model "ShearForceArena" is the arena, always. `build` creates
-- it (used to put it into the place in Edit mode, and as a fallback if it was deleted), and `layoutFrom` reads the
-- collision boxes back out of whatever parts the model holds now, so moving or resizing a part in Studio changes
-- the real collision. Tuning.Arena.Boxes is only the seed for `build` and what the offline tests run on.

local Tuning = require(script.Parent.Tuning)
local World = require(script.Parent.World)

local Arena = {}

Arena.NAME = "ShearForceArena"
Arena.KIND_ATTRIBUTE = "ShearForceKind" -- "floor" | "crate" | "wall" on every part the movement simulation collides with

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

-- Build the arena model from Tuning.Arena into `parent`.
function Arena.build(parent: Instance): Model
	local arena = Instance.new("Model")
	arena.Name = Arena.NAME
	-- The prototype has no Roblox Character to provide a streaming focus.
	arena.ModelStreamingMode = Enum.ModelStreamingMode.Persistent
	for _, entry in Tuning.Arena.Boxes do
		local style = STYLE[entry.kind] or STYLE.wall
		local part = box(arena, entry.name, entry.size, entry.center, style.color, style.material)
		part:SetAttribute(Arena.KIND_ATTRIBUTE, entry.kind)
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
	arena.Parent = parent
	return arena
end

-- The collision boxes the arena model holds now: every part tagged with Arena.KIND_ATTRIBUTE, as the axis-aligned
-- box that bounds it (a part turned in 90 degree steps is exact; any other turn is bounded, not exact). Returns nil
-- and the reason when the model has no floor.
function Arena.layoutFrom(model: Instance): ({ World.LayoutBox }?, string)
	local layout: { World.LayoutBox } = {}
	local hasFloor = false
	for _, child in model:GetChildren() do
		if child:IsA("BasePart") then
			local kind = child:GetAttribute(Arena.KIND_ATTRIBUTE)
			if type(kind) == "string" then
				local cf, size = child.CFrame, child.Size
				local x, y, z = cf.RightVector, cf.UpVector, cf.LookVector
				local half = Vector3.new(
					(math.abs(x.X) * size.X + math.abs(y.X) * size.Y + math.abs(z.X) * size.Z) * 0.5,
					(math.abs(x.Y) * size.X + math.abs(y.Y) * size.Y + math.abs(z.Y) * size.Z) * 0.5,
					(math.abs(x.Z) * size.X + math.abs(y.Z) * size.Y + math.abs(z.Z) * size.Z) * 0.5
				)
				table.insert(layout, { name = child.Name, kind = kind, center = cf.Position, size = half * 2 })
				if kind == "floor" then
					hasFloor = true
				end
			end
		end
	end
	if not hasFloor then
		return nil, "no part tagged floor"
	end
	return layout, ""
end

-- Where the robot starts: the SpawnPad in the arena model (the height only seeds the search for the ground).
function Arena.spawnFrom(model: Instance): Vector3?
	local pad = model:FindFirstChild("SpawnPad")
	if pad ~= nil and pad:IsA("BasePart") then
		return pad.Position
	end
	return nil
end

return Arena
