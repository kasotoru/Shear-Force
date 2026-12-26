--!strict
-- Pass 4 Phase 6: the two-thumb touch state machine, pure (numbers only, no Roblox services) so it is tested offline.
--
-- A layout names a stick zone (left thumb: aim-relative movement), an aim zone (right thumb: camera aim) and a few
-- buttons. A finger's ROLE is fixed when it begins and lasts until it ends or everything is cancelled:
--   1. inside an enabled button's rect and that button not already held -> that button (one "press" event);
--      inside a held button's rect -> none (no second press, no aim);
--   2. else inside the stick zone and no stick finger yet -> stick (dynamic: the origin is where it touched);
--   3. else inside the aim zone and no aim finger yet -> aim;
--   4. else none.
-- A finger that began as stick, aim or none NEVER presses a button, whatever it later crosses; a button finger releases
-- exactly once (ended or cancelAll). The aim finger, and a button finger of a `dragAims` button (Attack, Throw Prep),
-- add their movement to the aim delta, so the right thumb can aim while it holds a cut or a charge.
-- Resize rule (setLayout): a layout change with a finger down and different geometry cancels everything first (held
-- buttons release once, fingers are forgotten); an unchanged geometry just adopts the layout.

local TouchGestures = {}
TouchGestures.__index = TouchGestures

export type Rect = { x: number, y: number, w: number, h: number }
export type Layout = {
	stickZone: Rect,
	aimZone: Rect,
	buttons: { [string]: Rect },
	stickRadius: number, -- pixels of drag for a full stick
	deadzone: number, -- 0..1 of the radius
	sprintThreshold: number, -- 0..1 raw stick magnitude that sprints; above 1 disables sprint
	dragAims: { [string]: boolean },
	-- Set by TouchLayout.compute (optional so hand-built layouts in specs stay valid):
	viewport: { w: number, h: number }?,
	safe: Rect?, -- the safe rect in viewport pixels
	unit: number?, -- the layout scale u
	stickRest: { x: number, y: number }?, -- centre of the resting stick ring
	centreClear: Rect?, -- the reticle/HUD box the buttons avoid
	minUnitMet: boolean?, -- false when u ended below Tuning.Touch.MinUnit
}
export type Event = { kind: "press" | "release", button: string }

type Finger = { role: string, button: string?, x: number, y: number }

export type Gestures = typeof(setmetatable(
	{} :: {
		layout: Layout,
		fingers: { [number]: Finger },
		enabled: { [string]: boolean },
		heldBy: { [string]: number }, -- button -> finger id
		stickId: number?,
		stickOrigin: { number },
		stickRaw: { number }, -- x right, y forward, radius-normalised and clamped to 1
		aimId: number?,
		aimX: number,
		aimY: number,
	},
	TouchGestures
))

-- Hit-test order (the buttons do not overlap; this only makes ties deterministic).
local BUTTON_ORDER = { "Attack", "ThrowPrep", "Interact", "Recover", "Shove" }

local function inside(rect: Rect, x: number, y: number): boolean
	return x >= rect.x and x < rect.x + rect.w and y >= rect.y and y < rect.y + rect.h
end

function TouchGestures.new(layout: Layout): Gestures
	return setmetatable({
		layout = layout,
		fingers = {},
		enabled = { Attack = true, ThrowPrep = true, Interact = true, Recover = true, Shove = false },
		heldBy = {},
		stickId = nil,
		stickOrigin = { 0, 0 },
		stickRaw = { 0, 0 },
		aimId = nil,
		aimX = 0,
		aimY = 0,
	}, TouchGestures)
end

local function sameRect(a: Rect?, b: Rect?): boolean
	return a ~= nil and b ~= nil and a.x == b.x and a.y == b.y and a.w == b.w and a.h == b.h
end

-- Did the screen geometry (viewport size or safe rect) change? A layout without them counts as changed.
local function geometryChanged(old: Layout, new: Layout): boolean
	local ov, nv = old.viewport, new.viewport
	if ov == nil or nv == nil or ov.w ~= nv.w or ov.h ~= nv.h then
		return true
	end
	return not sameRect(old.safe, new.safe)
end

-- A resize or rotation. With no finger down, or the same geometry, the layout is just adopted. With a finger down and
-- changed geometry the old finger positions mean nothing, so `beforeReset` (if any) runs, everything is cancelled (each
-- held button releases exactly once; the events are returned) and the old fingers are forgotten; then the layout is
-- adopted. Later touches use the new geometry.
function TouchGestures.setLayout(self: Gestures, layout: Layout, beforeReset: (() -> ())?): { Event }
	local events: { Event } = {}
	if next(self.fingers) ~= nil and geometryChanged(self.layout, layout) then
		if beforeReset ~= nil then
			beforeReset()
		end
		events = self:cancelAll()
	end
	self.layout = layout
	return events
