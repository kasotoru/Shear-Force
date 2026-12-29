--!strict
-- Duel review, Phase 1: the combat sword has no jumps across torso yaw or wrist roll. Every pose here is the combat
-- geometry (Swing.combatPoseAt from FighterBody.combatShoulder): what the sweep sweeps, the view draws and the hit
-- boxes are posed on. Offline only.
--
-- The two repros, measured before the fix:
--   * relative aim yaw pi - 0.001 against -pi + 0.001 (level aim, committed, blade angle 0.40): tip and grip jumped
--     1.18 studs (the combat waist flipped from one yaw limit to the other);
--   * aim pitch -0.90, blade angle -0.726, poses 0.002 rad apart: the hand turned 160 degrees and the grip moved 1.33
--     studs (the hand rolled about its back axis to whichever side was nearer, where both sides were equally near).
--
-- Tolerances per 0.002 rad step: grip, tip and elbow STEP studs, hand frame TURN degrees. Away from the jumps the grip
-- moves at most about 0.02 studs a step, so these are about twice the smooth motion and a twentieth of the jumps. In a
-- few places the elbow and hand are continuous but steep (wrist almost on the shoulder, or near the elbow pole's
-- undefined direction); the wide scans bisect every pair over tolerance and require what is left in a millionth of a
-- radian to be within it, which a jump is not.
--
-- The hand is kept Tuning.Swing.HandClear off the forearm only where that can be done continuously (Swing.armChain): a
-- roll about the blade that leaves clear hands alone and is continuous must pass through the folded hand. So clearance
-- is reported, and bounded as a share of real frames, not as a minimum.

local Tuning = require(Shared.Tuning)
local FighterBody = require(Shared.FighterBody)
local Posture = require(Shared.Posture)
local Swing = require(Shared.Swing)

local Settings = Tuning.Swing
local ARM = Tuning.Rig.UpperArmLength + Tuning.Rig.ForeArmLength
local POSITION = Vector3.new(0, 0, 20)
local STEP, TURN = 0.05, 5
local REPRO_CLEAR = 0.98 -- radians: the smallest clearance over the two repros
local UNDER_SHARE = 0.14 -- real swing frames with the hand within HandClear of the forearm
local REPRO_ANGLE_REAR, REPRO_PITCH_LOW, REPRO_ANGLE_LOW = 0.4, -0.9, -0.726

local function direction(yaw: number): Vector3
	return Vector3.new(-math.sin(yaw), 0, -math.cos(yaw))
end

type Body = { name: string, state: any, yaw: number }

local function body(name: string, facingYaw: number, turnRate: number, bank: number, velocity: number): Body
	local facing = direction(facingYaw)
	return {
		name = name,
		yaw = facingYaw,
		state = {
			position = POSITION,
			facing = facing,
			velocity = facing * velocity,
			lean = Vector3.zero,
			accel = Vector3.zero,
			turnRate = turnRate,
			bank = bank,
			crouch = 0,
			stumbleBlend = 0,
		},
	}
end

local STANDING = body("standing", 0, 0, 0, 0)
local BODIES: { Body } = { STANDING, body("turning left", 1.1, 8, 0.2, 14), body("turning right", -2.4, -8, -0.2, 14) }
local KINDS = { { name = "quick", roll = Settings.Quick.Roll }, { name = "committed", roll = Settings.Committed.Roll } }

-- `relative` is the aim yaw off the body's facing.
local function pose(b: Body, relative: number, pitch: number, side: number, roll: number, angle: number): any
	local aim = { forward = direction(b.yaw + relative), pitch = pitch, side = side }
	local waist = Swing.waist(b.state.position, b.state.crouch, b.state.stumbleBlend)
	return Swing.combatPoseAt(waist, aim, roll, angle, FighterBody.combatShoulder(b.state, aim, side))
end

local function turned(a: any, b: any): number
	local trace = a.handRight:Dot(b.handRight) + a.handUp:Dot(b.handUp) + a.handBack:Dot(b.handBack)
	return math.deg(math.acos(math.clamp((trace - 1) / 2, -1, 1)))
