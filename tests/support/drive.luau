-- Scenario driver for the offline specs: runs a Controller through FixedStep at a chosen frame rate with a
-- scripted input function, and records what happened. Exposed to specs as the global `Drive`.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local Controller = require(Shared.Controller)
local FixedStep = require(Shared.FixedStep)

local Drive = {}

Drive.FORWARD = Vector3.new(0, 0, -1) -- spawn facing, down the lane toward the crate
Drive.BACK = Vector3.new(0, 0, 1)
Drive.RIGHT = Vector3.new(1, 0, 0)
Drive.LEFT = Vector3.new(-1, 0, 0)
Drive.NONE = Vector3.new(0, 0, 0)

function Drive.arenaWorld()
	return World.fromLayout(Tuning.Arena.Boxes)
end

-- A controller in the arena. `spawn` defaults to the arena spawn.
function Drive.new(spawn: Vector3?, world: any?)
	local w = world or Drive.arenaWorld()
	return Controller.new(w, spawn or Tuning.Arena.SpawnPosition, Tuning.Arena.SpawnFacing)
end

export type Trace = {
	maxLean: number,
	maxSpeed: number,
	modes: { [string]: number }, -- seconds spent in each mode
	firstStumbleAt: number?,
	firstFallAt: number?,
	fallPosition: Vector3?, -- body position on the step the fall started
	plantedSlip: number, -- largest movement of a foot while it stayed planted (stance anchoring)
	stepSides: { string },
	maxFootHeight: number, -- highest planted sole while upright
}

-- Run for `seconds` of game time at `fps`. inputFn(t, state) -> (move, sprint, recover?)
function Drive.run(controller, seconds: number, fps: number, inputFn): Trace
	local fixed = FixedStep.new()
	local trace: Trace = {
		maxLean = 0,
		maxSpeed = 0,
		modes = {},
		firstStumbleAt = nil,
		firstFallAt = nil,
		plantedSlip = 0,
		stepSides = {},
		maxFootHeight = -math.huge,
	}
	local frame = 1 / fps
	local frames = math.floor(seconds * fps + 0.5)
	local lastPlanted = {}
	local lastSteps = controller:getState().counters.steps
	for frameIndex = 0, frames - 1 do
		local elapsed = frameIndex / fps -- integer frame count: no float drift in when inputs change
		local state = controller:getState()
		local move, sprint, recover = inputFn(elapsed, state)
		if recover then
			controller:requestRecover()
		end
		fixed:advance(frame, function(dt)
			controller:step({ move = move, sprint = sprint and true or false }, dt)
			local s = controller:getState()
			trace.maxLean = math.max(trace.maxLean, s.lean.Magnitude)
			trace.maxSpeed = math.max(trace.maxSpeed, s.velocity.Magnitude)
			trace.modes[s.mode] = (trace.modes[s.mode] or 0) + dt
			if s.mode == "Stumble" and trace.firstStumbleAt == nil then
				trace.firstStumbleAt = s.time
			end
			if s.mode == "Fallen" and trace.firstFallAt == nil then
				trace.firstFallAt = s.time
				trace.fallPosition = s.position
			end
			if s.counters.steps ~= lastSteps then
				lastSteps = s.counters.steps
				for _, foot in s.feet do
					if foot.state == "Stepping" and foot.elapsed <= dt + 1e-9 then
						table.insert(trace.stepSides, foot.side)
					end
				end
			end
			if s.mode == "Upright" then
				for index, foot in s.feet do
					local previous = lastPlanted[index]
					if foot.state == "Planted" then
						trace.maxFootHeight = math.max(trace.maxFootHeight, foot.position.Y)
						if previous then
							trace.plantedSlip = math.max(trace.plantedSlip, (foot.position - previous).Magnitude)
						end
						lastPlanted[index] = foot.position
					else
						lastPlanted[index] = nil
					end
				end
			else
				lastPlanted = {}
			end
		end)
	end
	return trace
end

-- Stand-in for a hard hit (combat and hard collisions come in later passes): tips the torso past what anything can
-- hold, so the next step falls along `direction`. Used where a spec needs a fall at a chosen spot.
function Drive.knockOver(controller, direction: Vector3)
	local s = controller:getState()
	local flat = Vector3.new(direction.X, 0, direction.Z).Unit
	s.tilt = flat * (Tuning.Body.HardFallTilt + 0.05)
	s.tiltRate = flat * 1.5
	-- A hit is a disrupting event (combat and hard collisions come in later passes).
	s.disruption = { time = s.time, kind = "collision", detail = "knocked over" }
end

-- Run until the robot is down (at most `seconds`): sprint ahead, and knock it over along its travel once `when(state)`.
function Drive.runToFall(controller, seconds: number, fps: number, when: (any) -> boolean, inputFn)
	local knocked = false
	return Drive.run(controller, seconds, fps, function(t, s)
		if not knocked and (s.mode == "Upright" or s.mode == "Stumble") and when(s) then
			knocked = true
			Drive.knockOver(controller, if s.velocity.Magnitude > 0.1 then s.velocity else s.facing)
		end
		if inputFn then
			return inputFn(t, s)
		end
		return if knocked then Drive.NONE else Drive.FORWARD, not knocked
	end)
end

function Drive.describe(label: string, controller, trace: Trace)
	local s = controller:getState()
	local c = s.counters
	T.note(
		string.format(
			"%s: maxPlantedY=%.2f mode=%s pos=(%.2f,%.2f,%.2f) speed=%.2f maxSpeed=%.2f maxLean=%.2f stumbles=%d catches=%d trips=%d scuffs=%d falls=%d steps=%d reason=%s",
			label,
			trace.maxFootHeight,
			s.mode,
			s.position.X,
			s.position.Y,
			s.position.Z,
			s.velocity.Magnitude,
			trace.maxSpeed,
			trace.maxLean,
			c.stumbles,
			c.catches,
			c.trips,
			c.scuffs,
			c.falls,
			c.steps,
			s.lastReason
		)
	)
end

return Drive