end

-- A disabled button is ignored by hit tests (a touch there falls through to the zones); one already held still releases.
function TouchGestures.setEnabled(self: Gestures, button: string, on: boolean)
	self.enabled[button] = on
end

function TouchGestures.began(self: Gestures, id: number, x: number, y: number): { Event }
	local events: { Event } = {}
	if self.fingers[id] ~= nil then
		return events
	end
	local layout = self.layout
	for _, name in BUTTON_ORDER do
		local rect = layout.buttons[name]
		if rect ~= nil and self.enabled[name] == true and inside(rect, x, y) then
			if self.heldBy[name] ~= nil then
				self.fingers[id] = { role = "none", x = x, y = y }
			else
				self.heldBy[name] = id
				self.fingers[id] = { role = "button", button = name, x = x, y = y }
				table.insert(events, { kind = "press", button = name })
			end
			return events
		end
	end
	if self.stickId == nil and inside(layout.stickZone, x, y) then
		self.stickId = id
		self.stickOrigin = { x, y }
		self.stickRaw = { 0, 0 }
		self.fingers[id] = { role = "stick", x = x, y = y }
	elseif self.aimId == nil and inside(layout.aimZone, x, y) then
		self.aimId = id
		self.fingers[id] = { role = "aim", x = x, y = y }
	else
		self.fingers[id] = { role = "none", x = x, y = y }
	end
	return events
end

function TouchGestures.moved(self: Gestures, id: number, x: number, y: number): { Event }
	local finger = self.fingers[id]
	if finger == nil then
		return {}
	end
	local dx, dy = x - finger.x, y - finger.y
	finger.x, finger.y = x, y
	if finger.role == "stick" then
		local radius = math.max(self.layout.stickRadius, 1)
		local vx = (x - self.stickOrigin[1]) / radius
		local vy = (self.stickOrigin[2] - y) / radius -- screen up is forward
		local magnitude = math.sqrt(vx * vx + vy * vy)
		if magnitude > 1 then
			vx, vy = vx / magnitude, vy / magnitude
		end
		self.stickRaw = { vx, vy }
	elseif finger.role == "aim" or (finger.role == "button" and self.layout.dragAims[finger.button :: string] == true) then
		self.aimX += dx
		self.aimY += dy
	end
	return {}
end

local function drop(self: Gestures, id: number, events: { Event })
	local finger = self.fingers[id]
	if finger == nil then
		return
	end
	self.fingers[id] = nil
	if finger.role == "stick" then
		self.stickId = nil
		self.stickRaw = { 0, 0 }
	elseif finger.role == "aim" then
		self.aimId = nil
	elseif finger.role == "button" then
		local name = finger.button :: string
		self.heldBy[name] = nil
		table.insert(events, { kind = "release", button = name })
	end
end

function TouchGestures.ended(self: Gestures, id: number): { Event }
	local events: { Event } = {}
	drop(self, id, events)
	return events
end

-- Focus loss, reassignment, switching away from touch: release every held button once and drop every finger.
function TouchGestures.cancelAll(self: Gestures): { Event }
	local events: { Event } = {}
	local ids = {}
	for id in self.fingers do
		table.insert(ids, id)
	end
	table.sort(ids)
	for _, id in ids do
		drop(self, id, events)
	end
	self.stickId, self.aimId = nil, nil
	self.stickRaw = { 0, 0 }
	self.aimX, self.aimY = 0, 0
	return events
end

-- Stick: x right, y forward, magnitude <= 1, the deadzone rescaled so the output starts at 0 at its edge.
function TouchGestures.move(self: Gestures): (number, number)
	local vx, vy = self.stickRaw[1], self.stickRaw[2]
	local magnitude = math.sqrt(vx * vx + vy * vy)
	local dead = self.layout.deadzone
	if magnitude <= dead or magnitude <= 0 then
		return 0, 0
	end
	local scaled = math.min((magnitude - dead) / (1 - dead), 1)
	return vx / magnitude * scaled, vy / magnitude * scaled
end

function TouchGestures.sprinting(self: Gestures): boolean
	local vx, vy = self.stickRaw[1], self.stickRaw[2]
	return math.sqrt(vx * vx + vy * vy) >= self.layout.sprintThreshold
end

-- Pixels of aim drag since the last take (x right, y down); zeroed by the take.
function TouchGestures.takeAimDelta(self: Gestures): (number, number)
	local x, y = self.aimX, self.aimY
	self.aimX, self.aimY = 0, 0
	return x, y
end

function TouchGestures.held(self: Gestures, button: string): boolean
	return self.heldBy[button] ~= nil
end

return TouchGestures
