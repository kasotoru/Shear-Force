--!strict
-- Pass 3: the blade's visible path and the hit cue. During a cut the sword tip's swept path (Swing.trail, the same
-- ordered poses the hit test swept) is drawn as a thin bright trail that fades through recovery. A contact shows a
-- small impact marker at the contact point and a label naming what was hit: the region and "clean" or "glance", or
-- the arena box that stopped the blade. Each hit is shown once. Every instance is made once and reused, inert, and
-- lives under the local camera; leftovers are removed by name on start.

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("ShearForce")
local Tuning = require(Shared:WaitForChild("Tuning"))
local Swing = require(Shared:WaitForChild("Swing"))
local Damage = require(Shared:WaitForChild("Damage"))

local FOLDER_NAME = "ShearForceStrikeView"
local HIDDEN = CFrame.new(0, -10000, 0)
local MAX_SEGMENTS = 80
local TRAIL_COLOR = Color3.fromRGB(210, 240, 255)
local CLEAN_COLOR = Color3.fromRGB(255, 120, 40)
local GLANCE_COLOR = Color3.fromRGB(255, 230, 90)
local BLOCKED_COLOR = Color3.fromRGB(170, 170, 170)

local StrikeView = {}
StrikeView.__index = StrikeView

export type StrikeView = typeof(setmetatable(
	{} :: {
		folder: Folder,
		segments: { Part },
		shown: number,
		marker: Part,
		label: BillboardGui,
		text: TextLabel,
		cueLeft: number,
		seen: number, -- the last hit serial shown
	},
	StrikeView
))

local function inertPart(name: string, shape: Enum.PartType, size: Vector3, color: Color3, parent: Instance): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Shape = shape
	part.Size = size
	part.Color = color
	part.Material = Enum.Material.Neon
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Transparency = 1
	part.CFrame = HIDDEN
	part.Parent = parent
	return part
end

function StrikeView.new(): StrikeView
	local camera = workspace.CurrentCamera
	local stale = camera:FindFirstChild(FOLDER_NAME)
	if stale then
		stale:Destroy()
	end
	local folder = Instance.new("Folder")
	folder.Name = FOLDER_NAME
	local segments: { Part } = {}
	for index = 1, MAX_SEGMENTS do
		table.insert(segments, inertPart("Trail" .. index, Enum.PartType.Block, Vector3.new(0.08, 0.08, 1), TRAIL_COLOR, folder))
	end
	local marker = inertPart("Impact", Enum.PartType.Ball, Vector3.new(0.5, 0.5, 0.5), CLEAN_COLOR, folder)
	local label = Instance.new("BillboardGui")
	label.Name = "HitLabel"
	label.Size = UDim2.fromOffset(240, 48)
	label.StudsOffsetWorldSpace = Vector3.new(0, 1.2, 0)
	label.AlwaysOnTop = true
	label.Adornee = marker
	label.Enabled = false
	local text = Instance.new("TextLabel")
	text.Size = UDim2.fromScale(1, 1)
	text.BackgroundTransparency = 1
	text.Font = Enum.Font.GothamBold
	text.TextSize = 18
	text.TextColor3 = Color3.new(1, 1, 1)
	text.TextStrokeTransparency = 0.3
	text.Parent = label
	label.Parent = folder
	folder.Parent = camera
	return setmetatable({
		folder = folder,
		segments = segments,
		shown = 0,
		marker = marker,
		label = label,
		text = text,
		cueLeft = 0,
		seen = 0,
	}, StrikeView)
end

local function hide(part: Part)
	part.Transparency = 1
	part.CFrame = HIDDEN
end

-- The words for a hit: "LEFT ARM · CLEAN", or "BLOCKED · CRATE".
function StrikeView.describe(hit: Swing.Hit): string
	if hit.region then
		local spaced = string.gsub(hit.region :: string, "(%l)(%u)", "%1 %2")
		return string.upper(spaced) .. "  ·  " .. string.upper(hit.result)
	end
	return "BLOCKED  ·  " .. string.upper(hit.part)
end

-- Phase 3: the damage line under the region ("+2  ·  2/3", "+3  ·  BROKEN", "TARGET DOWN", "no damage: fight over").
function StrikeView.describeDamage(event: Damage.Event): string
	if event.ignored then
		return "no damage: " .. event.ignored
	end
	local status = if event.down
		then "BROKEN  ·  TARGET DOWN"
		elseif event.broke then "BROKEN"
		else string.format("%d/%d", event.after, event.threshold)
	return string.format("+%d  ·  %s", event.dealt, status)
end

-- Show a hit once: the marker at the contact and its label (with the damage it did, if any).
function StrikeView.showHit(self: StrikeView, hit: Swing.Hit, event: Damage.Event?)
	if hit.serial == self.seen then
		return
	end
	self.seen = hit.serial
	local color = if hit.region == nil then BLOCKED_COLOR elseif hit.result == "clean" then CLEAN_COLOR else GLANCE_COLOR
	self.marker.Color = color
	self.marker.Size = if hit.result == "clean" and hit.region then Vector3.new(0.6, 0.6, 0.6) else Vector3.new(0.35, 0.35, 0.35)
	self.marker.CFrame = CFrame.new(hit.point)
	self.marker.Transparency = 0
	self.text.Text = StrikeView.describe(hit) .. (if event then "\n" .. StrikeView.describeDamage(event) else "")
	self.text.TextColor3 = color
	self.label.Enabled = true
	self.cueLeft = Tuning.Strike.CueTime
end

-- Hide the trail and the cue (reset).
function StrikeView.clear(self: StrikeView)
	for index = 1, self.shown do
		hide(self.segments[index])
	end
	self.shown = 0
	hide(self.marker)
	self.label.Enabled = false
	self.cueLeft = 0
end

-- The trail of the current (or just finished) cut, fading out through recovery, and the cue's fade.
function StrikeView.update(self: StrikeView, swing: Swing.Swing, dt: number)
	local fade = 1
	if swing.phase == "Recovery" then
		local timing = Swing.timing(swing.kind :: Swing.Kind)
		fade = 1 - math.clamp(swing.time / timing.Recovery, 0, 1)
	elseif swing.phase ~= "Active" then
		fade = 0
	end
	local trail = swing.trail
	local count = 0
	if fade > 0 then
		local first = math.max(2, #trail - MAX_SEGMENTS + 1)
		for index = first, #trail do
			local a, b = trail[index - 1], trail[index]
			local length = (b - a).Magnitude
			if length > 1e-3 then
				count += 1
				local segment = self.segments[count]
				segment.Size = Vector3.new(0.08, 0.08, length)
				segment.CFrame = CFrame.lookAt((a + b) * 0.5, b)
				segment.Transparency = 1 - 0.75 * fade
			end
		end
	end
	for index = count + 1, self.shown do
		hide(self.segments[index])
	end
	self.shown = count

	if self.cueLeft > 0 then
		self.cueLeft -= dt
		local share = math.clamp(self.cueLeft / Tuning.Strike.CueTime, 0, 1)
		self.marker.Transparency = 1 - share
		self.text.TextTransparency = 1 - math.min(1, share * 2)
		if self.cueLeft <= 0 then
			hide(self.marker)
			self.label.Enabled = false
		end
	end
end

function StrikeView.destroy(self: StrikeView)
	self.folder:Destroy()
end

return StrikeView
