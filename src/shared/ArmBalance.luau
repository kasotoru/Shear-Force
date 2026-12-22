--!strict
-- Arm balance reaction. The arms are not a separate "stumble animation": they respond continuously to how far
-- the body leans. As the lean grows both arms shoot out to the sides and sweep opposite to the lean (a
-- counterweight), the elbows straighten to carry the load, and the arm on the side away from a sideways lean
-- rises higher. As the lean fades they settle back into the run swing. The reach, the sweep and the side bias
-- are springs, so entering and leaving a stumble is smooth in both directions: a fast, slightly overshooting
-- spring going out ("shoots out") and a slow, critically damped one coming back.
-- Pure scalar math (no instances), run unmodified by the offline specs.

local Tuning = require(script.Parent.Tuning)
local ArmChain = require(script.Parent.ArmChain)

local ArmBalance = {}

export type State = {
	reach: number, -- 0 relaxed .. 1 fully out
	reachVelocity: number,
	sweep: number, -- shoulder sweep opposite the lean (positive = arms swing forward)
	sweepVelocity: number,
	side: number, -- sideways lean bias, positive when leaning to the robot's right
	sideVelocity: number,
}
export type Pose = { Left: ArmChain.ArmPose, Right: ArmChain.ArmPose }

function ArmBalance.new(): State
	return { reach = 0, reachVelocity = 0, sweep = 0, sweepVelocity = 0, side = 0, sideVelocity = 0 }
end

function ArmBalance.reset(state: State)
	state.reach, state.reachVelocity, state.sweep, state.sweepVelocity, state.side, state.sideVelocity = 0, 0, 0, 0, 0, 0
end

-- One spring step toward `target` (semi-implicit Euler, sub-stepped so it is stable at any frame time).
local function spring(value: number, velocity: number, target: number, omega: number, zeta: number, dt: number): (number, number)
	local steps = math.max(1, math.ceil(dt * 240))
	local h = dt / steps
	for _ = 1, steps do
		velocity += (omega * omega * (target - value) - 2 * zeta * omega * velocity) * h
		value += velocity * h
	end
	return value, velocity
end

-- Advance the reaction. leanForward / leanRight are the body lean in the robot's own frame (positive leaning
-- forward / to the right); stumbleBlend is the Controller's 0..1 stumble share.
function ArmBalance.step(state: State, leanForward: number, leanRight: number, stumbleBlend: number, dt: number)
	local arm = Tuning.Arm
	local magnitude = math.sqrt(leanForward * leanForward + leanRight * leanRight)
	local leanReach = math.clamp(magnitude / arm.ReachLean, 0, 1)
	local reachTarget = math.max(leanReach, stumbleBlend)
	local forward, right = 0, 0
	if magnitude > 1e-4 then
		forward, right = leanForward / magnitude, leanRight / magnitude
	end
	local sweepTarget = -forward * arm.SweepMax * leanReach
	local sideTarget = right * leanReach

	local out = reachTarget > state.reach
	local omega = if out then arm.OutFrequency else arm.BackFrequency
	local zeta = if out then arm.OutDamping else arm.BackDamping
	state.reach, state.reachVelocity = spring(state.reach, state.reachVelocity, reachTarget, omega, zeta, dt)
	state.sweep, state.sweepVelocity = spring(state.sweep, state.sweepVelocity, sweepTarget, arm.SweepFrequency, arm.SweepDamping, dt)
	state.side, state.sideVelocity = spring(state.side, state.sideVelocity, sideTarget, arm.SweepFrequency, arm.SweepDamping, dt)
end

-- The relaxed standing pose of one arm.
function ArmBalance.restArm(): ArmChain.ArmPose
	local arm = Tuning.Arm
	return { swing = 0, flail = arm.RestFlail, elbow = arm.RestElbow, wrist = arm.RestWrist }
end

function ArmBalance.rest(): Pose
	return { Left = ArmBalance.restArm(), Right = ArmBalance.restArm() }
end

-- Arm angles for the current state. `runFraction` (0..1) and `phase` drive the running pump, which gives way
-- to the balance reaction as the arms reach out.
function ArmBalance.pose(state: State, phase: number, runFraction: number): Pose
	local arm = Tuning.Arm
	local reach = math.clamp(state.reach, 0, 1.25)
	local result: any = {}
	for _, sideSign in { -1, 1 } do
		local pump = math.sin(phase) * runFraction * arm.RunSwing
		local runBend = arm.RestElbow + runFraction * (0.5 + 0.7 * math.max(0, math.sin(phase) * sideSign))
		local flail = arm.RestFlail + (arm.ReachFlail - arm.RestFlail) * reach - sideSign * arm.SideBias * state.side
		result[if sideSign < 0 then "Left" else "Right"] = {
			swing = pump * sideSign * (1 - math.min(reach, 1)) + state.sweep,
			flail = math.clamp(flail, 0.02, arm.MaxFlail),
			elbow = runBend + (arm.ReachElbow - runBend) * math.min(reach, 1),
			wrist = arm.RestWrist + arm.ReachWrist * reach,
		}
	end
	return result :: Pose
end

function ArmBalance.lerpArm(a: ArmChain.ArmPose, b: ArmChain.ArmPose, t: number): ArmChain.ArmPose
	return {
		swing = a.swing + (b.swing - a.swing) * t,
		flail = a.flail + (b.flail - a.flail) * t,
		elbow = a.elbow + (b.elbow - a.elbow) * t,
		wrist = a.wrist + (b.wrist - a.wrist) * t,
	}
end

function ArmBalance.lerp(a: Pose, b: Pose, t: number): Pose
	return { Left = ArmBalance.lerpArm(a.Left, b.Left, t), Right = ArmBalance.lerpArm(a.Right, b.Right, t) }
end

return ArmBalance