end

type Worst = {
	residual: boolean,
	elbow: number,
	grip: number,
	tip: number,
	turn: number,
	clear: number,
	reach: number,
	pairs: number,
	at: string,
}

local function newWorst(): Worst
	return { residual = false, elbow = 0, grip = 0, tip = 0, turn = 0, clear = math.huge, reach = 0, pairs = 0, at = "" }
end

local function compare(w: Worst, a: any, b: any, label: string)
	local grip = (a.grip - b.grip).Magnitude
	if grip > w.grip then
		w.grip, w.at = grip, label
	end
	w.tip = math.max(w.tip, (a.tip - b.tip).Magnitude)
	w.turn = math.max(w.turn, turned(a, b))
	for _, p in { a, b } do
		local off = math.deg(math.acos(math.clamp(p.handBack:Dot(-p.blade), -1, 1)))
		T.check(off <= math.deg(Settings.MaxCock) + 1, "hand off the blade " .. off .. " at " .. label)
	end
	w.elbow = math.max(w.elbow, (a.elbow - b.elbow).Magnitude)
	for _, p in { a, b } do
		local forearm = (p.wrist - p.elbow).Unit
		w.clear = math.min(w.clear, math.acos(math.clamp(p.handUp:Dot(forearm), -1, 1)))
		w.reach = math.max(w.reach, (p.wrist - p.shoulder).Magnitude / ARM)
	end
	w.pairs += 1
end

-- Bisect between two parameters of a pose toward the larger movement: a continuous pose ends within tolerance.
local function settles(at: (number) -> any, from: number, to: number): boolean
	local a, b = at(from), at(to)
	while to - from > 1e-6 do
		local middle = (from + to) / 2
		local m = at(middle)
		local function moved(p: any, q: any): number
			return math.max((p.grip - q.grip).Magnitude, (p.elbow - q.elbow).Magnitude) / STEP + turned(p, q) / TURN
		end
		if moved(a, m) >= moved(m, b) then
			to, b = middle, m
		else
			from, a = middle, m
		end
	end
	return (a.grip - b.grip).Magnitude <= STEP and (a.elbow - b.elbow).Magnitude <= STEP and turned(a, b) <= TURN
end

-- A scan of `at` over [from, to] in `count` steps: grip and tip within STEP at every step, elbow and hand continuous.
local function scan(w: Worst, at: (number) -> any, from: number, to: number, count: number, label: string)
	local previous: any, last = nil, from
	for i = 0, count do
		local x = from + (to - from) * i / count
		local p = at(x)
		if previous then
			compare(w, previous, p, string.format("%s at %.3f", label, x))
			if (p.elbow - previous.elbow).Magnitude > STEP or turned(previous, p) > TURN then
				if not settles(at, last, x) then
					w.residual = true
					T.check(false, string.format("jump: %s at %.6f", label, x))
				end
			end
		end
		previous, last = p, x
	end
end

local function verify(name: string, w: Worst, wide: boolean?)
	T.note(
		string.format(
			"bladecontinuity %s: elbow %.4f, grip %.4f tip %.4f studs, hand %.2f deg, clearance %.4f rad, reach %.4f (%d pairs, grip worst at %s)",
			name,
			w.elbow,
			w.grip,
			w.tip,
			w.turn,
			w.clear,
			w.reach,
			w.pairs,
			w.at
		)
	)
	T.check(w.grip <= STEP and w.tip <= STEP, string.format("%s: grip %.4f tip %.4f at %s", name, w.grip, w.tip, w.at))
	if not wide then
		T.check(w.turn <= TURN, string.format("%s: hand turned %.2f deg", name, w.turn))
		T.check(w.elbow <= STEP, string.format("%s: elbow moved %.4f", name, w.elbow))
	end
	T.check(w.reach <= Settings.MaxArmReach + 1e-3, string.format("%s: wrist reach %.4f", name, w.reach))
end

