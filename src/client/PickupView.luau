--!strict
-- Draws the Pass 2 pickups: the authored Workspace assets, posed by their pivots from Pickups state (resting where the
-- state says, or at the right hand's grip while held), one Highlight on the current target and a small "E Pick up"
-- hint above it. The view owns no state of its own beyond the instances it reuses. Leftovers of an earlier copy (a
-- Rojo live sync) are removed by name on start; destroy() removes the highlight and the hint.

local Players = game:GetService("Players")

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("ShearForce")
local Tuning = require(Shared:WaitForChild("Tuning"))
local Pickups = require(Shared:WaitForChild("Pickups"))
local PickupAssets = require(Shared:WaitForChild("PickupAssets"))

local HIGHLIGHT_NAME = "ShearForcePickupHighlight"
local HINT_NAME = "ShearForcePickupHint"
local ASSET_WAIT = 8 -- seconds, shared by all assets: the server parks them at their spawns before this client starts

type ItemView = {
	def: Pickups.ItemDef,
	asset: PVInstance,
	hintPart: BasePart?,
	last: CFrame?,
}

local PickupView = {}
PickupView.__index = PickupView

export type PickupView = typeof(setmetatable(
	{} :: {
		views: { [string]: ItemView },
		available: { string },
		highlight: Highlight,
		hint: BillboardGui,
		label: TextLabel,
	},
	PickupView
))

local function removeStale(playerGui: Instance)
	local hint = playerGui:FindFirstChild(HINT_NAME)
	if hint then
		hint:Destroy()
	end
	for _, def in Pickups.defs() do
		local asset = workspace:FindFirstChild(def.Asset)
		if asset then
			for _, descendant in asset:GetDescendants() do
				if descendant.Name == HIGHLIGHT_NAME then
					descendant:Destroy()
				end
			end
		end
	end
end

function PickupView.new(): PickupView
	local playerGui = Players.LocalPlayer:WaitForChild("PlayerGui")
	removeStale(playerGui)

	local views: { [string]: ItemView } = {}
	local available: { string } = {}
	local deadline = os.clock() + ASSET_WAIT
	for _, def in Pickups.defs() do
		workspace:WaitForChild(def.Asset, math.max(0.1, deadline - os.clock()))
		local asset, why = PickupAssets.find(def, workspace)
		if asset == nil then
			warn(PickupAssets.diagnostic(def, why))
		else
			PickupAssets.makeInert(asset) -- the server already did; this covers a server that has not run
			views[def.id] = { def = def, asset = asset, hintPart = PickupAssets.mainPart(asset), last = nil }
			table.insert(available, def.id)
		end
	end

	local highlight = Instance.new("Highlight")
	highlight.Name = HIGHLIGHT_NAME
	highlight.Enabled = false
	highlight.FillColor = Color3.fromRGB(255, 220, 90)
	highlight.FillTransparency = 0.75
	highlight.OutlineColor = Color3.fromRGB(255, 240, 160)
	highlight.OutlineTransparency = 0
	highlight.DepthMode = Enum.HighlightDepthMode.Occluded

	local hint = Instance.new("BillboardGui")
	hint.Name = HINT_NAME
	hint.Enabled = false
	hint.AlwaysOnTop = true
	hint.LightInfluence = 0
	hint.Size = UDim2.fromOffset(110, 24)
	hint.StudsOffsetWorldSpace = Vector3.new(0, 1.3, 0)
	hint.ResetOnSpawn = false
	local label = Instance.new("TextLabel")
	label.Name = "Text"
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundColor3 = Color3.new(0, 0, 0)
	label.BackgroundTransparency = 0.45
	label.TextColor3 = Color3.new(1, 1, 1)
	label.Font = Enum.Font.GothamMedium
	label.TextSize = 14
	label.Text = ""
	label.Parent = hint
	hint.Parent = playerGui

	return setmetatable({ views = views, available = available, highlight = highlight, hint = hint, label = label }, PickupView)
end

-- Draw every item, and the highlight and hint for `target` (nil for none). `grip` is the right hand's grip transform
-- this frame. With `handFull` the hint says so instead of offering the pickup.
-- `heldPivot` (Pass 3), when given, is where the held item's pivot is drawn instead of at the hand's grip (a swing
-- poses the sword).
-- `heldPoses` (Pass 4, optional): per item id, the pivot a Held item is drawn at; it takes precedence over `heldPivot`
-- and `grip`, so two fighters' held items can each sit in their own holder's hand. The solo calls omit it.
function PickupView.update(
	self: PickupView,
	pickups: Pickups.Pickups,
	grip: CFrame,
	target: Pickups.Target?,
	handFull: boolean,
	heldPivot: CFrame?,
	heldPoses: { [string]: CFrame }?
)
	for _, item in pickups.items do
		local view = self.views[item.id]
		-- The copy this view took can be set aside by the server (a duplicate in the place): use the one left.
		if view ~= nil and view.asset.Parent ~= workspace then
			local found = PickupAssets.find(view.def, workspace)
			if found ~= nil then
				PickupAssets.makeInert(found)
				view.asset = found
				view.hintPart = PickupAssets.mainPart(found)
				view.last = nil
			end
		end
		if view ~= nil then
			local cframe = if item.status == "Held"
				then ((if heldPoses then heldPoses[item.id] else nil) or heldPivot or PickupAssets.heldCFrame(item.def, grip))
				else PickupAssets.poseCFrame(item.position, item.right, item.up)
			if view.last == nil or view.last ~= cframe then
				view.asset:PivotTo(cframe)
				view.last = cframe
			end
		end
	end

	local view = if target then self.views[target.id] else nil
	if view == nil then
		self.highlight.Enabled = false
		self.hint.Enabled = false
		return
	end
	if self.highlight.Parent ~= view.asset then
		self.highlight.Adornee = view.asset
		self.highlight.Parent = view.asset
	end
	self.highlight.Enabled = true
	local hintPart = view.hintPart
	if hintPart ~= nil then
		self.hint.Adornee = hintPart
		self.label.Text = if handFull then "Hand full" else `{Tuning.Bindings.PickUp}  Pick up`
		self.label.TextTransparency = if handFull then 0.35 else 0
	end
	self.hint.Enabled = hintPart ~= nil
end

-- Remove the highlight and hint. The assets stay where they are (they belong to the place).
function PickupView.destroy(self: PickupView)
	self.highlight:Destroy()
	self.hint:Destroy()
end

return PickupView
