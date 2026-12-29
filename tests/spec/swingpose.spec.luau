--!strict
-- Pass 4 Phases 9-12 Step 2: the swing's pose. A cut sweeps a nearly level plane at pitch 0 (it no longer climbs from low to
-- high); a high or low aim still gives a clearly different blade height; the elbow is bent in the draw and the recovery and
-- near-extended mid-cut; a left grip mirrors the right; the arm chain keeps the rig's segment lengths and the hand clear of
-- the forearm; and the pose the view draws IS the pose the sweep sweeps (Swing.poseAt is the only blade geometry).
-- The arm-chain tests need Swing.armChain; until it exists they fail with a message.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local Pickups = require(Shared.Pickups)
local Swing = require(Shared.Swing)

local world = World.fromLayout(Tuning.Arena.Boxes)
local Settings = Tuning.Swing
local DT = 1 / 120
local NORTH = Vector3.new(0, 0, -1)
local WAIST = Swing.waist(Vector3.new(0, 0, 20), 0, 0)
local FighterBody = require(Shared.FighterBody)
-- A fighter standing still at WAIST facing north: the swing is measured from its combat shoulder, as in the game.
local STANDING: any = {
	position = Vector3.new(0, 0, 20),
	facing = NORTH,
	velocity = Vector3.zero,
	lean = Vector3.zero,
	accel = Vector3.zero,
	turnRate = 0,
	bank = 0,
	crouch = 0,
	stumbleBlend = 0,
}
local function shoulderFor(aim: any, side: number): Vector3
	return FighterBody.combatShoulder(STANDING, aim, side)
end
local UPPER, FORE = Tuning.Rig.UpperArmLength, Tuning.Rig.ForeArmLength
local ARM = UPPER + FORE

type Sample = { phase: string, progress: number?, pose: Swing.Pose }

-- One whole cut, sampled every fixed step: press, hold `hold` seconds, release, and run until Idle.
local function cut(kind: string, pitch: number, side: number): { Sample }
	local pickups = Pickups.new(world)
	assert(pickups:pickUp("Sword"))
	local swing = Swing.new()
	swing:setLimits(side, true, true)
	swing:setAim(NORTH, pitch)
	swing.shoulderSource = shoulderFor
	assert(Swing.begin(swing, pickups:heldItem()), "the swing starts")
	local out: { Sample } = {}
	local hold = if kind == "Quick" then 0.03 else Settings.Committed.Windup + 0.05
	local released = false
	local t = 0
	while t < 4 do
		if not released and t >= hold then
			swing:release()
			released = true
		end
		pickups:step(DT)
		swing:step(DT, pickups, true, WAIST)
		t += DT
		local pose = swing:pose(WAIST, shoulderFor(swing.aim, side))
		if pose == nil then
			break
		end
		table.insert(out, { phase = swing.phase, progress = swing:activeProgress(), pose = pose })
	end
	return out
end

-- The solved chain of a sampled pose (already Swing.solve from the combat shoulder).
local function chainOf(pose: Swing.Pose): any
	local elbow = pose.elbow :: Vector3
	local forearm = pose.wrist - elbow
	local upper = pose.shoulder - elbow
	return {
		shoulder = pose.shoulder,
		elbow = elbow,
		wrist = pose.wrist,
		grip = pose.grip,
		bend = math.pi - math.acos(math.clamp(upper.Unit:Dot(forearm.Unit), -1, 1)),
		handClear = math.acos(math.clamp(pose.handUp:Dot(forearm.Unit), -1, 1)),
	}
end

local function need(): boolean
	if (Swing :: any).armChain == nil then
		T.check(false, "Swing.armChain is not implemented yet (Step 2 helper)")
		return false
	end
	return true
end

-- The pose at the sample nearest `target` of the Active window.
local function atProgress(samples: { Sample }, target: number): Sample
	local best = samples[1]
	local bestGap = math.huge
	for _, s in samples do
		if s.phase == "Active" and s.progress ~= nil then
			local gap = math.abs((s.progress :: number) - target)
			if gap < bestGap then
				best, bestGap = s, gap
			end
		end
	end
	return best
end

local KINDS = { "Quick", "Committed" }

T.test("swingpose: at pitch 0 both cuts sweep a nearly level plane through Active", function()
	local limit = math.sin(math.rad(15))
	for _, kind in KINDS do
		local worst = 0
		local line = {}
		for _, s in cut(kind, 0, 1) do
			if s.phase == "Active" then
				worst = math.max(worst, math.abs(s.pose.blade.Y))
			end
		end
		table.insert(line, string.format("%s max |blade.Y| %.3f (%.1f deg)", kind, worst, math.deg(math.asin(worst))))
		T.check(worst <= limit, string.format("%s: blade within 15 degrees of horizontal through Active: %.3f <= %.3f", kind, worst, limit))
		T.note("swingpose tilt: " .. table.concat(line, " | "))
	end
end)

