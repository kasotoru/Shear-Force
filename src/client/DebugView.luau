--!strict
-- Optional debug display (toggle with Tuning.Bindings.DebugToggle, F3 by default). Shows actual velocity,
-- planted contacts, the intended next plant, lean, the movement state, the last physical event that disrupted
-- support (what can start a stumble), how the catch went, and the last stumble or fall reason.
-- Hidden by default; a one-line control hint stays visible at the bottom of the screen.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("ShearForce")
local Tuning = require(Shared:WaitForChild("Tuning"))
local Controller = require(Shared:WaitForChild("Controller"))

local GUI_NAME = "ShearForceHud"
local MARKERS_NAME = "ShearForceDebugMarkers"
local UP = Vector3.new(0, 1, 0)

local DebugView = {}
DebugView.__index = DebugView

export type DebugView = typeof(setmetatable(
	{} :: {
		gui: ScreenGui,
		panel: TextLabel,
		markers: Folder,
		contactMarkers: { Part },
		planMarker: Part,
		captureMarker: Part,
		landingMarker: Part,
		velocityArrow: Part,
		leanArrow: Part,
		visible: boolean,
	},
	DebugView
))

local function marker(parent: Instance, name: string, size: Vector3, color: Color3, shape: Enum.PartType): Part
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
	part.Transparency = 0.2
	part.Parent = parent
	return part
end

function DebugView.removeStale()
	local playerGui = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
	local staleGui = playerGui and playerGui:FindFirstChild(GUI_NAME)
	if staleGui then
		staleGui:Destroy()
	end
	local staleMarkers = workspace:FindFirstChild(MARKERS_NAME)
	if staleMarkers then
		staleMarkers:Destroy()
	end
end

-- `duel`: the duel client (Duel.luau) also lists the shove key; practice mode (Main.client.luau) has no shove.
function DebugView.new(duel: boolean?): DebugView
	DebugView.removeStale()
	local bindings = Tuning.Bindings
	local gui = Instance.new("ScreenGui")
	gui.Name = GUI_NAME
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = false

	local hint = Instance.new("TextLabel")
	hint.Name = "Hint"
	hint.AnchorPoint = Vector2.new(0.5, 1)
	hint.Position = UDim2.new(0.5, 0, 1, -8)
	hint.Size = UDim2.fromOffset(880, 22)
	hint.BackgroundTransparency = 0.6
	hint.BackgroundColor3 = Color3.new(0, 0, 0)
	hint.TextColor3 = Color3.new(1, 1, 1)
	hint.Font = Enum.Font.Code
	hint.TextSize = 14
	hint.Text = string.format(
		"WASD move | %s sprint | mouse look | %s pick up | RMB power, LMB throw | %s%s view | %s get up | %s reset | %s debug | %s cursor",
		bindings.Sprint,
		bindings.PickUp,
		if duel then bindings.Shove .. " shove | " else "",
		bindings.ViewToggle,
		bindings.Recover,
		bindings.Reset,
		bindings.DebugToggle,
		bindings.CursorToggle
	)
	hint.Parent = gui

	local panel = Instance.new("TextLabel")
	panel.Name = "DebugPanel"
	panel.Position = UDim2.fromOffset(12, 12)
	panel.Size = UDim2.fromOffset(560, 330)
	panel.BackgroundTransparency = 0.35
	panel.BackgroundColor3 = Color3.new(0, 0, 0)
	panel.TextColor3 = Color3.new(1, 1, 1)
	panel.TextXAlignment = Enum.TextXAlignment.Left
	panel.TextYAlignment = Enum.TextYAlignment.Top
	panel.Font = Enum.Font.Code
	panel.TextSize = 14
	panel.Visible = false
	panel.Parent = gui
	gui.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")

	local markers = Instance.new("Folder")
	markers.Name = MARKERS_NAME
	local contacts = {
		marker(markers, "LeftContact", Vector3.new(0.5, 0.5, 0.5), Color3.fromRGB(60, 255, 120), Enum.PartType.Ball),
		marker(markers, "RightContact", Vector3.new(0.5, 0.5, 0.5), Color3.fromRGB(60, 255, 120), Enum.PartType.Ball),
	}
	local plan = marker(markers, "NextPlant", Vector3.new(0.6, 0.6, 0.6), Color3.fromRGB(255, 220, 40), Enum.PartType.Ball)
	local capture = marker(markers, "CapturePoint", Vector3.new(0.7, 0.7, 0.7), Color3.fromRGB(255, 70, 70), Enum.PartType.Ball)
	local landing = marker(markers, "BestLanding", Vector3.new(0.9, 0.2, 0.9), Color3.fromRGB(255, 255, 255), Enum.PartType.Cylinder)
	local velocityArrow = marker(markers, "Velocity", Vector3.new(0.15, 0.15, 1), Color3.fromRGB(80, 170, 255), Enum.PartType.Block)
	local leanArrow = marker(markers, "Lean", Vector3.new(0.2, 0.2, 1), Color3.fromRGB(255, 70, 70), Enum.PartType.Block)
	markers.Parent = workspace

	local self = setmetatable({
		gui = gui,
		panel = panel,
		markers = markers,
		contactMarkers = contacts,
		planMarker = plan,
		captureMarker = capture,
		landingMarker = landing,
		velocityArrow = velocityArrow,
		leanArrow = leanArrow,
		visible = false,
	}, DebugView)
	self:setVisible(false)
	return self
