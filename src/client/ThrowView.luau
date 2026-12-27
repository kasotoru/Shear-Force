--!strict
-- Draws the Pass 2 throw aids: the centre crosshair (the camera's centre ray, which picks targets and aims throws, in
-- both views), a label under it naming the held item and the next mouse action, the charge meter while a throw is
-- charging or set (fill to a marked cap, "MAX" at the cap), and the dotted trajectory preview with an impact disc at its first contact. Every instance is made once and reused: dots and the disc are
-- moved and shown or hidden, never recreated. They live under the local camera (never replicated, never streamed),
-- the HUD in PlayerGui. Leftovers of an earlier copy are removed by name on start; destroy() removes everything.

local Players = game:GetService("Players")

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("ShearForce")
local Tuning = require(Shared:WaitForChild("Tuning"))
local ItemFlight = require(Shared:WaitForChild("ItemFlight"))

local Settings = Tuning.Pickups.Preview
local PREVIEW_NAME = "ShearForceThrowPreview"
local HUD_NAME = "ShearForceThrowHud"
local HIDDEN = CFrame.new(0, -10000, 0)
local CHARGE_COLOR = Color3.fromRGB(255, 210, 90)
local CAP_COLOR = Color3.fromRGB(255, 110, 70)

local ThrowView = {}
ThrowView.__index = ThrowView