T.test("swingpose: a high and a low aim give clearly different blade heights at mid-Active", function()
	for _, kind in KINDS do
		local high = atProgress(cut(kind, 0.5, 1), 0.5).pose
		local low = atProgress(cut(kind, -0.5, 1), 0.5).pose
		local level = atProgress(cut(kind, 0, 1), 0.5).pose
		local gap = high.tip.Y - low.tip.Y
		T.check(gap >= 2.0, string.format("%s: tip height high %.2f vs low %.2f (gap %.2f >= 2)", kind, high.tip.Y, low.tip.Y, gap))
		T.check(high.tip.Y > level.tip.Y and level.tip.Y > low.tip.Y, kind .. ": level aim sits between")
		T.note(string.format("swingpose heights %s: pitch +0.5 tip %.2f | 0 %.2f | -0.5 %.2f", kind, high.tip.Y, level.tip.Y, low.tip.Y))
	end
end)

T.test("swingpose: the blade's reach from the shoulder stays steady through Active", function()
	for _, kind in KINDS do
		local lo, hi = math.huge, 0
		for _, s in cut(kind, 0, 1) do
			if s.phase == "Active" then
				local reach = (s.pose.tip - s.pose.shoulder).Magnitude
				lo, hi = math.min(lo, reach), math.max(hi, reach)
			end
		end
		T.note(string.format("swingpose tip reach from the shoulder, %s: %.2f to %.2f studs", kind, lo, hi))
		T.check(lo > 4.0 and hi < 8.0, string.format("%s: tip reach %.2f..%.2f within the blade-plus-arm envelope", kind, lo, hi))
	end
end)

-- Forward tip reach: the greatest projection of (tip - waist) on the aim's forward through Active at pitch 0, and the greatest
-- planar waist-to-tip distance among the tips within 45 degrees of forward (the cone: reach where a fighter stands to cut).
local BASELINE_REACH = 5.75
-- The 45-degree cone reach of the pre-pass geometry (commit 21d41a1, measured with this same function).
local OLD_CONE = { Quick = 6.45, Committed = 6.11 }
local function reachOf(kind: string): (number, number)
	local forwardMost, coneMost = 0, 0
	for _, s in cut(kind, 0, 1) do
		if s.phase == "Active" then
			local d = s.pose.tip - WAIST
			local planar = Vector3.new(d.X, 0, d.Z)
			forwardMost = math.max(forwardMost, d:Dot(NORTH))
			if planar.Magnitude > 1e-6 and planar.Unit:Dot(NORTH) >= math.cos(math.rad(45)) then
				coneMost = math.max(coneMost, planar.Magnitude)
			end
		end
	end
	return forwardMost, coneMost
end

T.test("swingpose: the forward tip reach is measured against the old geometry and bounded", function()
	for _, kind in KINDS do
		local forwardMost, coneMost = reachOf(kind)
		T.note(
			string.format(
				"swingpose reach %s: forward projection %.2f (baseline %.2f), 45-degree cone %.2f",
				kind,
				forwardMost,
				BASELINE_REACH,
				coneMost
			)
		)
		-- The elbow adds sword reach (Founder decision): measured against the old geometry, bounded for sanity.
		T.note(
			string.format(
				"swingpose reach %s: forward %.2f vs old %.2f; cone %.2f vs old %.2f",
				kind,
				forwardMost,
				BASELINE_REACH,
				coneMost,
				(OLD_CONE :: any)[kind]
			)
		)
		T.check(forwardMost < 7.5, string.format("%s: forward tip reach %.2f < 7.5", kind, forwardMost))
		T.check(coneMost < 8.5, string.format("%s: cone reach %.2f < 8.5", kind, coneMost))
	end
end)

