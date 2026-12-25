--!strict
-- Fixed-timestep accumulator: render frames of any length advance the simulation in equal steps, so the
-- movement behaves the same at 30, 60 or 240 frames per second.

local Tuning = require(script.Parent.Tuning)

local FixedStep = {}
FixedStep.__index = FixedStep

export type FixedStep = typeof(setmetatable({} :: { step: number, accumulator: number, maxFrame: number }, FixedStep))

function FixedStep.new(rate: number?, maxFrame: number?): FixedStep
	return setmetatable({
		step = 1 / (rate or Tuning.Simulation.StepRate),
		accumulator = 0,
		maxFrame = maxFrame or Tuning.Simulation.MaxFrameTime,
	}, FixedStep)
end

-- Call `tick(step)` as many times as the elapsed frame time allows. Returns the number of steps run.
function FixedStep.advance(self: FixedStep, frameTime: number, tick: (number) -> ()): number
	self.accumulator += math.min(math.max(frameTime, 0), self.maxFrame)
	local count = 0
	while self.accumulator >= self.step - 1e-9 do
		self.accumulator -= self.step
		tick(self.step)
		count += 1
	end
	return count
end

function FixedStep.reset(self: FixedStep)
	self.accumulator = 0
end

return FixedStep
