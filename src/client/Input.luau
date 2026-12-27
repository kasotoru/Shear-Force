--!strict
-- Keyboard bindings through the Input Action System. One high-priority, sinking InputContext owns WASD,
-- Left Shift, Space, R, F3, M, E (pick up), the right mouse button (throw power), the left mouse button (throw, or
-- with the sword and no throw pending a cut: tap or hold and release) and Q
-- (first person) while the prototype runs, so the default player scripts do not also act on
-- them. Built at runtime from Tuning.Bindings; destroy() removes it.

local Players = game:GetService("Players")

local Tuning = require(game:GetService("ReplicatedStorage"):WaitForChild("ShearForce"):WaitForChild("Tuning"))

local TouchGestures = require(game:GetService("ReplicatedStorage"):WaitForChild("ShearForce"):WaitForChild("TouchGestures"))

local CONTEXT_NAME = "ShearForcePlayContext"

local Input = {}
Input.__index = Input

export type Input = typeof(setmetatable(
	{} :: {
		context: InputContext,
		move: InputAction,
		sprint: InputAction,
		connections: { RBXScriptConnection },
		touch: TouchGestures.Gestures?, -- the touch stick (setTouchSource); merged into getMove and isSprinting
	},
	Input
))

local function key(name: string): Enum.KeyCode
	local code = Enum.KeyCode:FromName(name)
	assert(code, "unknown KeyCode in Tuning.Bindings: " .. name)
	return code
end

local function action(context: InputContext, name: string, actionType: Enum.InputActionType): InputAction
	local inputAction = Instance.new("InputAction")
	inputAction.Name = name
	inputAction.Type = actionType
	inputAction.Parent = context
	return inputAction
end

local function keyBinding(parent: InputAction, keyName: string)
	local binding = Instance.new("InputBinding")
	binding.Name = "Keyboard"
	binding.KeyCode = key(keyName)
	binding.Parent = parent
end

-- Remove a context left behind by an earlier copy of the client (e.g. after a Rojo live sync).
function Input.removeStale()
	local playerScripts = Players.LocalPlayer:FindFirstChildOfClass("PlayerScripts")
	local stale = playerScripts and playerScripts:FindFirstChild(CONTEXT_NAME)
	if stale then
		stale:Destroy()
	end
end

-- Phase 4 debug keys (Tuning.Injury: 1-6 select a player component, Z/X/C damage it); Main only acts on them while
-- F3 is shown.
export type DebugHandlers = { select: (number) -> (), damage: (string) -> () }

-- handlers: onRecover, onReset, onDebugToggle, onCursorToggle, onPickUp, onPowerPressed, onPowerReleased, onThrow,
-- onThrowReleased (Pass 3: the left button's release lets a held sword cut go), onViewToggle, onShove (Phase 10: F)
function Input.new(handlers: { [string]: () -> () }, debug: DebugHandlers?): Input
	Input.removeStale()
	local bindings = Tuning.Bindings
	local context = Instance.new("InputContext")
	context.Name = CONTEXT_NAME
	context.Priority = 2000
	context.Sink = true

	local move = action(context, "Move", Enum.InputActionType.Direction2D)
	local moveBinding = Instance.new("InputBinding")
	moveBinding.Name = "Keyboard"
	moveBinding.Up = key(bindings.MoveUp)
	moveBinding.Down = key(bindings.MoveDown)
	moveBinding.Left = key(bindings.MoveLeft)
	moveBinding.Right = key(bindings.MoveRight)
	moveBinding.Parent = move

	local sprint = action(context, "Sprint", Enum.InputActionType.Bool)
	keyBinding(sprint, bindings.Sprint)

	local connections = {}
	local function pressAction(name: string, keyName: string, handler: (() -> ())?)
		local inputAction = action(context, name, Enum.InputActionType.Bool)
		keyBinding(inputAction, keyName)
		if handler then
			table.insert(connections, inputAction.Pressed:Connect(handler))
		end
	end
	pressAction("Recover", bindings.Recover, handlers.onRecover)
	pressAction("Reset", bindings.Reset, handlers.onReset)
	pressAction("DebugToggle", bindings.DebugToggle, handlers.onDebugToggle)
	pressAction("CursorToggle", bindings.CursorToggle, handlers.onCursorToggle)
	pressAction("PickUp", bindings.PickUp, handlers.onPickUp)
	pressAction("ViewToggle", bindings.ViewToggle, handlers.onViewToggle)
	-- Phase 10: F is the shove (a different key from F3, the debug toggle); Tuning.Bindings.Shove may rename it.
	pressAction("Shove", (bindings :: any).Shove or "F", handlers.onShove)
	local throw = action(context, "Throw", Enum.InputActionType.Bool)
	keyBinding(throw, bindings.Throw)
	if handlers.onThrow then
		table.insert(connections, throw.Pressed:Connect(handlers.onThrow))
	end
	if handlers.onThrowReleased then
		table.insert(connections, throw.Released:Connect(handlers.onThrowReleased))
	end
	local power = action(context, "PowerThrow", Enum.InputActionType.Bool)
	keyBinding(power, bindings.PowerThrow)
	if handlers.onPowerPressed then
		table.insert(connections, power.Pressed:Connect(handlers.onPowerPressed))
	end
	if handlers.onPowerReleased then
		table.insert(connections, power.Released:Connect(handlers.onPowerReleased))
	end

	if debug then
		local injury = Tuning.Injury
		for index, keyName in injury.DebugSelect do
			pressAction("DebugSelect" .. index, keyName, function()
				debug.select(index)
			end)
		end
		pressAction("DebugGlance", injury.DebugGlance, function()
			debug.damage("glance")
		end)
		pressAction("DebugQuick", injury.DebugQuick, function()
			debug.damage("quick")
		end)
		pressAction("DebugCommitted", injury.DebugCommitted, function()
			debug.damage("committed")
		end)
	end

	context.Parent = Players.LocalPlayer:WaitForChild("PlayerScripts")
	return setmetatable({ context = context, move = move, sprint = sprint, connections = connections, touch = nil }, Input)
end

-- Pass 4 Phase 6: the touch stick joins the keyboard (nil removes it). The larger magnitude wins; keys are unchanged.
function Input.setTouchSource(self: Input, gestures: TouchGestures.Gestures?)
	self.touch = gestures
end

-- WASD (and the touch stick) as a Vector2: X right, Y forward, magnitude <= 1.
function Input.getMove(self: Input): Vector2
	local state = self.move:GetState()
	local v = Vector2.zero
	if typeof(state) == "Vector2" then
		v = state :: Vector2
		if v.Magnitude > 1 then
			v = v.Unit
		end
	end
	local touch = self.touch
	if touch ~= nil then
		local tx, ty = touch:move()
		local stick = Vector2.new(tx, ty)
		if stick.Magnitude > v.Magnitude then
			return stick
		end
	end
	return v
end

function Input.isSprinting(self: Input): boolean
	if self.sprint:GetState() == true then
		return true
	end
	local touch = self.touch
	return touch ~= nil and touch:sprinting()
end

function Input.destroy(self: Input)
	for _, connection in self.connections do
		connection:Disconnect()
	end
	table.clear(self.connections)
	self.touch = nil
	self.context:Destroy()
end

return Input