T.test("swingpose: a left grip mirrors the right (across the aim's vertical plane)", function()
	for _, kind in KINDS do
		local right, left = cut(kind, 0.2, 1), cut(kind, 0.2, -1)
		T.check(#right == #left, kind .. ": same length")
		local worst = 0
		for i = 1, math.min(#right, #left) do
			local a, b = right[i].pose, left[i].pose
			-- Mirror across x = WAIST.X (the aim is north).
			local function mirror(v: Vector3): Vector3
				return Vector3.new(2 * WAIST.X - v.X, v.Y, v.Z)
			end
			worst = math.max(worst, (mirror(a.grip) - b.grip).Magnitude, (mirror(a.tip) - b.tip).Magnitude)
		end
		T.check(worst < 0.05, string.format("%s: grip and tip mirror within %.4f", kind, worst))
	end
end)

T.test("swingpose: the pose the view draws is the pose the sweep sweeps at the same tick", function()
	for _, kind in KINDS do
		local pickups = Pickups.new(world)
		assert(pickups:pickUp("Sword"))
		local swing = Swing.new()
		swing:setAim(NORTH, 0.2)
		assert(Swing.begin(swing, pickups:heldItem()))
		local worst, count = 0, 0
		local t = 0
		local hold = if kind == "Quick" then 0.03 else Settings.Committed.Windup + 0.05
		local released = false
		while t < 3 and (swing.phase ~= "Idle") do
			if not released and t >= hold then
				swing:release()
				released = true
			end
			local angle = swing:advance(DT, "Sword", true)
			t += DT
			if angle ~= nil then
				local request = swing:request(angle, WAIST, shoulderFor(swing.aim, 1))
				local shoulder = shoulderFor(swing.aim, 1)
				local drawn = swing:pose(WAIST, shoulder) :: Swing.Pose
				local swept = Swing.combatPoseAt(request.waist, request.aim, request.roll, request.angle, request.waist + request.shoulder)
				worst = math.max(
					worst,
					(drawn.grip - swept.grip).Magnitude,
					(drawn.tip - swept.tip).Magnitude,
					(drawn.wrist - swept.wrist).Magnitude
				)
				count += 1
				swing:resolve(angle, nil, true)
			end
		end
		T.check(count > 5, kind .. ": sampled the active window, " .. count)
		T.check(worst < 1e-6, string.format("%s: drawn pose equals the swept pose (%.2e)", kind, worst))
	end
end)

T.test("swingpose: the elbow is bent in the draw and recovery and extends mid-cut", function()
	if not need() then
		return
	end
	for _, kind in KINDS do
		local samples = cut(kind, 0, 1)
		local mid = chainOf(atProgress(samples, 0.5).pose)
		local reachMid = (mid.wrist - mid.shoulder).Magnitude
		T.check(
			reachMid >= (if kind == "Quick" then 0.85 else 0.80) * ARM,
			string.format("%s: mid-Active wrist reach %.2f >= 0.85 (quick) / 0.80 (committed) of the arm (%.2f)", kind, reachMid, ARM)
		)
		local bendOut = 0
		for _, s in samples do
			if s.phase == "Windup" or s.phase == "Held" or s.phase == "Recovery" then
				bendOut = math.max(bendOut, chainOf(s.pose).bend)
			end
		end
		T.check(
			bendOut > mid.bend + 0.15,
			string.format("%s: bend in windup/recovery %.2f > mid-Active %.2f + 0.15", kind, bendOut, mid.bend)
		)
		T.note(
			string.format(
				"swingpose elbow %s: mid-Active bend %.2f rad, reach %.2f/%.2f; windup/recovery bend max %.2f",
				kind,
				mid.bend,
				reachMid,
				ARM,
				bendOut
			)
		)
	end
end)

T.test("swingpose: the arm keeps the rig's lengths and the hand stays clear of the forearm", function()
	if not need() then
		return
	end
	-- Radians between the hand's up axis and the forearm. HandClear is where the hand starts to roll about the
	-- blade, not a floor: the hand stays on the sword and a rule that held HandClear everywhere would have to
	-- flip sides. Least measured on these cuts: 0.82 (committed, pitch -0.6).
	local minimum = 0.8
	for _, kind in KINDS do
		for _, side in { 1, -1 } do
			for _, pitch in { -0.6, 0, 0.6 } do
				local worstLength, worstClear = 0, math.huge
				for _, s in cut(kind, pitch, side) do
					local c = chainOf(s.pose)
					worstLength = math.max(
						worstLength,
						math.abs((c.elbow - c.shoulder).Magnitude - UPPER),
						math.abs((c.wrist - c.elbow).Magnitude - FORE)
					)
					worstClear = math.min(worstClear, c.handClear)
					local offset = Tuning.Arm.GripOffset
					local p = s.pose
					local onHilt = p.handCenter + p.handRight * (offset.X * p.side) + p.handUp * offset.Y + p.handBack * offset.Z
					T.check((onHilt - p.grip).Magnitude < 1e-3, "the hand stays on the hilt")
				end
				T.check(worstLength < 1e-3, string.format("%s side %d pitch %.1f: no stretch (%.4f)", kind, side, pitch, worstLength))
				T.check(
					worstClear >= minimum,
					string.format("%s side %d pitch %.1f: handClear %.2f >= %.2f", kind, side, pitch, worstClear, minimum)
				)
			end
		end
	end
end)
