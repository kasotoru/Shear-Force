--!strict
-- Pass 3 Phase 3: component damage and break rules (Damage.luau). Threshold boundaries for every region and cut,
-- independent left and right damage, a break applied once, head or torso loss ending the fight, first-contact
-- shielding with real swings (and a broken guard arm leaving the blade test), and reset.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local Pickups = require(Shared.Pickups)
local Swing = require(Shared.Swing)
local Strike = require(Shared.Strike)
local PracticeTarget = require(Shared.PracticeTarget)
local Damage = require(Shared.Damage)

local world = World.fromLayout(Tuning.Arena.Boxes)
local DT = 1 / 120
local OPEN = Vector3.new(10, 0, -10)
local SOUTH = Vector3.new(0, 0, -1)
local TAP, HOLD = 0.05, 0.5

-- One real cut (as in strike.spec): a robot at `at` aiming along `forward` at `pitch`, held `hold` seconds.
local function cut(scene: Strike.Scene, at: Vector3, forward: Vector3, pitch: number, hold: number): Swing.Hit?
	local pickups = Pickups.new(world)
	assert(pickups:pickUp("Sword"))
	local swing = Swing.new(scene)
	swing:setAim(forward, pitch)
	swing:press(pickups, true, function()
		error("no throw expected")
	end)
	local waist = Swing.waist(at, 0, 0)
	local t, released = 0, false
	for _ = 1, math.ceil(3 / DT) do
		if not released and t >= hold - 1e-9 then
			swing:release()
			released = true
		end
		pickups:step(DT)
		swing:step(DT, pickups, true, waist)
		t += DT
		if released and swing.phase == "Idle" then
			break
		end
	end
	return swing.hit
end

-- What Main does with a hit: damage its region (nil for none or for the arena).
local function applyHit(damage: Damage.Damage, hit: Swing.Hit?): Damage.Event?
	if hit == nil then
		return nil
	end
	return damage:fromHit(hit.region, hit.result, hit.cut)
end

local function describe(hit: Swing.Hit?): string
	if hit == nil then
		return "no contact"
	end
	return string.format("%s %s %s/%s", hit.cut, hit.result, tostring(hit.region), hit.part)
end

-- Apply a list of hits ({region, result, cut}) to a fresh state; returns the state and the last event.
local function run(hits: { { string } }): (Damage.Damage, Damage.Event?)
	local damage = Damage.new()
	local last: Damage.Event? = nil
	for _, h in hits do
		last = damage:apply(h[1], h[2], h[3])
	end
	return damage, last
end

T.test("damage: thresholds and amounts are the Pass 3 starting values", function()
	T.check(Damage.threshold("Head") == 2, "head 2")
	T.check(Damage.threshold("Torso") == 3, "torso 3")
	T.check(Damage.threshold("LeftArm") == 3 and Damage.threshold("RightArm") == 3, "arms 3")
	T.check(Damage.threshold("LeftLeg") == 4 and Damage.threshold("RightLeg") == 4, "legs 4")
	T.check(Damage.amount("glance", "Quick") == 1 and Damage.amount("glance", "Committed") == 1, "a glance deals 1")
	T.check(Damage.amount("clean", "Quick") == 2, "a clean quick cut deals 2")
	T.check(Damage.amount("clean", "Committed") == 3, "a clean committed cut deals 3")
	T.check(Damage.isVital("Head") and Damage.isVital("Torso"), "head and torso are vital")
	for _, limb in { "LeftArm", "RightArm", "LeftLeg", "RightLeg" } do
		T.check(not Damage.isVital(limb), limb .. " is not vital")
	end
end)

T.test("damage: each threshold breaks exactly at its boundary", function()
	-- {hits, region, broken?}
	local cases = {
		{ { { "Head", "clean", "Quick" } }, "Head", true }, -- a clean quick cut finishes the head
		{ { { "Head", "glance", "Committed" } }, "Head", false }, -- 1/2
		{ { { "Head", "glance", "Quick" }, { "Head", "glance", "Quick" } }, "Head", true },
		{ { { "Torso", "clean", "Committed" } }, "Torso", true }, -- a clean committed cut finishes the torso
		{ { { "Torso", "clean", "Quick" } }, "Torso", false }, -- 2/3
		{ { { "Torso", "clean", "Quick" }, { "Torso", "glance", "Quick" } }, "Torso", true },
		{ { { "LeftArm", "clean", "Committed" } }, "LeftArm", true }, -- a clean committed cut takes an arm
		{ { { "LeftArm", "clean", "Quick" } }, "LeftArm", false },
		{ { { "LeftArm", "clean", "Quick" }, { "LeftArm", "clean", "Quick" } }, "LeftArm", true },
		{ { { "RightArm", "glance", "Quick" }, { "RightArm", "glance", "Quick" } }, "RightArm", false }, -- 2/3
		{ { { "LeftLeg", "clean", "Committed" } }, "LeftLeg", false }, -- 3/4: a leg takes two clean hits
		{ { { "LeftLeg", "clean", "Quick" }, { "LeftLeg", "clean", "Quick" } }, "LeftLeg", true },
		{ { { "RightLeg", "clean", "Committed" }, { "RightLeg", "glance", "Quick" } }, "RightLeg", true },
		{ { { "RightLeg", "glance", "Quick" }, { "RightLeg", "glance", "Quick" }, { "RightLeg", "glance", "Quick" } }, "RightLeg", false },
	}
	for index, case in cases do
		local damage, last = run(case[1] :: any)
		local region = case[2] :: string
		local expected = case[3] :: boolean
		T.check(
			damage:isBroken(region) == expected,
			string.format("case %d: %s broken %s", index, damage:describe(region), tostring(expected))
		)
		T.check((last :: Damage.Event).broke == expected, string.format("case %d: the last hit is the one that breaks it", index))
	end
end)