T.test("bladecontinuity: repro, the sword does not jump as the aim crosses straight behind", function()
	for _, b in BODIES do
		local w = newWorst()
		for _, side in { -1, 1 } do
			for _, kind in KINDS do
				for _, pitch in { 0, -0.9, 0.5 } do
					local a = pose(b, math.pi - 0.001, pitch, side, kind.roll, REPRO_ANGLE_REAR)
					local c = pose(b, -math.pi + 0.001, pitch, side, kind.roll, REPRO_ANGLE_REAR)
					compare(w, a, c, string.format("%s side %d pitch %.1f", kind.name, side, pitch))
				end
			end
		end
		verify("rear repro, " .. b.name, w)
		T.check(w.clear >= REPRO_CLEAR, "hand clearance " .. w.clear)
	end
end)

T.test("bladecontinuity: repro, the hand does not flip through the low cut", function()
	for _, b in BODIES do
		local w = newWorst()
		for _, side in { -1, 1 } do
			for _, kind in KINDS do
				for i = -100, 99 do
					local a, c = i * 0.002, (i + 1) * 0.002
					local label = string.format("%s side %d step %d", kind.name, side, i)
					compare(
						w,
						pose(b, 0, REPRO_PITCH_LOW, side, kind.roll, REPRO_ANGLE_LOW + a),
						pose(b, 0, REPRO_PITCH_LOW, side, kind.roll, REPRO_ANGLE_LOW + c),
						"angle " .. label
					)
					compare(
						w,
						pose(b, 0, REPRO_PITCH_LOW + a, side, kind.roll, REPRO_ANGLE_LOW),
						pose(b, 0, REPRO_PITCH_LOW + c, side, kind.roll, REPRO_ANGLE_LOW),
						"pitch " .. label
					)
				end
			end
		end
		verify("low-cut repro, " .. b.name, w)
		T.check(w.clear >= REPRO_CLEAR, "hand clearance " .. w.clear)
	end
end)

-- Every pitch of the aim and every angle of both cuts, facing near the aim. Each hand with one kind (the other hand is
-- its mirror image).
T.test("bladecontinuity: the active cut is continuous over pitch and blade angle", function()
	local w = newWorst()
	local from, to = Settings.Committed.EndAngle, Settings.Committed.WindupAngle
	local count = math.ceil((to - from) / 0.004)
	for index, kind in KINDS do
		local side = if index == 1 then -1 else 1
		for _, relative in { -1.3, -0.6, 0, 0.6, 1.3, 2.8 } do
			for degrees = -75, 35, 10 do
				scan(w, function(angle: number)
					return pose(STANDING, relative, math.rad(degrees), side, kind.roll, angle)
				end, from, to, count, string.format("%s yaw %.1f pitch %d angle", kind.name, relative, degrees))
			end
		end
	end
	verify("angle scan (0.004 rad steps)", w, true)
end)

T.test("bladecontinuity: the sword is continuous all the way round the aim yaw, standing and turning", function()
	for _, b in BODIES do
		local w = newWorst()
		for index, kind in KINDS do
			local side = if index == 1 then -1 else 1
			for _, sample in { { pitch = 0, angle = REPRO_ANGLE_REAR }, { pitch = REPRO_PITCH_LOW, angle = REPRO_ANGLE_LOW } } do
				scan(w, function(relative: number)
					return pose(b, relative, sample.pitch, side, kind.roll, sample.angle)
				end, -math.pi, math.pi, math.ceil(2 * math.pi / 0.004), string.format("%s pitch %.1f yaw", kind.name, sample.pitch))
			end
		end
		verify("yaw scan (0.004 rad steps), " .. b.name, w, true)
	end
end)

T.test("bladecontinuity: the combat waist is Posture.goal's to 2 rad off the facing and square straight behind", function()
	for _, relative in { -2, -1.3, -0.4, 0, 0.4, 1.3, 2 } do
		local got = FighterBody.combatPosture(STANDING.state, direction(relative), 0.2)
		local want = Posture.goal(relative, 0.2, 0)
		T.near(got.waistYaw, want.waistYaw, 1e-9, "waist yaw at " .. relative)
	end
	for _, relative in { -math.pi, math.pi } do
		T.near(FighterBody.combatPosture(STANDING.state, direction(relative), 0).waistYaw, 0, 1e-9, "square behind")
	end
end)

