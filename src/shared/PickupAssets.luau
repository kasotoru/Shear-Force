--!strict
-- The authored pickup assets in the place (Workspace.ShearForceSword, Workspace.ShearForceRock): finding and checking
-- them, making them inert props, and turning Pickups poses into CFrames. Roblox only (CFrame, instances): the server
-- uses it to hold the assets at their spawns, the client view to draw them. Nothing here creates a placeholder: a
-- missing or unusable asset is reported and that item does not exist this session.

local Pickups = require(script.Parent.Pickups)

local PickupAssets = {}

-- The asset for an item, or nil and why it cannot be used. A Model must hold at least one BasePart; a BasePart is
-- used as it is.
function PickupAssets.find(def: Pickups.ItemDef, parent: Instance): (PVInstance?, string)
	local found = parent:FindFirstChild(def.Asset)
	if found == nil then
		return nil, `Workspace.{def.Asset} is missing`
	end
	if found:IsA("BasePart") then
		return found, ""
	end
	if found:IsA("Model") then
		if found:FindFirstChildWhichIsA("BasePart", true) == nil then
			return nil, `Workspace.{def.Asset} is a Model with no BasePart`
		end
		return found, ""
	end
	return nil, `Workspace.{def.Asset} is a {found.ClassName}, not a Model or BasePart`
end

-- Every other Workspace child with the asset's name: copies that would be drawn but never driven.
function PickupAssets.duplicates(def: Pickups.ItemDef, parent: Instance, keep: Instance): { Instance }
	local extra: { Instance } = {}
	for _, child in parent:GetChildren() do
		if child.Name == def.Asset and child ~= keep then
			table.insert(extra, child)
		end
	end
	return extra
end

-- The diagnostic for an unusable asset: names it and the place dependency.
function PickupAssets.diagnostic(def: Pickups.ItemDef, why: string): string
	return `[ShearForce] pickup {def.id} unavailable: {why}. The pickups use the authored assets saved in the place; `
		.. `restore Workspace.{def.Asset} (a Model or BasePart) and save the place. No placeholder is created.`
end

-- Every BasePart of the asset (the asset itself for a BasePart).
function PickupAssets.parts(asset: PVInstance): { BasePart }
	local parts: { BasePart } = {}
	if asset:IsA("BasePart") then
		table.insert(parts, asset)
	end
	for _, descendant in asset:GetDescendants() do
		if descendant:IsA("BasePart") then
			table.insert(parts, descendant)
		end
	end
	return parts
end

-- Make the asset an inert prop: anchored (it is posed from the simulation, never by Roblox physics), and invisible to
-- collision, queries and touches, so it cannot disturb the robot, its ragdoll or the gait. Geometry, scale, materials
-- and transparency stay as authored.
function PickupAssets.makeInert(asset: PVInstance)
	for _, part in PickupAssets.parts(asset) do
		part.Anchored = true
		part.CanCollide = false
		part.CanQuery = false
		part.CanTouch = false
	end
	if asset:IsA("Model") and game:GetService("RunService"):IsServer() then
		-- The prototype has no Character to provide a streaming focus. Only the server may set this.
		asset.ModelStreamingMode = Enum.ModelStreamingMode.Persistent
	end
end

-- The pivot CFrame for a pose given as position and the asset's local X and Y axes.
function PickupAssets.poseCFrame(position: Vector3, right: Vector3, up: Vector3): CFrame
	return CFrame.fromMatrix(position, right, up)
end

-- The pivot CFrame of an item held at a hand's grip transform.
function PickupAssets.heldCFrame(def: Pickups.ItemDef, grip: CFrame): CFrame
	return grip * CFrame.fromMatrix(Vector3.zero, def.HoldRight, def.HoldUp) * CFrame.new(-def.GripPoint)
end

-- The part a hint can be anchored above: the largest BasePart.
function PickupAssets.mainPart(asset: PVInstance): BasePart?
	local best: BasePart? = nil
	local bestVolume = -1
	for _, part in PickupAssets.parts(asset) do
		local volume = part.Size.X * part.Size.Y * part.Size.Z
		if volume > bestVolume then
			best = part
			bestVolume = volume
		end
	end
	return best
end

return PickupAssets
