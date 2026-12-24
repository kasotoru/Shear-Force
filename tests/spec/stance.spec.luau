-- Phase 3: one stance frame. The simulation and the view take the hip joints, the crouch and the leg solution
-- from Legs, so what the simulation counts as a contact is exactly what the view can draw: every planted foot is
-- reached without pulling the ankle in, knees bend forward and out and never cross or collapse, and planted feet
-- never slide. A contact the leg can no longer reach stops counting and steps.

local Controller = require(Shared.Controller)
local Legs = require(Shared.Legs)
local Tuning = require(Shared.Tuning)
local World = require(Shared.World)

local Rig = Tuning.Rig
local DT = 1 / 120
local OPEN = World.fromLayout({
	{ name = "Floor", kind = "floor", center = Vector3.new(0, -0.5, 0), size = Vector3.new(600, 1, 600) },
})
local F, B, R, L = Drive.FORWARD, Drive.BACK, Drive.RIGHT, Drive.LEFT

local function dirAt(deg: number): Vector3
	local a = math.rad(deg)
	return Vector3.new(math.sin(a), 0, -math.cos(a))
end

type Audit = {
	ticks: number,
	plantedUnreached: number,
	swingUnreached: number,
	worstKneeNote: string,
	worstKneeGap: number, -- smallest distance from the left knee to the right knee along the body's right
	worstKneeSide: number, -- smallest knee offset toward its own side of the body centre (studs)
	worstKneeForward: number, -- smallest knee offset ahead of the hip-ankle line (studs)
	tightestFold: number, -- shortest hip-to-ankle distance asked for, as a share of the leg
	worstSlide: number,
	maxCrouch: number,
}

local function newAudit(): Audit
	return {
		ticks = 0,
		plantedUnreached = 0,
		swingUnreached = 0,
		worstKneeNote = "",
		worstKneeGap = math.huge,
		worstKneeSide = math.huge,
		worstKneeForward = math.huge,
		tightestFold = math.huge,
		worstSlide = 0,
		maxCrouch = 0,
	}
end

-- Pose both legs exactly as the view does and record the worst case.
local function audit(a: Audit, s, plantedAt: { Vector3? })
	if s.mode ~= "Upright" and s.mode ~= "Stumble" then
		return
	end
	a.ticks += 1
	a.maxCrouch = math.max(a.maxCrouch, s.crouch)
	local crouch = s.crouch + Rig.StumbleCrouch * s.stumbleBlend
	local right = Legs.right(s.facing)
	local knees = {}
	for index, foot in s.feet do
		local hip = Legs.hipJoint(s.position, s.facing, foot.sideSign, crouch)
		local leg = Legs.solve(hip, foot.position, s.facing, foot.facing, foot.sideSign)
		knees[foot.sideSign] = leg.knee
		local planted = foot.state == "Planted"
		if not leg.reached then
			if planted then
				a.plantedUnreached += 1
			else
				a.swingUnreached += 1
			end
		end
		local rawAnkle = foot.position + Vector3.new(0, Rig.FootSize.Y, 0)
		a.tightestFold = math.min(a.tightestFold, (rawAnkle - hip).Magnitude / (Rig.ThighLength + Rig.ShinLength))
		local kneeSide = (leg.knee - s.position):Dot(right) * foot.sideSign
		if kneeSide < a.worstKneeSide then
			a.worstKneeSide = kneeSide
			a.worstKneeNote = string.format(
				"%s foot %s side %.2f (start %.2f target %.2f u %.2f), hip side %.2f, mode %s, speed %.1f",
				foot.side,
				foot.state,
				(foot.position - s.position):Dot(right) * foot.sideSign,
				(foot.start - s.position):Dot(right) * foot.sideSign,
				(foot.target - s.position):Dot(right) * foot.sideSign,
				foot.elapsed / math.max(foot.duration, 1e-6),
				(hip - s.position):Dot(right) * foot.sideSign,
				s.mode,
				s.velocity.Magnitude
			)
		end
		a.worstKneeForward = math.min(a.worstKneeForward, (leg.knee - (leg.hip + leg.ankle) * 0.5):Dot(s.facing))
		local was = plantedAt[index]
		if planted and was then
			local d = foot.position - was
			a.worstSlide = math.max(a.worstSlide, Vector3.new(d.X, 0, d.Z).Magnitude)
		end
		plantedAt[index] = if planted then foot.position else nil
	end
	a.worstKneeGap = math.min(a.worstKneeGap, (knees[1] - knees[-1]):Dot(right))
end

local function runAudited(a: Audit, world, spawn: Vector3, seconds: number, aim: Vector3?, inputFn)
	local c = Controller.new(world, spawn, Vector3.new(0, 0, -1))
	local plantedAt: { Vector3? } = {}
	for i = 1, math.floor(seconds / DT) do
		local move, sprint = inputFn(i * DT)
		c:step({ move = move, sprint = sprint, aim = aim }, DT)
		audit(a, c:getState(), plantedAt)
	end
	return c:getState()
