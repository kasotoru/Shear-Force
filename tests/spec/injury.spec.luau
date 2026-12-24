--!strict
-- Pass 3 Phase 4: player injuries (PlayerInjury.luau and the Controller's one-legged and legless paths). Losing the
-- holding arm drops the item once and clears the throw and the swing; the other hand takes the grip (pickup, toss,
-- quick cuts, a mirrored pose); no arms, no actions. A missing leg never plants or counts as support; one leg hops
-- (controllable, slower, steady when standing, quick cuts and throws kept), no legs crawls (light throws only).
-- Head or torso loss ends the attempt. Reset restores everything; the intact gait is untouched.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local Pickups = require(Shared.Pickups)
local Swing = require(Shared.Swing)
local ItemFlight = require(Shared.ItemFlight)
local PlayerInjury = require(Shared.PlayerInjury)

local DT = 1 / 120
local FPS = 60
local OPEN = World.fromLayout({
	{ name = "Floor", kind = "floor", center = Vector3.new(0, -0.5, 0), size = Vector3.new(600, 1, 600) },
})
local F, R = Drive.FORWARD, Drive.RIGHT
local Injury = Tuning.Injury

type Rig = {
	controller: any,
	pickups: Pickups.Pickups,
	swing: Swing.Swing,
	injury: PlayerInjury.PlayerInjury,
}

local function newRig(world: any?): Rig
	local w = world or OPEN
	local controller = Drive.new(Vector3.new(0, 0, 0), w)
	local pickups = Pickups.new(w)
	local swing = Swing.new(nil)
	return { controller = controller, pickups = pickups, swing = swing, injury = PlayerInjury.new(controller, pickups, swing) }
end

local function drop(item: Pickups.Item): ItemFlight.Launch
	return ItemFlight.dropLaunch(item.def, Vector3.new(0, 4, 0), Vector3.new(1, 0, 0), Vector3.new(0, 1, 0), Vector3.zero)
end

local function launch(item: Pickups.Item, charge: number): ItemFlight.Launch
	return ItemFlight.launch(
		OPEN,
		item.def,
		Vector3.new(0, 5, 0),
		Vector3.new(1, 0, 0),
		Vector3.new(0, 1, 0),
		{ origin = Vector3.new(0, 7, 6), direction = Vector3.new(0, -0.1, -1).Unit },
		Vector3.zero,
		charge
	)
end

-- Break a region with clean committed cuts (as many as it takes).
local function breakRegion(rig: Rig, region: string)
	while not rig.injury.damage:isBroken(region) do
		rig.injury:apply(region, "clean", "Committed", drop)
	end
end

-- Hold the left button `hold` seconds and run the swing to Idle; returns the kind of cut released.
local function cut(rig: Rig, hold: number): string?
	local action = rig.swing:press(rig.pickups, true, launch)
	if action ~= "swing" then
		return nil
	end
	local t, released, kind = 0, false, nil :: string?
	for _ = 1, math.ceil(3 / DT) do
		if not released and t >= hold - 1e-9 then
			kind = rig.swing:release()
			released = true
		end
		rig.pickups:step(DT)
		rig.swing:step(DT, rig.pickups, true, Vector3.new(0, 4.5, 0))
		t += DT
		if released and rig.swing.phase == "Idle" then
			break
		end
	end
	return kind
end

local function settle(pickups: Pickups.Pickups)
	for _ = 1, 600 do
		pickups:step(DT)
	end
end

T.test("injury: losing the holding arm drops the item once and clears the throw and the swing", function()
	local rig = newRig()
	assert(rig.pickups:pickUp("Sword"))
	rig.pickups:beginCharge()
	for _ = 1, 30 do
		rig.pickups:step(DT)
	end
	rig.pickups:holdCharge()
	T.check(rig.pickups.throwMode == "Set", "a power is set")
	local outcome = rig.injury:apply("RightArm", "clean", "Committed", drop)
	T.check(outcome.event.broke and outcome.dropped == "Sword", "the right arm breaks and drops the sword: " .. outcome.notice)
	T.check(rig.pickups.held == nil and rig.pickups.byId.Sword.status == "InFlight", "the sword falls")
	T.check(rig.pickups.throwMode == "Idle" and not rig.pickups:charging(), "the set power is cleared")
	T.check(rig.pickups.byId.Sword.throws == 0, "a drop is not a throw")
	-- Further hits on the lost arm do nothing more: one drop.
	local again = rig.injury:apply("RightArm", "clean", "Quick", drop)
	T.check(again.event.ignored == "already broken" and again.dropped == nil and rig.injury.drops == 1, "dropped once")
	-- A swing in progress is cancelled the same way.
	local rig2 = newRig()
	assert(rig2.pickups:pickUp("Sword"))
	T.check(rig2.swing:press(rig2.pickups, true, launch) == "swing", "a swing is drawing")
	rig2.injury:apply("RightArm", "clean", "Committed", drop)
	T.check(rig2.swing.phase == "Idle" and rig2.pickups.held == nil, "the swing is cancelled and the sword dropped")
	T.check(rig2.swing:release() == "", "its release does nothing")
	-- The other arm lost while the right hand holds: nothing drops.
	local rig3 = newRig()
	assert(rig3.pickups:pickUp("Rock"))
	local other = rig3.injury:apply("LeftArm", "clean", "Committed", drop)
	T.check(other.dropped == nil and rig3.pickups.held == "Rock", "losing the free arm keeps the item")
end)

T.test("injury: the surviving hand takes the grip: pickup, toss, quick cuts, a mirrored pose", function()
	local rig = newRig()
	breakRegion(rig, "RightArm")
	T.check(rig.injury:gripSide() == -1 and rig.injury:gripName() == "Left", "the left hand holds")
	T.check(rig.swing.side == -1 and rig.injury:canSwing() and not rig.injury:canCommit(), "quick cuts only, left side")
	-- Pick the sword up again and cut: a hold stays the quick cut.
	T.check(rig.injury:canPickUp() and rig.pickups:pickUp("Sword"), "the left hand picks the sword up")
	T.check(cut(rig, 0.05) == "Quick", "a tap is the quick cut")
	T.check(cut(rig, 0.6) == "Quick", "a hold is still the quick cut")
	T.check(rig.swing.committed == 0 and rig.swing.quick == 2, "no committed cut was made")
	-- The pose is the right hand's mirror image about the attack frame.
	local aim = { forward = Vector3.new(0, 0, -1), pitch = 0.2, side = 1 }
	local mirrored = { forward = aim.forward, pitch = aim.pitch, side = -1 }
	local waist = Vector3.new(0, 4.5, 0)
	local function mirror(v: Vector3): Vector3
		return Vector3.new(-v.X, v.Y, v.Z)
	end
	for _, angle in { 1.4, 0.3, -0.8 } do
		local a = Swing.poseAt(waist, aim, 0.3, angle, 1)
		local b = Swing.poseAt(waist, mirrored, 0.3, angle, 1)
		T.near((mirror(a.grip) - b.grip).Magnitude, 0, 1e-6, "grip mirrored")
		T.near((mirror(a.tip) - b.tip).Magnitude, 0, 1e-6, "tip mirrored")
		T.near((mirror(a.wrist) - b.wrist).Magnitude, 0, 1e-6, "wrist mirrored")
		T.near((mirror(a.shoulder) - b.shoulder).Magnitude, 0, 1e-6, "shoulder mirrored")
		T.check(b.shoulder.X < waist.X, "the left shoulder")
	end
	-- A toss and a full throw from the left hand.
	T.check(rig.pickups:pickUp("Rock") == false, "the hand is full")
	rig.pickups:beginCharge()
	local thrown = select(1, rig.swing:press(rig.pickups, true, launch))
	T.check(thrown == "throw" and rig.pickups.held == nil, "the left hand throws")
	-- No arms at all: nothing to pick up with, nothing to swing.
	settle(rig.pickups)
	breakRegion(rig, "LeftArm")
	T.check(rig.injury:gripSide() == nil and not rig.injury:canPickUp() and not rig.injury:canSwing(), "no hand left")
	T.check(not rig.swing.enabled, "the swing is disabled")
end)

T.test("injury: a missing leg never plants or supports; one leg hops, steady and controllable", function()
	for _, side in { "Left", "Right" } do
		local rig = newRig()
		breakRegion(rig, side .. "Leg")
		local c = rig.controller
		local missing = if side == "Left" then 1 else 2
		T.check(c:legCount() == 1 and c:getState().legMissing[missing], side .. " leg missing")
		local maxPlanted, maxSpeed, missingMoved = 0, 0, 0
		local frozen = c:getState().feet[missing].position
		local function watch(_t: number, s: any)
			maxPlanted = math.max(maxPlanted, s.balance.planted)
			maxSpeed = math.max(maxSpeed, s.velocity.Magnitude)
			missingMoved = math.max(missingMoved, (s.feet[missing].position - frozen).Magnitude)
		end
		-- Standing: steady on the one foot.
		Drive.run(c, 2, FPS, function(t, s)
			watch(t, s)
			return Drive.NONE, false
		end)
		local s = c:getState()
		T.check(s.mode == "Upright" and s.tilt.Magnitude < 0.05, side .. ": stands steady on one leg")
		local start = s.position
		-- Hop forward, then sideways, then a cut and a stop: never a fall on level ground.
		Drive.run(c, 3, FPS, function(t, st)
			watch(t, st)
			return F, true -- sprint held: a hop has no sprint
		end)
		local travelled = (c:getState().position - start).Magnitude
		Drive.run(c, 2, FPS, function(t, st)
			watch(t, st)
			return R, false
		end)
		Drive.run(c, 2, FPS, function(t, st)
			watch(t, st)
			return if t < 1 then -F else Drive.NONE, false
		end)
		s = c:getState()
		T.check(s.counters.falls == 0, side .. ": hopping on level ground never falls")
		T.check(travelled > Injury.HopSpeed * 3 * 0.7, string.format("%s: hops forward (%.1f studs in 3 s)", side, travelled))
		T.check(maxSpeed <= Injury.HopSpeed + 1e-6, string.format("%s: top speed is the hop speed (%.2f)", side, maxSpeed))
		T.check(s.velocity.Magnitude < 0.5, side .. ": stops")
		T.check(maxPlanted <= 1, side .. ": at most one foot ever counts as support")
		T.check(missingMoved < 1e-9, side .. ": the missing foot never moves (it never steps)")
		T.check(s.counters.steps > 10, side .. ": the remaining foot hops (" .. s.counters.steps .. ")")
		-- Quick cuts and throws stay; the committed cut does not.
		T.check(rig.injury:canSwing() and not rig.injury:canCommit() and rig.injury:throwCap() == 1, side .. ": quick cuts and full throws")
	end
end)

T.test("injury: a leg lost mid-stride interrupts the step; at a walk the hop carries on", function()
	for _, at in { 1.5, 1.55, 1.6, 1.65, 1.7 } do
		local rig = newRig()
		Drive.run(rig.controller, at, FPS, function()
			return F, false
		end)
		rig.injury:apply("LeftLeg", "clean", "Committed", drop)
		rig.injury:apply("LeftLeg", "clean", "Committed", drop)
		local trace = Drive.run(rig.controller, 3, FPS, function()
			return F, false
		end)
		local s = rig.controller:getState()
		T.check(s.counters.falls == 0 and s.mode == "Upright", string.format("lost at %.2f s: still up (%s)", at, s.lastReason))
		T.check(s.velocity.Magnitude <= Injury.HopSpeed + 1e-6, "slowed to the hop")
		T.check(trace.maxSpeed > 0, "moving")
	end
end)

T.test("injury: no legs crawls slowly; light throws only; the crate blocks the crawl", function()
	local rig = newRig()
	breakRegion(rig, "LeftLeg")
	breakRegion(rig, "RightLeg")
	local c = rig.controller
	T.check(c:legCount() == 0, "no legs")
	local trace = Drive.run(c, 4, FPS, function()
		return F, true
	end)
	local s = c:getState()
	T.check(s.counters.falls == 0 and s.mode == "Upright", "crawling, not fallen")
	T.check(trace.maxSpeed <= Injury.CrawlSpeed + 1e-6 and s.velocity.Magnitude > Injury.CrawlSpeed * 0.9, "at the crawl speed")
	T.check(s.crouch > Tuning.Rig.HipHeight - 1, "the pelvis is down at the ground")
	T.check(rig.injury:throwCap() == Injury.LightThrowCap and rig.pickups.chargeCap == Injury.LightThrowCap, "light throws")
	T.check(not rig.injury:canSwing(), "no swings")
	-- A full charge is capped.
	assert(rig.pickups:pickUp("Rock"))
	rig.pickups:beginCharge()
	for _ = 1, 600 do
		rig.pickups:step(DT)
	end
	T.check(math.abs(rig.pickups:charge() - Injury.LightThrowCap) < 1e-9, "a long charge stops at the light cap")
	-- In the arena, the crate stops a crawl into its face.
	local arena = newRig(Drive.arenaWorld())
	arena.controller = Drive.new(Vector3.new(0, 0, 6), Drive.arenaWorld())
	arena.controller:setLegs(false, false)
	Drive.run(arena.controller, 6, FPS, function()
		return F, false
	end)
	local z = arena.controller:getState().position.Z
	T.check(z > 1.25, string.format("the crate face stops the crawl (z %.2f)", z))
end)

T.test("injury: head or torso loss ends the attempt; R restores everything", function()
	for _, vital in { "Head", "Torso" } do
		local rig = newRig()
		assert(rig.pickups:pickUp("Sword"))
		breakRegion(rig, "LeftLeg")
		breakRegion(rig, "RightArm") -- drops the sword
		breakRegion(rig, vital)
		local c = rig.controller
		T.check(rig.injury:destroyed() and c:getState().mode == "Fallen" and c:getState().destroyed ~= nil, vital .. ": destroyed, down")
		Drive.run(c, 4, FPS, function(t)
			return Drive.NONE, false, t > 3
		end)
		T.check(c:getState().mode == "Fallen", vital .. ": cannot get up")
		T.check(
			string.find(c:getState().lastNotice, "press R", 1, true) ~= nil,
			vital .. ": the notice says R: " .. c:getState().lastNotice
		)
		-- R: Controller, items, swing and injuries back.
		c:reset()
		rig.pickups:reset()
		rig.swing:reset()
		rig.injury:reset()
		local s = c:getState()
		T.check(
			s.mode == "Upright" and s.destroyed == nil and not s.legMissing[1] and not s.legMissing[2],
			vital .. ": standing on both legs"
		)
		T.check(rig.injury:gripSide() == 1 and rig.swing.side == 1 and rig.injury:canCommit(), vital .. ": right grip, committed cuts")
		T.check(rig.pickups.chargeCap == 1 and rig.pickups.held == nil, vital .. ": full throws, empty hand")
		for _, id in { "Head", "Torso", "LeftArm", "RightArm", "LeftLeg", "RightLeg" } do
			T.check(rig.injury.damage.regions[id].damage == 0, vital .. ": " .. id .. " repaired")
		end
		-- And the intact gait is back: two feet stepping, a sprint at full speed.
		local trace = Drive.run(c, 2.5, FPS, function()
			return F, true
		end)
		T.check(trace.maxSpeed > Tuning.Movement.SprintSpeed - 0.5, vital .. ": sprints again")
		T.check(
			#trace.stepSides > 4 and table.find(trace.stepSides, "Left") ~= nil and table.find(trace.stepSides, "Right") ~= nil,
			vital .. ": both feet step"
		)
	end
end)

T.test("injury: a one-legged robot that falls gets up on its one leg", function()
	local rig = newRig()
	breakRegion(rig, "RightLeg")
	local c = rig.controller
	Drive.knockOver(c, F)
	Drive.run(c, 8, FPS, function(t)
		return Drive.NONE, false, t > 3
	end)
	local s = c:getState()
	T.check(s.mode == "Upright" and s.legMissing[2] and not s.legMissing[1], "up again, still one-legged: " .. s.mode)
	Drive.run(c, 2, FPS, function()
		return Drive.NONE, false
	end)
	T.check(c:getState().counters.falls == 1, "and stands")
end)
