--!strict
-- Pass 4 Phase 6: the two-thumb touch layout for the duel (practice does not use it).
--
-- Left thumb: a dynamic stick (aim-relative movement; pushed to the rim it sprints). Right thumb: drag anywhere in the
-- right half to aim, through the same CameraRig sampling path as the mouse. Buttons sit in a thumb arc at the lower right:
-- CUT (Attack: tap = quick cut, hold and release = committed cut; with throw power pending it throws once), POWER (Throw
-- Prep: hold to charge, release to set the power), TAKE (Interact, dimmed with no pickup target), STAND (Recover, only
-- while down) and SHOVE (Phase 10: a short push, dimmed while its cooldown runs). CUT and POWER also aim while held: keep the thumb on
-- the button and drag.
--
-- This module draws and routes only. Touches (UserInputService TouchStarted/Moved/Ended) go to TouchGestures, the pure
-- state machine that owns finger roles, and its events call the SAME Duel handlers the desktop InputActions call, so each
-- press or release reaches the existing action path once. The drawn frames are not Active, so Roblox GUI does not also act.
-- Shown only while UserInputService.PreferredInput is Touch; hiding (or cancelAll) releases every held button once.
-- Layout numbers are Tuning.Touch; TouchLayout.compute turns them into viewport-pixel rects from the viewport and the
-- device safe-area insets (read from a hidden probe gui), so the controls fit portrait and landscape phones alike and the
-- screen centre and the top bar stay clear. A resize or rotation with a finger down resets the gestures (TouchGestures.setLayout).

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("ShearForce")
local Tuning = require(Shared:WaitForChild("Tuning"))
local TouchGestures = require(Shared:WaitForChild("TouchGestures"))
local TouchLayout = require(Shared:WaitForChild("TouchLayout"))

local Settings = Tuning.Touch
local GUI_NAME = "ShearForceTouchControls"
local PROBE_NAME = "ShearForceTouchSafeProbe"
local BUTTON_COLORS: { [string]: Color3 } = {
	Attack = Color3.fromRGB(255, 90, 90),
	ThrowPrep = Color3.fromRGB(255, 190, 70),
	Interact = Color3.fromRGB(110, 210, 255),
	Recover = Color3.fromRGB(120, 235, 140),
	Shove = Color3.fromRGB(200, 170, 255),
}
local BUTTON_NAMES = { "Attack", "ThrowPrep", "Interact", "Recover", "Shove" }

local TouchControls = {}
TouchControls.__index = TouchControls