end

T.test("stance frame: planted feet are reached, knees bend forward and out, nothing slides or collapses", function()
	local a = newAudit()
	local AIM = Vector3.new(0, 0, -1)
	for _, sprint in { false, true } do
		for _, deg in { 45, 90, 135, 180, -90, -135 } do
			runAudited(a, OPEN, Vector3.new(0, 0, 200), 3.5, nil, function(t)
				return if t < 1.5 then F else dirAt(deg), sprint
			end)
		end
		for _, side in { R, L } do
			runAudited(a, OPEN, Vector3.new(0, 0, 200), 3, AIM, function(t)
				return if t < 1 then F elseif t < 2 then side else -side, sprint
			end)
		end
		runAudited(a, OPEN, Vector3.new(0, 0, 200), 3, AIM, function(t)
			return if t < 1 then F elseif t < 2 then B else (B + R).Unit, sprint
		end)
		-- The arena: the crate (stepping up, trips and catches) and its walls.
		runAudited(a, Drive.arenaWorld(), Tuning.Arena.SpawnPosition, 4, nil, function(t)
			return if t < 2.4 then F else dirAt(30), sprint
		end)
	end
	print(
		string.format(
			"%d ticks: planted unreached %d, swing unreached %d, knee side %.2f, knee forward %.2f, fold %.2f, slide %.4f, crouch %.2f",
			a.ticks,
			a.plantedUnreached,
			a.swingUnreached,
			a.worstKneeSide,
			a.worstKneeForward,
			a.tightestFold,
			a.worstSlide,
			a.maxCrouch
		)
	)
	print(string.format("worst knee gap %.2f; knee past the centreline: %s", a.worstKneeGap, a.worstKneeNote))
	T.check(a.plantedUnreached == 0, string.format("every planted foot is reached from the shared hips (%d misses)", a.plantedUnreached))
	T.check(a.worstKneeGap > Rig.LegThickness, string.format("the knees never touch or cross (closest %.2f studs apart)", a.worstKneeGap))
	T.check(
		a.worstKneeSide > -Rig.StanceHalfWidth,
		string.format("no knee passes the other leg's hip (worst %.2f studs past the centreline)", -a.worstKneeSide)
	)
	T.check(a.worstKneeForward > -0.05, string.format("knees never bend backward (worst %.2f)", a.worstKneeForward))
	T.check(a.tightestFold >= Rig.MinLegFold, string.format("the legs never fold tighter than allowed (%.2f)", a.tightestFold))
	T.check(a.worstSlide < 1e-6, string.format("planted feet do not slide (%.4f studs)", a.worstSlide))
	T.check(a.maxCrouch <= Rig.MaxCrouch + 1e-6, "the crouch stays within MaxCrouch")
end)

T.test("stance frame: the view's hip joints are the simulation's hip anchors at the shared crouch", function()
	local c = Controller.new(OPEN, Vector3.new(0, 0, 200), Vector3.new(0, 0, -1))
	for _ = 1, 120 do
		c:step({ move = dirAt(60), sprint = true }, DT)
	end
	local s = c:getState()
	for _, foot in s.feet do
		local joint = Legs.hipJoint(s.position, s.facing, foot.sideSign, s.crouch)
		local anchor = Legs.hipAnchor(s.position, s.facing, foot.sideSign)
		T.near(joint.X, anchor.X, 1e-9, "same planar hip X")
		T.near(joint.Z, anchor.Z, 1e-9, "same planar hip Z")
		T.near(joint.Y, Legs.hipY(s.position.Y, s.crouch), 1e-9, "hip height from the shared crouch")
	end
end)

T.test("stance frame: a contact pushed out of reach stops counting and steps, it is not dragged", function()
	for _, sideSign in { -1, 1 } do
		local c = Controller.new(OPEN, Vector3.new(0, 0, 200), Vector3.new(0, 0, -1))
		for _ = 1, 60 do
			c:step({ move = Vector3.zero, sprint = false }, DT)
		end
		local s = c:getState()
		-- Shove the hips sideways, away from the foot on `sideSign`, further than that leg reaches.
		local away = Legs.right(s.facing) * -sideSign
		s.position += away * Legs.maxReach() -- past the leg's reach, whatever its length
		local index = if s.feet[1].sideSign == sideSign then 1 else 2
		local before = s.feet[index].position
		c:step({ move = Vector3.zero, sprint = false }, DT)
		s = c:getState()
		local foot = s.feet[index]
		local hip = Legs.hipAnchor(s.position, s.facing, sideSign)
		T.check(not Legs.canReach(s.position.Y, hip, before), "the shove put that foot out of reach")
		T.check(foot.state ~= "Planted", string.format("side %d: the stranded foot lifted for a replacement step", sideSign))
		T.check(s.balance.planted <= 1, "it no longer counts as support")
		local d = foot.position - before
		T.check(Vector3.new(d.X, 0, d.Z).Magnitude < 0.5, "it was not dragged after the body")
	end
end)
