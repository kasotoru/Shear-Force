--!strict
-- Pass 3 Phase 2: the practice target's six regions and the blade sweep. High, low and side cuts, an arm in front
-- of the torso, grazing versus clean, the crate in the way, a cut short of the target, a blade that starts inside,
-- one region per swing, and the same first contact at a coarse and a fine fixed step.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local Pickups = require(Shared.Pickups)
local Swing = require(Shared.Swing)
local Strike = require(Shared.Strike)
local PracticeTarget = require(Shared.PracticeTarget)

local world = World.fromLayout(Tuning.Arena.Boxes)
local DT = 1 / 120

-- An open-floor target (no crate near), facing +Z.
local OPEN = Vector3.new(10, 0, -10)
local openTarget = PracticeTarget.new(OPEN, Vector3.new(0, 0, 1))
local openScene = Strike.scene(world, openTarget)

type Result = { hit: Swing.Hit?, swing: Swing.Swing, hitsDuring: number }

-- One cut from a robot standing at `at` (planar, floor level) aiming along `forward` at `pitch`. A tap is the quick
-- cut, `hold` seconds the committed one. Runs to Idle at `dt`.
local function cut(scene: Strike.Scene, at: Vector3, forward: Vector3, pitch: number, hold: number, dt: number?): Result
	local step = dt or DT
	local pickups = Pickups.new(world)
	assert(pickups:pickUp("Sword"))
	local swing = Swing.new(scene)
	swing:setAim(forward, pitch)
	swing:press(pickups, true, function()
		error("no throw expected")
	end)
	local waist = Swing.waist(at, 0, 0)
	local t, released = 0, false
	for _ = 1, math.ceil(3 / step) do
		if not released and t >= hold - 1e-9 then
			swing:release()
			released = true
		end
		pickups:step(step)
		swing:step(step, pickups, true, waist)
		t += step
		if released and swing.phase == "Idle" then
			break
		end
	end
	T.check(swing.phase == "Idle", "the swing finished")
	return { hit = swing.hit, swing = swing, hitsDuring = swing.hits }
end

local TAP, HOLD = 0.05, 0.5
local SOUTH = Vector3.new(0, 0, -1) -- facing the open target from its front (+Z side)

local function describe(hit: Swing.Hit?): string
	if hit == nil then
		return "no contact"
	end
	return string.format(
		"%s/%s %s (edge %.2f, bite %.2f, %.2f along)",
		tostring(hit.region),
		hit.part,
		hit.result,
		hit.edge,
		hit.bite,
		hit.along
	)
end