T.test("damage: a break is applied once and the region takes no more damage", function()
	local damage = Damage.new()
	local first = damage:apply("LeftArm", "clean", "Committed")
	T.check(first.broke and first.dealt == 3 and first.after == 3, "the committed cut breaks the arm")
	local overflow = Damage.new():apply("Head", "clean", "Committed")
	T.check(overflow.broke and overflow.after == 2 and overflow.dealt == 2, "damage stops at the threshold (3 on a 2 head)")
	local again = damage:apply("LeftArm", "clean", "Quick")
	T.check(again.ignored == "already broken" and again.dealt == 0 and not again.broke, "a later hit is ignored")
	T.check(#damage.breaks == 1 and damage.breaks[1] == "LeftArm", "one break recorded")
	T.check(not damage.down, "an arm does not end the fight")
end)

T.test("damage: left and right are independent", function()
	local damage = Damage.new()
	damage:apply("LeftArm", "clean", "Quick")
	damage:apply("LeftArm", "clean", "Quick")
	damage:apply("RightLeg", "clean", "Quick")
	damage:apply("RightLeg", "clean", "Quick")
	T.check(damage:isBroken("LeftArm"), "left arm broken")
	T.check(not damage:isBroken("RightArm") and damage.regions.RightArm.damage == 0, "right arm untouched")
	T.check(damage:isBroken("RightLeg"), "right leg broken")
	T.check(not damage:isBroken("LeftLeg") and damage.regions.LeftLeg.damage == 0, "left leg untouched")
	T.check(not damage.down, "limbs alone do not end the fight")
	-- Further component checks still work after limb losses.
	local torso = damage:apply("Torso", "clean", "Quick")
	T.check(torso.dealt == 2 and not torso.broke, "the torso still takes damage")
	T.note(damage:summary())
end)

T.test("damage: head or torso loss ends the fight; later hits deal nothing", function()
	for _, vital in { "Head", "Torso" } do
		local damage = Damage.new()
		local event = damage:apply(vital, "clean", "Committed")
		T.check(event.broke and event.down and damage.down and damage.downBy == vital, vital .. " loss ends the fight")
		local later = damage:apply("RightArm", "clean", "Committed")
		T.check(later.ignored == "fight over" and later.dealt == 0, "later hits after " .. vital .. " loss deal nothing")
		T.check(damage.regions.RightArm.damage == 0 and not damage:isBroken("RightArm"), "nothing else breaks")
	end
end)

T.test("damage: a hit on the arena deals nothing; reset restores every region", function()
	local damage = Damage.new()
	T.check(damage:fromHit(nil, "glance", "Quick") == nil, "a crate hit is no damage event")
	damage:apply("Head", "clean", "Quick")
	damage:apply("LeftLeg", "glance", "Quick")
	local scene = Strike.scene(world, PracticeTarget.new(OPEN, Vector3.new(0, 0, 1)))
	Strike.removeRegion(scene, "Head")
	damage:reset()
	Strike.restore(scene)
	for _, id in PracticeTarget.REGIONS do
		local state = damage.regions[id]
		T.check(state.damage == 0 and not state.broken, id .. " restored")
	end
	T.check(not damage.down and damage.downBy == nil and #damage.breaks == 0 and damage.last == nil, "fight back on")
	T.check(next(scene.removed) == nil, "every region takes hits again")
end)

T.test("damage: real cuts, the Founder's scenarios on fresh targets", function()
	-- Head: one clean quick cut from the front, high.
	do
		local damage = Damage.new()
		local hit = cut(
			Strike.scene(world, PracticeTarget.new(OPEN, Vector3.new(0, 0, 1))),
			OPEN + Vector3.new(0, 0, 3.5),
			SOUTH,
			math.rad(15),
			TAP
		)
		T.check(hit ~= nil and hit.region == "Head" and hit.result == "clean", "a clean quick head cut, got " .. describe(hit))
		local event = applyHit(damage, hit)
		T.check(event ~= nil and event.broke and damage.down, "the head breaks and the fight ends")
	end
	-- Torso: one clean committed cut, level from the side.
	do
		local damage = Damage.new()
		local hit = cut(
			Strike.scene(world, PracticeTarget.new(OPEN, Vector3.new(0, 0, 1))),
			OPEN + Vector3.new(-4, 0, 0),
			Vector3.new(1, 0, 0),
			0,
			HOLD
		)
		T.check(hit ~= nil and hit.region == "Torso" and hit.result == "clean", "a clean committed torso cut, got " .. describe(hit))
		local event = applyHit(damage, hit)
		T.check(event ~= nil and event.broke and damage.down, "the torso breaks and the fight ends")
	end
	-- An arm: two clean quick cuts, low from the front (4 studs: the blade now reaches about a stud farther, so the old 2.5 is a hilt), meet the hanging left forearm.
	do
		local damage = Damage.new()
		local scene = Strike.scene(world, PracticeTarget.new(OPEN, Vector3.new(0, 0, 1)))
		for index = 1, 2 do
			local hit = cut(scene, OPEN + Vector3.new(0, 0, 4.0), SOUTH, -math.rad(40), TAP)
			T.check(
				hit ~= nil and hit.region == "LeftArm" and hit.result == "clean",
				"clean quick arm cut " .. index .. ", got " .. describe(hit)
			)
			local event = applyHit(damage, hit)
			T.check(event ~= nil and event.broke == (index == 2), "the arm breaks on the second cut, not the first")
		end
		T.check(not damage:isBroken("RightArm") and damage.regions.RightArm.damage == 0, "the right arm is intact")
		T.check(not damage.down, "an arm does not end the fight")
	end
	-- A leg: two clean quick cuts, low from the front; the other leg stays intact.
	do
		local damage = Damage.new()
		local scene = Strike.scene(world, PracticeTarget.new(OPEN, Vector3.new(0, 0, 1)))
		local regions = {}
		for _ = 1, 2 do
			local hit = cut(scene, OPEN + Vector3.new(0, 0, 4.0), SOUTH, -math.rad(75), TAP)
			T.check(
				hit ~= nil and hit.result == "clean" and string.find(tostring(hit.region), "Leg", 1, true) ~= nil,
				"a clean quick leg cut, got " .. describe(hit)
			)
			local event = applyHit(damage, hit)
			table.insert(regions, if event then event.region else "none")
			if event and event.broke then
				Strike.removeRegion(scene, event.region)
			end
		end
		T.check(regions[1] == regions[2], "both cuts on the same leg: " .. table.concat(regions, ", "))
		local other = if regions[1] == "LeftLeg" then "RightLeg" else "LeftLeg"
		T.check(damage:isBroken(regions[1]), "two clean quick cuts break the leg")
		T.check(not damage:isBroken(other) and damage.regions[other].damage == 0, "the opposite leg is intact")
		T.check(not damage.down, "a leg does not end the fight")
		-- The broken leg is out of the blade test: the same cut now meets something else or nothing.
		local after = cut(scene, OPEN + Vector3.new(0, 0, 4.0), SOUTH, -math.rad(75), TAP)
		T.check(after == nil or after.region ~= regions[1], "the broken leg takes no further hits, got " .. describe(after))
	end
end)

T.test("damage: first contact shields; a broken guard arm leaves the blade test and the torso is next", function()
	local guard = { swing = 1.4, flail = 0.05, elbow = 1.2, wrist = 0 }
	local guarded = PracticeTarget.new(OPEN, Vector3.new(0, 0, 1), { leftArm = guard, rightArm = guard })
	local scene = Strike.scene(world, guarded)
	local at = OPEN + Vector3.new(0, 0, 4.0)
	local damage = Damage.new()
	local first = cut(scene, at, SOUTH, 0, HOLD)
	T.check(
		first ~= nil and (first.region == "LeftArm" or first.region == "RightArm"),
		"the guard arm takes the cut, got " .. describe(first)
	)
	local arm = (first :: Swing.Hit).region :: string
	-- Break that arm, whatever the first cut dealt, then cut again.
	applyHit(damage, first)
	while not damage:isBroken(arm) do
		damage:apply(arm, "clean", "Committed")
	end
	T.check(damage.regions.Torso.damage == 0, "the torso behind took nothing")
	Strike.removeRegion(scene, arm)
	local second = cut(scene, at, SOUTH, 0, HOLD)
	T.check(second ~= nil and second.region ~= arm, "the broken arm no longer stops the blade, got " .. describe(second))
	T.note(string.format("first %s; after the %s broke: %s", describe(first), arm, describe(second)))
end)