T.test("bladecontinuity: the holding hand's hit box is on the swept hand in both repro poses", function()
	local Controller = require(Shared.Controller)
	local World = require(Shared.World)
	local world = World.fromLayout(Tuning.Arena.Boxes)
	local state: any = Controller.new(world, POSITION, direction(0)):getState()
	state.turnRate, state.bank = 8, 0.2
	local b: Body = { name = "controller", state = state, yaw = 0 }
	for _, side in { -1, 1 } do
		for _, kind in KINDS do
			for _, sample in
				{
					{ relative = math.pi - 0.001, pitch = 0, angle = REPRO_ANGLE_REAR },
					{ relative = 0, pitch = REPRO_PITCH_LOW, angle = REPRO_ANGLE_LOW },
				}
			do
				local p = pose(b, sample.relative, sample.pitch, side, kind.roll, sample.angle)
				local name = if side < 0 then "LeftHand" else "RightHand"
				local found = false
				for _, box in FighterBody.boxes(state, { swing = p }) do
					if box.name == name then
						found = true
						T.check((box.center - p.handCenter).Magnitude <= 0.01, name .. " box off the swept hand")
					end
				end
				T.check(found, name .. " box")
				local offset = Tuning.Arm.GripOffset
				local onHilt = p.handCenter + p.handRight * (offset.X * side) + p.handUp * offset.Y + p.handBack * offset.Z
				T.check((onHilt - p.grip).Magnitude <= 1e-4, "grip in the hand")
			end
		end
	end
end)

-- How far the holding elbow joint goes inside the torso box: a coarse sample of both cuts, both hands, every pitch.
-- Before this pass: BASE_SHARE of the poses more than 0.1 studs inside, none deeper than BASE_DEPTH.
local BASE_SHARE, BASE_DEPTH = 0.0021, 0.145

T.test("bladecontinuity: the holding elbow stays out of the torso as much as before", function()
	local Controller = require(Shared.Controller)
	local World = require(Shared.World)
	local world = World.fromLayout(Tuning.Arena.Boxes)
	local state: any = Controller.new(world, POSITION, direction(0)):getState()
	local b: Body = { name = "controller", state = state, yaw = 0 }
	local samples, inside, deepest = 0, 0, 0
	for _, side in { -1, 1 } do
		for _, kind in KINDS do
			for pitch = -75, 35, 5 do
				for angle = -65, 140, 5 do
					local p = pose(b, 0, math.rad(pitch), side, kind.roll, math.rad(angle))
					for _, box in FighterBody.boxes(state, { swing = p }) do
						if box.name == "Torso" then
							local d = p.elbow - box.center
							local depth = math.min(
								box.half.X - math.abs(d:Dot(box.right)),
								box.half.Y - math.abs(d:Dot(box.up)),
								box.half.Z - math.abs(d:Dot(box.right:Cross(box.up)))
							)
							samples += 1
							if depth > 0.1 then
								inside += 1
							end
							deepest = math.max(deepest, depth)
						end
					end
				end
			end
		end
	end
	T.note(
		string.format(
			"bladecontinuity torso: %.2f%% of %d elbows over 0.1 studs inside, deepest %.3f",
			100 * inside / samples,
			samples,
			deepest
		)
	)
	T.check(samples > 0 and inside / samples <= BASE_SHARE, string.format("%d of %d elbows inside the torso", inside, samples))
	T.check(deepest <= BASE_DEPTH, string.format("elbow %.3f inside the torso", deepest))
end)

-- How far the drawn hand's back axis is from straight back along the blade: the wrist cock and nothing else.
local function offBlade(p: any): number
	return math.deg(math.acos(math.clamp(p.handBack:Dot(-p.blade), -1, 1)))
end