T.test("strike: six stable regions; hands with arms, feet with legs; not part of the movement World", function()
	local target = PracticeTarget.default(world)
	local seen: { [string]: { string } } = {}
	for _, box in target.boxes do
		local region = box.region :: string
		seen[region] = seen[region] or {}
		table.insert(seen[region], box.name)
	end
	local count = 0
	for _, region in PracticeTarget.REGIONS do
		T.check(seen[region] ~= nil, "region " .. region .. " has parts")
		count += 1
	end
	T.check(count == 6 and #target.boxes == 15, "6 regions over 15 parts")
	T.check(target.byName.LeftHand.region == "LeftArm" and target.byName.RightHand.region == "RightArm", "hands go with their arms")
	T.check(target.byName.LeftFoot.region == "LeftLeg" and target.byName.RightFoot.region == "RightLeg", "feet go with their legs")
	T.check(#world.boxes == #Tuning.Arena.Boxes, "the World holds only the arena")
	-- Clear of the crate, the spawn lane and the item spawns.
	local crate: Strike.Box? = nil
	for _, box in Strike.worldBoxes(world) do
		if box.name == "Crate" then
			crate = box
		end
	end
	local crateBox = crate :: Strike.Box
	-- Separated along a world axis: the box's extent there plus the crate's is less than the centres' distance.
	local function extent(box: Strike.Box, axis: Vector3): number
		return math.abs(box.right:Dot(axis)) * box.half.X
			+ math.abs(box.up:Dot(axis)) * box.half.Y
			+ math.abs(box.back:Dot(axis)) * box.half.Z
	end
	for _, box in target.boxes do
		local separated = false
		for _, axis in { Vector3.new(1, 0, 0), Vector3.new(0, 1, 0), Vector3.new(0, 0, 1) } do
			local gap = math.abs((box.center - crateBox.center):Dot(axis)) - extent(box, axis) - extent(crateBox, axis)
			separated = separated or gap > 0.05
		end
		T.check(separated, box.name .. " clear of the crate")
	end
	for _, def in Pickups.defs() do
		local spawn = def.SpawnPosition
		T.check(Strike.insideTarget(Strike.scene(world, target), Vector3.new(spawn.X, 0.3, spawn.Z)) == nil, def.id .. " spawn clear")
	end
end)

T.test("strike: high cuts take the head, low cuts a leg, from the front and both sides, in both cuts", function()
	local front = OPEN + Vector3.new(0, 0, 3.5)
	for _, hold in { TAP, HOLD } do
		local high = cut(openScene, front, SOUTH, math.rad(15), hold).hit
		T.check(high ~= nil and high.region == "Head", "high from the front: head, got " .. describe(high))
		-- From 4 studs out: closer in, the long arms (1.4 + 1.3) hang the target's left hand in front of its thigh.
		local low = cut(openScene, OPEN + Vector3.new(0, 0, 4.0), SOUTH, -math.rad(75), hold).hit
		T.check(low ~= nil and (low.region == "LeftLeg" or low.region == "RightLeg"), "low from the front: a leg, got " .. describe(low))
	end
	-- From each side the near side's parts take it: the cut sweeps from the attacker's right.
	for _, side in { -1, 1 } do
		local at = OPEN + Vector3.new(side * 4, 0, 0)
		local facing = Vector3.new(-side, 0, 0)
		local high = cut(openScene, at, facing, math.rad(15), TAP).hit
		T.check(high ~= nil and high.region == "Head", "high from side " .. side .. ": head, got " .. describe(high))
		local level = cut(openScene, at, facing, 0, TAP).hit
		T.check(level ~= nil and level.region == "Torso", "level from side " .. side .. ": torso, got " .. describe(level))
		local low = cut(openScene, OPEN + Vector3.new(side * 3.5, 0, 0), facing, -math.rad(75), TAP).hit
		T.check(
			low ~= nil and (low.region == "LeftLeg" or low.region == "RightLeg"),
			"low from side " .. side .. ": a leg, got " .. describe(low)
		)
		T.note(string.format("side %d: high %s; level %s; low %s", side, describe(high), describe(level), describe(low)))
	end
end)

T.test("strike: an arm in front of the torso takes the contact", function()
	-- Both arms raised forward across the chest (a guard), the cut from the front at chest height.
	local guard = { swing = 1.4, flail = 0.05, elbow = 1.2, wrist = 0 }
	local guarded = PracticeTarget.new(OPEN, Vector3.new(0, 0, 1), { leftArm = guard, rightArm = guard })
	local scene = Strike.scene(world, guarded)
	local at = OPEN + Vector3.new(0, 0, 5.5) -- the blade reaches about a stud farther now: the forearm is met at the blade, not the hilt
	local relaxed = cut(openScene, at, SOUTH, math.rad(10), HOLD).hit
	local shielded = cut(scene, at, SOUTH, math.rad(10), HOLD).hit
	T.check(
		shielded ~= nil and (shielded.region == "LeftArm" or shielded.region == "RightArm"),
		"the guarding arm is hit, got " .. describe(shielded)
	)
	-- The forearm in front is met before the torso behind it.
	local torsoFront = guarded.byName.Torso.center.Z + guarded.byName.Torso.half.Z
	T.check((shielded :: Swing.Hit).point.Z >= torsoFront - 1e-6, "the contact is in front of the torso face")
	T.note("relaxed: " .. describe(relaxed) .. "; guarded: " .. describe(shielded))
end)

T.test("strike: a tip graze glances, a full edge contact cuts clean, deterministically", function()
	-- Back off until the side torso cut only reaches with the tip.
	local at = OPEN + Vector3.new(-4, 0, 0)
	local facing = Vector3.new(1, 0, 0)
	local clean = cut(openScene, at, facing, 0, TAP).hit
	T.check(clean ~= nil and clean.result == "clean", "in range: clean, got " .. describe(clean))
	local grazed: Swing.Hit? = nil
	local graze = 0
	for d = 4.0, 9.0, 0.05 do
		local hit = cut(openScene, OPEN + Vector3.new(-d, 0, 0), facing, 0, TAP).hit
		if hit == nil then
			break
		end
		graze = d
		grazed = hit
	end
	T.check(grazed ~= nil and (grazed :: Swing.Hit).result == "glance", "the farthest contact glances, got " .. describe(grazed))
	T.check((grazed :: Swing.Hit).bite < Tuning.Strike.CleanBite, "a sliver of bite")
	local again = cut(openScene, OPEN + Vector3.new(-graze, 0, 0), facing, 0, TAP).hit
	T.check(
		again ~= nil and grazed ~= nil and again.part == grazed.part and again.result == grazed.result and again.point == grazed.point,
		"the same input gives the same contact"
	)
	-- A blade dragged backward by the body is not edge-on: classify() with a backward edge glances.
	T.check(Strike.classify(-0.2, 1.0, false) == "glance" and Strike.classify(0.9, 1.0, false) == "clean", "edge alignment counts")
	T.note(string.format("clean at 4.0 studs: %s; last contact at %.2f studs: %s", describe(clean), graze, describe(grazed)))
end)

T.test("strike: the crate in the way stops a low cut; a cut over it reaches the target", function()
	local scene = Strike.scene(world, PracticeTarget.default(world))
	local at = Vector3.new(0, 0, 2.7) -- against the crate's near face, the target beyond it
	local low = cut(scene, at, SOUTH, -math.rad(75), TAP)
	T.check(
		low.hit ~= nil and low.hit.part == "Crate" and low.hit.region == nil,
		"the low cut stops on the crate, got " .. describe(low.hit)
	)
	T.check(low.hitsDuring == 1, "one contact")
	T.check(low.swing.recoverFrom > Swing.timing("Quick").EndAngle + 0.1, "the blade stopped at the crate, short of the end angle")
	local over = cut(scene, at, SOUTH, -math.rad(30), TAP)
	T.check(over.hit ~= nil and over.hit.region ~= nil, "a higher cut passes over the crate into the target, got " .. describe(over.hit))
	T.note("crate between, low: " .. describe(low.hit) .. "; over: " .. describe(over.hit))
end)

T.test("strike: a cut short of the target touches nothing", function()
	local miss = cut(openScene, OPEN + Vector3.new(0, 0, 9), SOUTH, 0, TAP)
	T.check(miss.hit == nil and miss.hitsDuring == 0, "no contact")
	T.check(miss.swing.outcome == "no contact", "reported as no contact")
	T.check(#miss.swing.trail > 10, "the tip's path was still traced")
end)

T.test("strike: one region per swing, once, even when the blade starts inside or overlaps repeatedly", function()
	-- Standing beside the torso facing past it: the drawn-back blade already lies across the torso when its active
	-- window starts.
	local at = OPEN + Vector3.new(-2.5, 0, 0)
	local startPose = Swing.poseAt(
		Swing.waist(at, 0, 0),
		{ forward = SOUTH, pitch = -math.rad(10) },
		Tuning.Swing.Quick.Roll,
		Tuning.Swing.Quick.WindupAngle,
		1
	)
	local startsInside = false
	for _, along in Strike.alongs((startPose.tip - startPose.grip).Magnitude) do
		startsInside = startsInside or Strike.insideTarget(openScene, startPose.grip + startPose.blade * along) ~= nil
	end
	T.check(startsInside, "the set-up starts the blade inside the target")
	local result = cut(openScene, at, SOUTH, -math.rad(10), TAP)
	T.check(result.hit ~= nil and result.hitsDuring == 1, "exactly one contact")
	T.check(
		(result.hit :: Swing.Hit).normal == nil and (result.hit :: Swing.Hit).result == "hilt",
		-- A blade that starts inside the box ties to the sample nearest the grip (along 0.55), which is nearer than
		-- Tuning.Strike.HiltReach: crowded by definition (Phase 8). It was a glance before the hilt zone existed.
		"started inside: the contact is at the grip end, a hilt"
	)
	-- Many swings at the same spot: one contact each, the serials counting up.
	local pickups = Pickups.new(world)
	assert(pickups:pickUp("Sword"))
	local swing = Swing.new(openScene)
	local waist = Swing.waist(OPEN + Vector3.new(0, 0, 3.5), 0, 0)
	swing:setAim(SOUTH, math.rad(15))
	local serials = {}
	for _ = 1, 3 do
		swing:press(pickups, true, function()
			error("no throw")
		end)
		swing:release()
		local before = swing.hits
		for _ = 1, 120 do
			pickups:step(DT)
			swing:step(DT, pickups, true, waist)
			if swing.phase == "Idle" then
				break
			end
		end
		T.check(swing.hits == before + 1, "one contact for this swing")
		table.insert(serials, (swing.hit :: Swing.Hit).serial)
	end
	T.check(serials[1] == 1 and serials[2] == 2 and serials[3] == 3, "each swing's contact counted once")
end)

T.test("strike: the first contact does not depend on the step size (wide and fast arcs are swept along the arc)", function()
	local cases = {
		{ at = OPEN + Vector3.new(0, 0, 3.5), facing = SOUTH, pitch = math.rad(15) },
		{ at = OPEN + Vector3.new(0, 0, 3.0), facing = SOUTH, pitch = -math.rad(65) },
		{ at = OPEN + Vector3.new(-4, 0, 0), facing = Vector3.new(1, 0, 0), pitch = 0 },
		{ at = OPEN + Vector3.new(4, 0, 0), facing = Vector3.new(-1, 0, 0), pitch = -math.rad(30) },
		{ at = OPEN + Vector3.new(2.5, 0, 2.5), facing = Vector3.new(-1, 0, -1).Unit, pitch = 0 },
	}
	for index, case in cases do
		for _, hold in { TAP, HOLD } do
			local fine = cut(openScene, case.at, case.facing, case.pitch, hold, 1 / 240).hit
			local coarse = cut(openScene, case.at, case.facing, case.pitch, hold, 1 / 30).hit
			T.check(fine ~= nil and coarse ~= nil, "case " .. index .. ": both hit")
			local a, b = fine :: Swing.Hit, coarse :: Swing.Hit
			T.check(a.part == b.part, string.format("case %d: same part (%s vs %s)", index, a.part, b.part))
			T.check(
				(a.point - b.point).Magnitude < 0.25,
				string.format("case %d: same contact point (%.3f apart)", index, (a.point - b.point).Magnitude)
			)
		end
	end
	-- A thin post on the tip's arc, between two of a coarse tick's poses: the chord would cut inside it, the arc hits.
	local post = PracticeTarget.box("Post", nil, Vector3.zero, Vector3.new(1, 0, 0), Vector3.new(0, 1, 0), Vector3.new(0.05, 3, 0.05))
	local aim = { forward = SOUTH, pitch = 0 }
	local waist = Swing.waist(Vector3.new(0, 0, 20), 0, 0)
	local arcPose = Swing.poseAt(waist, aim, Tuning.Swing.Quick.Roll, 0, 1)
	post.center = Vector3.new(arcPose.tip.X, arcPose.tip.Y, arcPose.tip.Z)
	local scene: Strike.Scene = { boxes = { post }, removed = {} }
	local poses = {}
	for _, angle in { math.rad(20), math.rad(10), 0, math.rad(-10), math.rad(-20) } do
		table.insert(poses, Swing.poseAt(waist, aim, Tuning.Swing.Quick.Roll, angle, 1))
	end
	T.check(Strike.firstContact(scene, poses) ~= nil, "the post on the arc is hit")
	T.check(Strike.firstContact(scene, { poses[1], poses[5] }) == nil, "a single 40 degree chord passes inside it")
end)

T.test("strike: the crosshair's hit on the target sets the aim height", function()
	local waist = Swing.waist(OPEN + Vector3.new(0, 0, 3.5), 0, 0)
	local eye = waist + Vector3.new(0, 3.2, 0)
	local function pitchAt(point: Vector3): number
		local direction = (point - eye).Unit
		local distance = Strike.raycast(openScene, eye, direction, 60)
		T.check(distance ~= nil, "the ray meets the target")
		return Swing.aimPitch(waist, SOUTH, eye, direction, distance)
	end
	local head = pitchAt(openTarget.byName.Head.center)
	local torso = pitchAt(openTarget.byName.Torso.center)
	local shin = pitchAt(openTarget.byName.LeftShin.center)
	T.check(head > torso and torso > shin, "head > torso > shin")
	-- The cut passes through the aimed point on the target (not at a fixed distance beyond it): the blade's line
	-- straight ahead (angle 0) is at the aimed point's height where it reaches it.
	local direction = (openTarget.byName.Torso.center - eye).Unit
	local distance = Strike.raycast(openScene, eye, direction, 60) :: number
	local aimed = eye + direction * distance
	local pose = Swing.poseAt(waist, { forward = SOUTH, pitch = torso }, 0, 0, 1)
	local ahead = (aimed - pose.center):Dot(SOUTH)
	local heightThere = pose.center.Y + pose.blade.Y * ahead / pose.blade:Dot(SOUTH)
	T.near(heightThere, aimed.Y, 0.25, "the cut's height at the aimed point")
	T.note(string.format("aim pitch at head %.0f, torso %.0f, shin %.0f deg", math.deg(head), math.deg(torso), math.deg(shin)))
end)

T.test("strike: the practice robot stands on the arena wherever the arena sits (a raised arena in the place)", function()
	local lift = Vector3.new(0, 14.4, 0) -- the saved place's arena: floor top at Y = 14.4
	local raised = {}
	for _, entry in Tuning.Arena.Boxes do
		table.insert(raised, { name = entry.name, kind = entry.kind, center = entry.center + lift, size = entry.size })
	end
	local raisedWorld = World.fromLayout(raised)
	local target = PracticeTarget.default(raisedWorld)
	local lowest = math.huge
	for _, box in target.boxes do
		lowest = math.min(lowest, box.center.Y - box.half.Y)
	end
	T.near(target.position.Y, 14.4, 1e-6, "feet on the raised floor")
	T.check(lowest >= 14.4 - 1e-3, string.format("nothing below the floor (lowest %.3f)", lowest))
	-- And a cut there behaves the same as at ground level.
	local scene = Strike.scene(raisedWorld, target)
	local at = target.position + Vector3.new(4, 0, 0)
	local hit = cut(scene, at, Vector3.new(-1, 0, 0), 0, TAP).hit
	T.check(hit ~= nil and hit.region == "Torso", "a side cut on the raised arena hits the torso, got " .. describe(hit))
end)
