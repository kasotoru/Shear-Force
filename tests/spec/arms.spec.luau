-- Arm chain proportions and the lean-driven arm balance reaction (ArmChain.luau, ArmBalance.luau).

local Tuning = require(Shared.Tuning)
local ArmChain = require(Shared.ArmChain)
local ArmBalance = require(Shared.ArmBalance)

local Rig = Tuning.Rig

-- Height of the lowest hand point relative to the pelvis joint (the pelvis part's centre), upright and neutral:
-- the torso centre sits half a pelvis plus half a torso above it.
local function handBottomBelowPelvis(sideSign, pose)
	local chain = ArmChain.solve(sideSign, pose)
	local torsoCentre = Rig.PelvisSize.Y * 0.5 + Rig.TorsoSize.Y * 0.5
	return -(torsoCentre + ArmChain.handLowestY(chain))
end

T.test("arms: relaxed hands hang about 0.8 studs below the pelvis joint, as on the saved rig", function()
	local rest = ArmBalance.rest()
	for _, sideSign in { -1, 1 } do
		local below = handBottomBelowPelvis(sideSign, if sideSign < 0 then rest.Left else rest.Right)
		T.note(string.format("hand bottom %.3f studs below the pelvis joint (side %d)", below, sideSign))
		-- Workspace.ShearForceRobotR15 measures 0.773 (its upper arms tilt slightly further forward at rest).
		T.near(below, 0.79, 0.03, "relaxed hand bottom")
	end
end)

T.test("arms: the chain is connected and the joints keep their segment lengths", function()
	for _, pose in { ArmBalance.restArm(), { swing = 0.7, flail = 1.2, elbow = 0.9, wrist = -0.4 } } do
		local chain = ArmChain.solve(1, pose)
		T.near((chain.elbow - chain.shoulder).Magnitude, Rig.UpperArmLength, 1e-6, "upper arm length")
		T.near((chain.wrist - chain.elbow).Magnitude, Rig.ForeArmLength, 1e-6, "forearm length")
		T.near((chain.hand.position - chain.wrist).Magnitude, Rig.HandSize.Y * 0.5, 1e-6, "hand attached at the wrist")
		-- the segment centres sit halfway between their joints
		T.near(((chain.upperArm.position - chain.shoulder) - (chain.elbow - chain.upperArm.position)).Magnitude, 0, 1e-6, "upper centre")
		T.near(((chain.foreArm.position - chain.elbow) - (chain.wrist - chain.foreArm.position)).Magnitude, 0, 1e-6, "forearm centre")
	end
end)

T.test("arms: hands stay away from the body and the pelvis when relaxed", function()
	local chain = ArmChain.solve(1, ArmBalance.restArm())
	T.check(chain.hand.position.X - Rig.HandSize.X * 0.5 > Rig.PelvisSize.X * 0.5, "hand outside the pelvis")
end)

local DT = 1 / 120

local function run(state, forward, right, blend, seconds, record)
	for _ = 1, math.floor(seconds / DT) do
		ArmBalance.step(state, forward, right, blend, DT)
		if record then
			record(ArmBalance.pose(state, 0, 0))
		end
	end
end

T.test("arm balance: arms shoot out quickly when the body leans and settle back slowly", function()
	local state = ArmBalance.new()
	run(state, 0.9, 0, 0, 0.25)
	T.check(state.reach > 0.8, "mostly out within a quarter second: " .. state.reach)
	local peak = state.reach
	run(state, 0.9, 0, 0, 0.5, function()
		peak = math.max(peak, state.reach)
	end)
	T.check(peak < 1.2, "slight overshoot only")
	local pose = ArmBalance.pose(state, 0, 0)
	T.check(pose.Left.flail > 1.1 and pose.Right.flail > 1.1, "arms out to the sides")
	T.check(pose.Left.swing < -0.3, "swept back against a forward lean")
	T.check(pose.Left.elbow < 0.4, "elbows straighten to carry the load")
	-- release the lean: the way back is slower than the way out and never overshoots below rest
	local back = 0
	local lowest = 1
	while state.reach > 0.5 and back < 5 do
		run(state, 0, 0, 0, DT)
		back += DT
		lowest = math.min(lowest, state.reach)
	end
	T.check(back > 0.12, "slow return: half way back after " .. back)
	run(state, 0, 0, 0, 2, function()
		lowest = math.min(lowest, state.reach)
	end)
	T.check(lowest > -0.01, "no overshoot past relaxed")
	T.check(state.reach < 0.01, "settled")
end)

T.test("arm balance: the transition is continuous in both directions", function()
	local state = ArmBalance.new()
	local previous = ArmBalance.pose(state, 0, 0)
	local worst = 0
	local function track(pose)
		for _, side in { "Left", "Right" } do
			for key, value in pose[side] do
				worst = math.max(worst, math.abs(value - previous[side][key]))
			end
		end
		previous = pose
	end
	-- a stumble that appears and fades, with the lean jumping as a trip would make it
	run(state, 0.8, 0.3, 0.2, 0.6, track)
	run(state, 0, 0, 0, 1.5, track)
	T.check(worst < 0.1, "no pose jump between ticks (under 12 rad/s): worst per-tick change " .. worst)
	T.note(string.format("largest arm joint change per 1/120 s tick: %.4f rad", worst))
end)

T.test("arm balance: the arm away from a sideways lean rises higher", function()
	local state = ArmBalance.new()
	run(state, 0, 0.9, 0, 1)
	local pose = ArmBalance.pose(state, 0, 0)
	T.check(pose.Left.flail > pose.Right.flail + 0.2, "leaning right lifts the left arm")
end)

T.test("arm balance: the run pump gives way to the reaction", function()
	local state = ArmBalance.new()
	local running = ArmBalance.pose(state, math.pi / 2, 1)
	T.check(math.abs(running.Left.swing) > 0.5, "pumping while running")
	run(state, 0.9, 0, 0, 1)
	local reacting = ArmBalance.pose(state, math.pi / 2, 1)
	T.check(math.abs(reacting.Left.swing - reacting.Right.swing) < 0.05, "both arms sweep together, not counter-swinging")
end)