export type ThrowView = typeof(setmetatable(
	{} :: {
		folder: Folder,
		dots: { Part },
		marker: Part,
		shown: number, -- dots currently visible
		markerShown: boolean,
		hud: ScreenGui,
		meter: Frame,
		fill: Frame,
		capLabel: TextLabel,
		heldLabel: TextLabel,
		heldText: string,
		injuryLabel: TextLabel, -- Phase 4: the player's injuries, top centre
		injuryText: string,
		swingLabel: TextLabel, -- Pass 4 Phase 4: the cut word (SwingCue) above the crosshair, inside the Phase 6 centre box (260 px wide, -50..-26)
		swingText: string,
	},
	ThrowView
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

local function frame(name: string, size: UDim2, color: Color3, parent: Instance): Frame
	local f = Instance.new("Frame")
	f.Name = name
	f.Size = size
	f.BackgroundColor3 = color
	f.BorderSizePixel = 0
	f.Parent = parent
	return f
end

function ThrowView.new(): ThrowView
	local camera = workspace.CurrentCamera
	local playerGui = Players.LocalPlayer:WaitForChild("PlayerGui")
	for _, parent in { camera :: Instance, playerGui } do
		for _, name in { PREVIEW_NAME, HUD_NAME } do
			local stale = parent:FindFirstChild(name)
			if stale then
				stale:Destroy()
			end
		end
	end

	local folder = Instance.new("Folder")
	folder.Name = PREVIEW_NAME
	local dots: { Part } = {}
	for index = 1, Settings.MaxDots do
		local size = Settings.DotSize
		table.insert(dots, inertPart("Dot" .. index, Enum.PartType.Ball, Vector3.new(size, size, size), CHARGE_COLOR, folder))
	end
	-- A thin disc: a cylinder whose axis (its local X) is the contact normal.
	local m = Settings.MarkerSize
	local marker = inertPart("Impact", Enum.PartType.Cylinder, Vector3.new(0.06, m, m), CAP_COLOR, folder)
	folder.Parent = camera

	local hud = Instance.new("ScreenGui")
	hud.Name = HUD_NAME
	hud.IgnoreGuiInset = true -- centre of the whole viewport: where the camera's centre ray points
	hud.ResetOnSpawn = false
	hud.DisplayOrder = 5
	-- Crosshair: a centre dot and four short ticks with a gap, outlined so it reads on any background.
	local reticle = Instance.new("Frame")
	reticle.Name = "Reticle"
	reticle.AnchorPoint = Vector2.new(0.5, 0.5)
	reticle.Position = UDim2.fromScale(0.5, 0.5)
	reticle.Size = UDim2.fromOffset(28, 28)
	reticle.BackgroundTransparency = 1
	reticle.Parent = hud
	local function mark(name: string, size: Vector2, offset: Vector2)
		local f = frame(name, UDim2.fromOffset(size.X, size.Y), Color3.new(1, 1, 1), reticle)
		f.AnchorPoint = Vector2.new(0.5, 0.5)
		f.Position = UDim2.new(0.5, offset.X, 0.5, offset.Y)
		local stroke = Instance.new("UIStroke")
		stroke.Color = Color3.new(0, 0, 0)
		stroke.Transparency = 0.35
		stroke.Thickness = 1
		stroke.Parent = f
	end
	mark("Dot", Vector2.new(2, 2), Vector2.zero)
	mark("Up", Vector2.new(2, 7), Vector2.new(0, -8))
	mark("Down", Vector2.new(2, 7), Vector2.new(0, 8))
	mark("Left", Vector2.new(7, 2), Vector2.new(-8, 0))
	mark("Right", Vector2.new(7, 2), Vector2.new(8, 0))

	local heldLabel = Instance.new("TextLabel")
	heldLabel.Name = "Held"
	heldLabel.AnchorPoint = Vector2.new(0.5, 0)
	heldLabel.Position = UDim2.new(0.5, 0, 0.5, 40)
	heldLabel.Size = UDim2.fromOffset(260, 20)
	heldLabel.BackgroundTransparency = 1
	heldLabel.Font = Enum.Font.GothamMedium
	heldLabel.TextSize = 14
	heldLabel.TextColor3 = Color3.new(1, 1, 1)
	heldLabel.TextStrokeTransparency = 0.4
	heldLabel.Text = ""
	heldLabel.Visible = false
	heldLabel.Parent = hud
	local injuryLabel = Instance.new("TextLabel")
	injuryLabel.Name = "Injury"
	injuryLabel.AnchorPoint = Vector2.new(0.5, 0)
	injuryLabel.Position = UDim2.new(0.5, 0, 0, 56)
	injuryLabel.Size = UDim2.fromOffset(520, 48)
	injuryLabel.BackgroundTransparency = 1
	injuryLabel.Font = Enum.Font.GothamBold
	injuryLabel.TextSize = 18
	injuryLabel.TextColor3 = Color3.fromRGB(255, 200, 120)
	injuryLabel.TextStrokeTransparency = 0.3
	injuryLabel.Text = ""
	injuryLabel.Visible = false
	injuryLabel.Parent = hud

	local swingLabel = Instance.new("TextLabel")
	swingLabel.Name = "SwingState"
	swingLabel.AnchorPoint = Vector2.new(0.5, 1)
	swingLabel.Position = UDim2.new(0.5, 0, 0.5, -26)
	swingLabel.Size = UDim2.fromOffset(260, 24)
	swingLabel.BackgroundTransparency = 1
	swingLabel.Font = Enum.Font.GothamBlack
	swingLabel.TextSize = 18
	swingLabel.TextStrokeTransparency = 0.25
	swingLabel.Text = ""
	swingLabel.Visible = false
	swingLabel.Parent = hud

	local meter = frame("Charge", UDim2.fromOffset(120, 8), Color3.new(0, 0, 0), hud)
	meter.AnchorPoint = Vector2.new(0.5, 0)
	meter.Position = UDim2.new(0.5, 0, 0.5, 26)
	meter.BackgroundTransparency = 0.45
	meter.Visible = false
	local fill = frame("Fill", UDim2.fromScale(0, 1), CHARGE_COLOR, meter)
	local cap = frame("Cap", UDim2.new(0, 2, 1, 6), Color3.new(1, 1, 1), meter)
	cap.AnchorPoint = Vector2.new(1, 0.5)
	cap.Position = UDim2.fromScale(1, 0.5)
	local capLabel = Instance.new("TextLabel")
	capLabel.Name = "Max"
	capLabel.BackgroundTransparency = 1
	capLabel.AnchorPoint = Vector2.new(0, 0.5)
	capLabel.Position = UDim2.new(1, 6, 0.5, 0)
	capLabel.Size = UDim2.fromOffset(40, 14)
	capLabel.Font = Enum.Font.GothamBold
	capLabel.TextSize = 12
	capLabel.TextColor3 = CAP_COLOR
	capLabel.TextXAlignment = Enum.TextXAlignment.Left
	capLabel.Text = "MAX"
	capLabel.Visible = false
	capLabel.Parent = meter
	hud.Parent = playerGui

	return setmetatable({
		folder = folder,
		dots = dots,
		marker = marker,
		shown = 0,
		markerShown = false,
		hud = hud,
		meter = meter,
		fill = fill,
		capLabel = capLabel,
		heldLabel = heldLabel,
		heldText = "",
		injuryLabel = injuryLabel,
		injuryText = "",
		swingLabel = swingLabel,
		swingText = "",
	}, ThrowView)
end

-- Phase 4: what the player has lost ("" hides it); `alert` (the attempt is over) shows it large and red.
function ThrowView.setInjury(self: ThrowView, text: string, alert: boolean)
	if text == self.injuryText then
		return
	end
	self.injuryText = text
	self.injuryLabel.Text = text
	self.injuryLabel.Visible = text ~= ""
	self.injuryLabel.TextSize = if alert then 26 else 18
	self.injuryLabel.TextColor3 = if alert then Color3.fromRGB(255, 80, 70) else Color3.fromRGB(255, 200, 120)
end

-- Pass 4 Phase 4/7: the cut word ("" hides it, so nothing shows while free): the own cut's, or the opponent's committed or
-- opening cue while the own fighter is free (SwingCue), tinted `color`.
function ThrowView.setSwingState(self: ThrowView, word: string, color: Color3)
	if word ~= self.swingText then
		self.swingText = word
		self.swingLabel.Text = word
		self.swingLabel.Visible = word ~= ""
	end
	if word ~= "" then
		self.swingLabel.TextColor3 = color
	end
end

local function hide(part: BasePart)
	part.Transparency = 1
	part.CFrame = HIDDEN
end

-- Show the charge (power fraction 0..1; nil hides the meter), the predicted path (nil hides the arc), the held
-- item's name (nil: the hand is empty) and the mode ("Idle", "Charging" or "Set"; Pass 3: "Sword" holding the
-- sword with nothing pending, "Swing" mid-cut) for the label. Dots are spaced evenly along the path from SkipNear past the release point;
-- the disc sits on the first contact.
function ThrowView.update(self: ThrowView, power: number?, prediction: ItemFlight.Prediction?, held: string?, mode: string)
	local text = if held == nil
		then ""
		elseif mode == "Charging" then `{held}  ·  release right click to set power`
		elseif mode == "Set" then `{held}  ·  left click throw  ·  right click cancel`
		elseif mode == "Swing" then `{held}  ·  swinging`
		elseif mode == "Sword" then `{held}  ·  left click cut (hold for a heavy cut)  ·  hold right click for power`
		elseif mode == "SwordQuick" then `{held}  ·  left click quick cut  ·  hold right click for power`
		else `Holding {held}  ·  hold right click for power`
	if text ~= self.heldText then
		self.heldText = text
		self.heldLabel.Text = text
		self.heldLabel.Visible = text ~= ""
	end
	if power == nil then
		self.meter.Visible = false
	else
		local full = power >= 1 - 1e-6
		self.meter.Visible = true
		self.fill.Size = UDim2.fromScale(math.clamp(power, 0, 1), 1)
		self.fill.BackgroundColor3 = if full then CAP_COLOR else CHARGE_COLOR
		self.capLabel.Visible = full
	end

	local count = 0
	if prediction ~= nil then
		local points = prediction.points
		local travelled = 0
		local nextDot = Settings.SkipNear
		for index = 2, #points do
			local a, b = points[index - 1], points[index]
			local segment = (b - a).Magnitude
			while segment > 1e-9 and travelled + segment >= nextDot and count < #self.dots do
				count += 1
				local dot = self.dots[count]
				dot.CFrame = CFrame.new(a:Lerp(b, (nextDot - travelled) / segment))
				dot.Transparency = 0.15
				nextDot += Settings.DotSpacing
			end
			travelled += segment
			if count >= #self.dots then
				break
			end
		end
	end
	for index = count + 1, self.shown do
		hide(self.dots[index])
	end
	self.shown = count

	local contact = if prediction then prediction.contact else nil
	local normal = if prediction then prediction.normal else nil
	-- No disc when the dots ran out before the contact: the arc is capped there.
	if contact ~= nil and normal ~= nil and count < #self.dots then
		local across = if math.abs(normal.Y) < 0.9 then Vector3.new(0, 1, 0) else Vector3.new(1, 0, 0)
		local side = normal:Cross(across).Unit
		self.marker.CFrame = CFrame.fromMatrix(contact + normal * 0.04, normal, normal:Cross(side))
		self.marker.Transparency = 0.25
		self.markerShown = true
	elseif self.markerShown then
		hide(self.marker)
		self.markerShown = false
	end
end

function ThrowView.destroy(self: ThrowView)
	self.folder:Destroy()
	self.hud:Destroy()
end

return ThrowView
