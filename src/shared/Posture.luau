--!strict
-- Head and torso posture from the aim. Pure scalar math (no instances), so the view uses it and the offline
-- specs run it unmodified.
--
-- The aim is the camera's look direction: a yaw relative to the pelvis facing and a vertical pitch (radians,
-- positive looking up). The solver splits it between two bounded joints with time-based smoothing:
--   waist  torso about a pivot at the pelvis: limited yaw, forward/backward bend (looking down bends forward)
--   neck   head relative to the torso: takes whatever the torso has not
-- The head leads (fast neck, slow waist), so the torso follows partway. It is presentation only: nothing here
-- feeds the Controller, so aiming alone can never unbalance a planted robot.

local Tuning = require(script.Parent.Tuning)

local Posture = {}

export type State = {
	neckYaw: number, -- head yaw relative to the torso (radians, positive turns left)
	neckPitch: number, -- head pitch relative to the torso (positive = nose down)
	waistYaw: number, -- torso yaw relative to the pelvis
	waistPitch: number, -- torso bend relative to the pelvis (positive = forward)
}

function Posture.new(): State
	return { neckYaw = 0, neckPitch = 0, waistYaw = 0, waistPitch = 0 }
end

function Posture.reset(state: State)
	state.neckYaw, state.neckPitch, state.waistYaw, state.waistPitch = 0, 0, 0, 0
end

-- A copy with every angle scaled (used to fade the posture out of a fall).
function Posture.scaled(state: State, factor: number): State
	return {
		neckYaw = state.neckYaw * factor,
		neckPitch = state.neckPitch * factor,
		waistYaw = state.waistYaw * factor,
		waistPitch = state.waistPitch * factor,
	}
end

function Posture.wrap(angle: number): number
	return (angle + math.pi) % (2 * math.pi) - math.pi
end

-- Move `current` toward `goal` with time-based smoothing (frame-rate independent), no faster than maxRate.
local function ease(current: number, goal: number, sharpness: number, maxRate: number, dt: number): number
	local delta = (goal - current) * (1 - math.exp(-sharpness * dt))
	local limit = maxRate * dt
	return current + math.clamp(delta, -limit, limit)
end

-- The posture Posture.step eases toward for a steady aim, with no smoothing or history (the combat torso: a pure
-- function of its arguments, so every machine builds the same shoulder). Arguments as in Posture.step. Aim straight
-- behind takes the sign of the wrapped yaw (step's WrapHold has no meaning without a current state).
function Posture.goal(aimYawRelative: number, aimPitch: number, instability: number): State
	local settings = Tuning.Posture
	local limitScale = 1 - (1 - settings.UnstableLimitScale) * math.clamp(instability, 0, 1)
	local relative = Posture.wrap(aimYawRelative)
	local down = -aimPitch
	local waistYawMax = settings.WaistYawMax * limitScale
	local neckYawMax = settings.NeckYawMax * limitScale
	local waistYaw = math.clamp(relative * settings.WaistYawShare, -waistYawMax, waistYawMax)
	local waistPitch =
		math.clamp(down * settings.WaistPitchShare, -settings.WaistPitchBackMax * limitScale, settings.WaistPitchForwardMax * limitScale)
	return {
		neckYaw = math.clamp(relative - waistYaw, -neckYawMax, neckYawMax),
		neckPitch = math.clamp(down - waistPitch, -settings.NeckPitchUpMax * limitScale, settings.NeckPitchDownMax * limitScale),
		waistYaw = waistYaw,
		waistPitch = waistPitch,
	}
end

-- Advance the posture one frame.
--   aimYawRelative  aim yaw minus pelvis yaw (any multiple of 2 pi; wrapped here)
--   aimPitch        camera look elevation, positive up
--   instability     0..1, shrinks the joint limits so the physical lean stays readable while stumbling
function Posture.step(state: State, aimYawRelative: number, aimPitch: number, instability: number, dt: number)
	local settings = Tuning.Posture
	local limitScale = 1 - (1 - settings.UnstableLimitScale) * math.clamp(instability, 0, 1)

	local relative = Posture.wrap(aimYawRelative)
	-- Aim almost straight behind: the sign of the target would flip with the smallest mouse move. Keep the side
	-- the head is already on, so it holds at its limit instead of swinging through the front.
	local total = state.neckYaw + state.waistYaw
	if math.abs(relative) > math.pi - settings.WrapHold and math.abs(total) > 1e-3 then
		relative = math.abs(relative) * (if total > 0 then 1 else -1)
	end

	local waistYawMax = settings.WaistYawMax * limitScale
	local neckYawMax = settings.NeckYawMax * limitScale
	local waistYawGoal = math.clamp(relative * settings.WaistYawShare, -waistYawMax, waistYawMax)
	-- The head aims for what the torso has not yet turned (the torso's current angle, not its goal: it leads).
	local neckYawGoal = math.clamp(relative - state.waistYaw, -neckYawMax, neckYawMax)

	local down = -aimPitch -- positive = looking down
	local waistPitchGoal =
		math.clamp(down * settings.WaistPitchShare, -settings.WaistPitchBackMax * limitScale, settings.WaistPitchForwardMax * limitScale)
	local neckPitchGoal = math.clamp(down - state.waistPitch, -settings.NeckPitchUpMax * limitScale, settings.NeckPitchDownMax * limitScale)

	state.neckYaw = ease(state.neckYaw, neckYawGoal, settings.NeckSharpness, settings.NeckMaxRate, dt)
	state.neckPitch = ease(state.neckPitch, neckPitchGoal, settings.NeckSharpness, settings.NeckMaxRate, dt)
	state.waistYaw = ease(state.waistYaw, waistYawGoal, settings.WaistSharpness, settings.WaistMaxRate, dt)
	state.waistPitch = ease(state.waistPitch, waistPitchGoal, settings.WaistSharpness, settings.WaistMaxRate, dt)
end

return Posture