end

function DebugView.setVisible(self: DebugView, visible: boolean)
	self.visible = visible
	self.panel.Visible = visible
	for _, child in self.markers:GetChildren() do
		if child:IsA("BasePart") then
			child.Transparency = if visible then 0.2 else 1
		end
	end
end

function DebugView.toggle(self: DebugView): boolean
	self:setVisible(not self.visible)
	return self.visible
end

local function placeArrow(arrow: Part, from: Vector3, vector: Vector3, scale: number)
	local length = vector.Magnitude * scale
	if length < 0.05 then
		arrow.Size = Vector3.new(arrow.Size.X, arrow.Size.Y, 0.05)
		arrow.CFrame = CFrame.new(from)
		return
	end
	arrow.Size = Vector3.new(arrow.Size.X, arrow.Size.Y, length)
	arrow.CFrame = CFrame.lookAt(from + vector.Unit * (length * 0.5), from + vector.Unit * length)
end

function DebugView.update(self: DebugView, state: Controller.State, fps: number, pickupLine: string?)
	if not self.visible then
		return
	end
	for index, foot in state.feet do
		local contact = self.contactMarkers[index]
		contact.Transparency = if foot.state == "Planted" then 0.2 else 0.85
		contact.Position = foot.position + UP * 0.1
	end
	local nextPlant = state.nextPlant
	if nextPlant and (state.mode == "Upright" or state.mode == "Stumble") then
		self.planMarker.Transparency = 0.2
		self.planMarker.Position = nextPlant + UP * 0.1
	else
		self.planMarker.Transparency = 1
	end
	local base = state.position + UP * 0.3
	local balance = state.balance
	local showCapture = state.mode == "Stumble" or state.mode == "Upright"
	self.captureMarker.Transparency = if showCapture then 0.2 else 1
	self.captureMarker.Position = balance.capturePoint + UP * 0.1
	local catchPoint = balance.catchPoint
	if catchPoint and balance.bestLanding and state.mode == "Stumble" then
		self.landingMarker.Transparency = 0.2
		self.landingMarker.CFrame = CFrame.new(balance.bestLanding + UP * 0.1) * CFrame.Angles(0, 0, math.pi / 2)
	else
		self.landingMarker.Transparency = 1
	end
	placeArrow(self.velocityArrow, base, state.velocity, 0.15)
	placeArrow(self.leanArrow, base + UP * Tuning.Rig.HipHeight, state.lean, 3)

	local feet = {}
	for _, foot in state.feet do
		table.insert(feet, string.format("%s %-10s y=%.2f", foot.side, foot.state, foot.position.Y))
	end
	local fall = state.fall
	local fallLine = if fall and state.mode == "Fallen"
		then string.format("down %.1fs (stand after %.1fs)", fall.timeDown, Tuning.Fall.MinDownTime)
		else ""
	local c = state.counters
	local disruption = state.disruption
	local eventLine = if disruption
		then string.format("event     %s  (%.1fs ago)", disruption.detail, state.time - disruption.time)
		else "event     none"
	local outcome = balance.catchOutcome
	local catchLine = "outcome   " .. (if outcome ~= "" then outcome else "no stumble yet")
	self.panel.Text = table.concat({
		string.format("state     %s   (%d fps)", state.mode, fps),
		string.format("speed     %5.2f  sprint limit %d", state.velocity.Magnitude, Tuning.Movement.SprintSpeed),
		string.format(
			"torso     tilt %4.1f deg (stumble %4.1f, fall gate %2.0f)  rate %.2f rad/s",
			math.deg(balance.tilt),
			math.deg(Controller.stumbleTilt(state.velocity.Magnitude)),
			math.deg(Tuning.Balance.MinFallTilt),
			balance.tiltRate
		),
		string.format("turning   %5.2f rad/s  bank %5.2f", state.turnRate, state.bank),
		string.format(
			"support   %d planted in reach, room %.2f studs, control %.2f   arrested: %s",
			balance.planted,
			balance.room,
			state.support,
			tostring(balance.arrested)
		),
		string.format(
			"catch     %s%s",
			if balance.catchViable then "viable" else "FAILED",
			if balance.catchPoint
				then string.format(
					"  needed %.1f studs out, lands in %.2fs",
					(balance.catchPoint - state.position).Magnitude,
					balance.catchTime
				)
				else ""
		),
		string.format("          inevitable: %s   %s", tostring(balance.inevitable), balance.catchReason),
		eventLine,
		catchLine,
		feet[1],
		feet[2],
		"reason    " .. state.lastReason,
		if state.lastNotice ~= "" then "notice    " .. state.lastNotice else fallLine,
		string.format(
			"steps %d  stumbles %d  catches %d  trips %d  scuffs %d  falls %d  resets %d",
			c.steps,
			c.stumbles,
			c.catches,
			c.trips,
			c.scuffs,
			c.falls,
			c.resets
		),
		pickupLine or "",
	}, "\n")
end

function DebugView.destroy(self: DebugView)
	self.gui:Destroy()
	self.markers:Destroy()
end

return DebugView