-- Real swings, stepped at 120 Hz through draw, hold, active window and recovery, posed as the view draws them.
T.test("bladecontinuity: real swings keep the hand on the hilt, frame by frame", function()
	local Pickups = require(Shared.Pickups)
	local World = require(Shared.World)
	local world = World.fromLayout(Tuning.Arena.Boxes)
	local worst = { tip = 0, grip = 0, elbow = 0, turn = 0, off = 0, clear = math.huge, reach = 0, frames = 0 }
	local turningTurn = 0
	local under = 0
	for _, b in { BODIES[1], BODIES[2] } do
		for _, kind in { "Quick", "Committed" } do
			for _, side in { -1, 1 } do
				for _, degrees in { -75, -55, -35, -20, 0, 20, 35 } do
					for _, relative in { -2.8, -1.3, -0.6, 0, 0.6, 1.3, 2.8 } do
						local pickups = Pickups.new(world)
						assert(pickups:pickUp("Sword"))
						local swing = Swing.new()
						swing:setLimits(side, true, true)
						swing:setAim(direction(b.yaw + relative), math.rad(degrees))
						assert(Swing.begin(swing, pickups:heldItem()))
						local waist = Swing.waist(b.state.position, b.state.crouch, b.state.stumbleBlend)
						local release = if kind == "Quick" then 2 else 60
						local previous: any = nil
						for frame = 1, 400 do
							if frame == release then
								swing:release()
							end
							swing:step(1 / 120, pickups, true, nil)
							local p: any = swing:pose(waist, FighterBody.combatShoulder(b.state, swing.aim, side))
							if p == nil then
								break
							end
							worst.frames += 1
							worst.off = math.max(worst.off, offBlade(p))
							local forearm = (p.wrist - p.elbow).Unit
							worst.clear = math.min(worst.clear, math.acos(math.clamp(p.handUp:Dot(forearm), -1, 1)))
							worst.reach = math.max(worst.reach, (p.wrist - p.shoulder).Magnitude / ARM)
							if math.acos(math.clamp(p.handUp:Dot(forearm), -1, 1)) < Settings.HandClear - 1e-3 then
								under += 1
							end
							if previous then
								worst.tip = math.max(worst.tip, (p.tip - previous.tip).Magnitude)
								worst.grip = math.max(worst.grip, (p.grip - previous.grip).Magnitude)
								worst.elbow = math.max(worst.elbow, (p.elbow - previous.elbow).Magnitude)
								local turn = turned(previous, p)
								if b.name == "standing" then
									worst.turn = math.max(worst.turn, turn)
								else
									turningTurn = math.max(turningTurn, turn)
								end
							end
							previous = p
						end
					end
				end
			end
		end
	end
	T.note(
		string.format(
			"bladecontinuity real frames (%d): per frame tip %.3f grip %.3f elbow %.3f studs, hand %.1f deg standing, %.1f turning; hand off blade %.1f deg, clearance %.4f rad, reach %.4f",
			worst.frames,
			worst.tip,
			worst.grip,
			worst.elbow,
			worst.turn,
			turningTurn,
			worst.off,
			worst.clear,
			worst.reach
		)
	)
	T.check(worst.frames > 1000, "swings ran")
	T.check(worst.off <= math.deg(Settings.MaxCock) + 1, string.format("hand %.1f deg off the blade", worst.off))
	T.note(string.format("bladecontinuity real frames within HandClear: %.1f%%", 100 * under / worst.frames))
	T.check(under / worst.frames <= UNDER_SHARE, string.format("%d of %d frames within HandClear", under, worst.frames))
	T.check(worst.reach <= Settings.MaxArmReach + 1e-3, string.format("wrist reach %.4f", worst.reach))
	-- Per frame at 120 Hz, the sword moving included.
	T.check(worst.tip <= 1.6 and worst.elbow <= 2.05, string.format("tip %.3f elbow %.3f in a frame", worst.tip, worst.elbow))
	T.check(worst.turn <= 75 and turningTurn <= 95, string.format("hand %.1f / %.1f deg in a frame", worst.turn, turningTurn))
end)