-- handlers: onThrow, onThrowReleased, onPowerPressed, onPowerReleased, onPickUp, onRecover, onShove (the Duel's own functions).
-- beforeCancel runs before a cancel releases held buttons (Duel's focus-loss reset, so a pending cancel beats a stray edge).
export type TouchControls = typeof(setmetatable(
	{} :: {
		gestures: TouchGestures.Gestures,
		handlers: { [string]: () -> () },
		beforeCancel: () -> (),
		gui: ScreenGui,
		probe: ScreenGui,
		probeFrame: Frame,
		buttons: { [string]: Frame },
		stickBase: Frame,
		stickKnob: Frame,
		fingerIds: { [InputObject]: number },
		nextId: number,
		active: boolean,
		savedTouchControls: boolean?,
		connections: { RBXScriptConnection },
		canRecover: boolean,
		canInteract: boolean,
		canShove: boolean,
	},
	TouchControls
))

local function circle(name: string, parent: Instance): Frame
	local f = Instance.new("Frame")
	f.Name = name
	f.Active = false
	f.BackgroundColor3 = Color3.new(1, 1, 1)
	f.BorderSizePixel = 0
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.5, 0)
	corner.Parent = f
	f.Parent = parent
	return f
end

function TouchControls.new(handlers: { [string]: () -> () }, beforeCancel: () -> ()): TouchControls
	local playerGui = Players.LocalPlayer:WaitForChild("PlayerGui")
	for _, staleName in { GUI_NAME, PROBE_NAME } do
		local stale = playerGui:FindFirstChild(staleName)
		if stale then
			stale:Destroy()
		end
	end
	local gui = Instance.new("ScreenGui")
	gui.Name = GUI_NAME
	gui.IgnoreGuiInset = true -- layout pixels are viewport pixels
	-- Set AFTER IgnoreGuiInset (which switches ScreenInsets to DeviceSafeInsets): no insets at all, so a frame at
	-- (x, y) draws at viewport (x, y), the same space the touch hit tests use.
	gui.ScreenInsets = Enum.ScreenInsets.None
	gui.ResetOnSpawn = false
	gui.DisplayOrder = 4 -- below the throw HUD (5): the reticle and meter draw over any art
	gui.Enabled = false
	gui.Parent = playerGui

	-- A hidden probe: its full-size frame is exactly the device safe area, which gives the insets.
	local probe = Instance.new("ScreenGui")
	probe.Name = PROBE_NAME
	probe.ResetOnSpawn = false
	probe.ScreenInsets = Enum.ScreenInsets.DeviceSafeInsets
	local probeFrame = Instance.new("Frame")
	probeFrame.Name = "Safe"
	probeFrame.Active = false
	probeFrame.BackgroundTransparency = 1
	probeFrame.BorderSizePixel = 0
	probeFrame.Size = UDim2.fromScale(1, 1)
	probeFrame.Parent = probe
	probe.Parent = playerGui

	local gestures = TouchGestures.new(TouchLayout.compute(Settings, 844, 390, nil))
	local buttons: { [string]: Frame } = {}
	for _, name in BUTTON_NAMES do
		local frame = circle(name, gui)
		frame.BackgroundColor3 = BUTTON_COLORS[name]
		frame.BackgroundTransparency = Settings.IdleTransparency
		local label = Instance.new("TextLabel")
		label.Name = "Label"
		label.Active = false
		label.BackgroundTransparency = 1
		label.Size = UDim2.fromScale(1, 1)
		label.Font = Enum.Font.GothamBold
		label.TextScaled = true
		label.TextColor3 = Color3.new(1, 1, 1)
		label.TextStrokeTransparency = 0.4
		label.Text = Settings.Labels[name]
		local pad = Instance.new("UIPadding")
		pad.PaddingTop, pad.PaddingBottom = UDim.new(0.3, 0), UDim.new(0.3, 0)
		pad.PaddingLeft, pad.PaddingRight = UDim.new(0.12, 0), UDim.new(0.12, 0)
		pad.Parent = label
		label.Parent = frame
		buttons[name] = frame
	end
	local stickBase = circle("StickBase", gui)
	stickBase.BackgroundTransparency = 0.85
	local stickKnob = circle("StickKnob", gui)
	stickKnob.BackgroundTransparency = 0.5

	local self: TouchControls = setmetatable({
		gestures = gestures,
		handlers = handlers,
		beforeCancel = beforeCancel,
		gui = gui,
		probe = probe,
		probeFrame = probeFrame,
		buttons = buttons,
		stickBase = stickBase,
		stickKnob = stickKnob,
		fingerIds = {},
		nextId = 0,
		active = false,
		savedTouchControls = nil,
		connections = {},
		canRecover = false,
		canInteract = false,
		canShove = true,
	}, TouchControls)
	gestures:setEnabled("Recover", false)

	local function relayout()
		local size = gui.AbsoluteSize
		if size.X > 0 and size.Y > 0 then
			local inset = GuiService:GetGuiInset()
			local pos, extent = probeFrame.AbsolutePosition, probeFrame.AbsoluteSize
			local insets: TouchLayout.Insets = { left = 0, top = 0, right = 0, bottom = 0 }
			if extent.X > 0 and extent.Y > 0 then
				local sx, sy = pos.X + inset.X, pos.Y + inset.Y
				insets = {
					left = math.max(sx, 0),
					top = math.max(sy, 0),
					right = math.max(size.X - (sx + extent.X), 0),
					bottom = math.max(size.Y - (sy + extent.Y), 0),
				}
			end
			local events = self.gestures:setLayout(TouchLayout.compute(Settings, size.X, size.Y, insets), self.beforeCancel)
			if #events > 0 then
				self.fingerIds = {} -- the reset fingers are forgotten, so their later moves and ends map to nothing
				self:dispatch(events)
			end
			self:draw()
		end
	end
	local function refreshActive()
		self:setActive(UserInputService.PreferredInput == Enum.PreferredInput.Touch)
	end
	table.insert(self.connections, gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(relayout))
	table.insert(self.connections, probeFrame:GetPropertyChangedSignal("AbsoluteSize"):Connect(relayout))
	table.insert(self.connections, probeFrame:GetPropertyChangedSignal("AbsolutePosition"):Connect(relayout))
	local camera = workspace.CurrentCamera
	if camera ~= nil then
		table.insert(self.connections, camera:GetPropertyChangedSignal("ViewportSize"):Connect(relayout))
	end
	table.insert(self.connections, UserInputService:GetPropertyChangedSignal("PreferredInput"):Connect(refreshActive))
	table.insert(
		self.connections,
		UserInputService.TouchStarted:Connect(function(touch: InputObject, processed: boolean)
			if not self.active or processed then
				return
			end
			self.nextId += 1
			self.fingerIds[touch] = self.nextId
			local at = self:toViewport(touch.Position)
			self:dispatch(self.gestures:began(self.nextId, at.X, at.Y))
			self:draw()
		end)
	)
	table.insert(
		self.connections,
		UserInputService.TouchMoved:Connect(function(touch: InputObject)
			local id = self.fingerIds[touch]
			if id ~= nil then
				local at = self:toViewport(touch.Position)
				self:dispatch(self.gestures:moved(id, at.X, at.Y))
				self:draw()
			end
		end)
	)
	table.insert(
		self.connections,
		UserInputService.TouchEnded:Connect(function(touch: InputObject)
			local id = self.fingerIds[touch]
			if id ~= nil then
				self.fingerIds[touch] = nil
				self:dispatch(self.gestures:ended(id))
				self:draw()
			end
		end)
	)
	relayout()
	refreshActive()
	return self
end

-- Input positions leave out the top inset; the ScreenGui does not.
function TouchControls.toViewport(_self: TouchControls, position: Vector3): Vector2
	local inset = GuiService:GetGuiInset()
	return Vector2.new(position.X + inset.X, position.Y + inset.Y)
end

local PRESS_HANDLER = { Attack = "onThrow", ThrowPrep = "onPowerPressed", Interact = "onPickUp", Recover = "onRecover", Shove = "onShove" }
local RELEASE_HANDLER = { Attack = "onThrowReleased", ThrowPrep = "onPowerReleased" }

-- Gesture events to the Duel's own handlers (the ones the desktop InputActions call).
function TouchControls.dispatch(self: TouchControls, events: { TouchGestures.Event })
	for _, event in events do
		local names: { [string]: string } = if event.kind == "press" then PRESS_HANDLER else RELEASE_HANDLER
		local name = names[event.button]
		local handler = if name then self.handlers[name] else nil
		if handler then
			handler()
		end
	end
end

-- Right-thumb and held-button drag since the last call, in pixels (the Duel feeds CameraRig:addAimDelta).
function TouchControls.takeAimDelta(self: TouchControls): (number, number)
	return self.gestures:takeAimDelta()
end

-- Release everything held, once, through the handlers (focus loss, reassignment, switching to mouse, cleanup). The
-- Duel's own reset has already run (or `beforeCancel` runs it) so a pending cancel beats a stray release.
function TouchControls.cancelAll(self: TouchControls)
	self.fingerIds = {}
	self:dispatch(self.gestures:cancelAll())
	self:draw()
end

function TouchControls.isActive(self: TouchControls): boolean
	return self.active
end

function TouchControls.setActive(self: TouchControls, on: boolean)
	if on == self.active then
		return
	end
	if not on then
		-- Switching away from touch with a finger down: the reset first, then the releases.
		if next(self.gestures.fingers) ~= nil then
			self.beforeCancel()
			self:cancelAll()
		end
		self.active = false
		self.gui.Enabled = false
		if self.savedTouchControls ~= nil then
			GuiService.TouchControlsEnabled = self.savedTouchControls
			self.savedTouchControls = nil
		end
		return
	end
	self.active = true
	self.gui.Enabled = true
	if self.savedTouchControls == nil then
		self.savedTouchControls = GuiService.TouchControlsEnabled
	end
	GuiService.TouchControlsEnabled = false -- the default thumbstick and jump button would act on the same touches
	self:draw()
end

-- Per frame from the Duel: what the fighter can do right now.
-- `canShove` is false while the shove's cooldown or recovery runs (the button dims; a press then does nothing anyway).
function TouchControls.setContext(self: TouchControls, canRecover: boolean, canInteract: boolean, canShove: boolean?)
	self.canRecover, self.canInteract, self.canShove = canRecover, canInteract, canShove ~= false
	self.gestures:setEnabled("Recover", canRecover)
	self:draw()
end

function TouchControls.draw(self: TouchControls)
	local layout = self.gestures.layout
	for _, name in BUTTON_NAMES do
		local frame = self.buttons[name]
		local rect = layout.buttons[name]
		if rect ~= nil then
			frame.Position = UDim2.fromOffset(rect.x, rect.y)
			frame.Size = UDim2.fromOffset(rect.w, rect.h)
		end
		local held = self.gestures:held(name)
		local transparency = if held then Settings.HeldTransparency else Settings.IdleTransparency
		local textTransparency = 0
		if name == "Recover" then
			frame.Visible = self.canRecover or held
		elseif not held and ((name == "Interact" and not self.canInteract) or (name == "Shove" and not self.canShove)) then
			transparency = 0.85 -- dim: nothing to take, or cooling down
			textTransparency = 0.5
		end
		frame.BackgroundTransparency = transparency
		local label = frame:FindFirstChild("Label") :: TextLabel?
		if label ~= nil then
			label.TextTransparency = textTransparency
			label.TextStrokeTransparency = math.max(0.4, textTransparency)
		end
	end
	-- The stick: a faint ring at rest in the lower left, at the touch origin with a knob while held.
	local radius = layout.stickRadius
	local gestures = self.gestures
	local held = gestures.stickId ~= nil
	local rest = layout.stickRest
		or { x = layout.stickZone.x + layout.stickZone.w * 0.5, y = layout.stickZone.y + layout.stickZone.h * 0.62 }
	local cx = if held then gestures.stickOrigin[1] else rest.x
	local cy = if held then gestures.stickOrigin[2] else rest.y
	self.stickBase.Position = UDim2.fromOffset(cx - radius, cy - radius)
	self.stickBase.Size = UDim2.fromOffset(radius * 2, radius * 2)
	self.stickBase.BackgroundTransparency = if held then 0.75 else 0.92
	local knob = radius * 0.45
	local kx = cx + (if held then gestures.stickRaw[1] * radius else 0)
	local ky = cy - (if held then gestures.stickRaw[2] * radius else 0)
	self.stickKnob.Position = UDim2.fromOffset(kx - knob, ky - knob)
	self.stickKnob.Size = UDim2.fromOffset(knob * 2, knob * 2)
	self.stickKnob.Visible = held
end

function TouchControls.destroy(self: TouchControls)
	for _, connection in self.connections do
		connection:Disconnect()
	end
	table.clear(self.connections)
	if self.active then
		self.beforeCancel()
		self:cancelAll()
	end
	self.active = false
	if self.savedTouchControls ~= nil then
		GuiService.TouchControlsEnabled = self.savedTouchControls
		self.savedTouchControls = nil
	end
	self.gui:Destroy()
	self.probe:Destroy()
end

return TouchControls
