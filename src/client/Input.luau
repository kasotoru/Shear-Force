--!strict
-- Keyboard bindings through the Input Action System. One high-priority, sinking InputContext owns WASD,
-- Left Shift, Space, R, F3, M, E (pick up), the right mouse button (throw power), the left mouse button (throw) and Q
-- (first person) while the prototype runs, so the default player scripts do not also act on
-- them. Built at runtime from Tuning.Bindings; destroy() removes it.

local Players = game:GetService("Players")

local Tuning = require(game:GetService("ReplicatedStorage"):WaitForChild("ShearForce"):WaitForChild("Tuning"))

local CONTEXT_NAME = "ShearForcePlayContext"

local Input = {}
Input.__index = Input

export type Input = typeof(setmetatable(
	{} :: {
		context: InputContext,
		move: InputAction,
		sprint: InputAction,
		connections: { RBXScriptConnection },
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

-- handlers: onRecover, onReset, onDebugToggle, onCursorToggle, onPickUp, onPowerPressed, onPowerReleased, onThrow,
-- onViewToggle
function Input.new(handlers: { [string]: () -> () }): Input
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
	pressAction("Throw", bindings.Throw, handlers.onThrow)
	local power = action(context, "PowerThrow", Enum.InputActionType.Bool)
	keyBinding(power, bindings.PowerThrow)
	if handlers.onPowerPressed then
		table.insert(connections, power.Pressed:Connect(handlers.onPowerPressed))
	end
	if handlers.onPowerReleased then
		table.insert(connections, power.Released:Connect(handlers.onPowerReleased))
	end

	context.Parent = Players.LocalPlayer:WaitForChild("PlayerScripts")
	return setmetatable({ context = context, move = move, sprint = sprint, connections = connections }, Input)
end

-- WASD as a Vector2: X right, Y forward, magnitude <= 1.
function Input.getMove(self: Input): Vector2
	local state = self.move:GetState()
	if typeof(state) ~= "Vector2" then
		return Vector2.zero
	end
	local v = state :: Vector2
	if v.Magnitude > 1 then
		return v.Unit
	end
	return v
end

function Input.isSprinting(self: Input): boolean
	return self.sprint:GetState() == true
end

function Input.destroy(self: Input)
	for _, connection in self.connections do
		connection:Disconnect()
	end
	table.clear(self.connections)
	self.context:Destroy()
end

return Input
