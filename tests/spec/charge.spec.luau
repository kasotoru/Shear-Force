--!strict
-- Pass 2 Phase 3: charged throws (tap versus hold, the clamp at the cap, per-item charge) and the trajectory preview
-- (ItemFlight.predict) agreeing with the thrown item's actual flight.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local Pickups = require(Shared.Pickups)
local ItemFlight = require(Shared.ItemFlight)

local world = World.fromLayout(Tuning.Arena.Boxes)
local Throw = Tuning.Pickups.Throw
local Preview = Tuning.Pickups.Preview
local DT = 1 / 120
local RIGHT, UPV = Vector3.new(1, 0, 0), Vector3.new(0, 1, 0)

local function holding(id: string): (Pickups.Pickups, Pickups.Item)
	local pickups = Pickups.new(world)
	assert(pickups:pickUp(id))
	return pickups, pickups:get(id) :: Pickups.Item
end

-- Hold the throw key for `seconds` of fixed ticks, then release, launching from `from` along a level aim north.
local function holdAndThrow(pickups: Pickups.Pickups, seconds: number, from: Vector3): (ItemFlight.Launch?, number)
	pickups:beginCharge()
	for _ = 1, math.floor(seconds / DT + 0.5) do
		pickups:step(DT)
	end
	return pickups:fire(function(item, charge)
		local aim = { origin = from + Vector3.new(0, 0, 6), direction = Vector3.new(0, 0, -1) }
		return pickups:tossLaunch(item, from, RIGHT, UPV, aim, Vector3.zero, charge)
	end)
end

T.test("charge: power rises from the quick toss after the tap time and clamps at each item's cap", function()
	for _, def in Pickups.defs() do
		T.near(ItemFlight.chargeOf(def, 0), 0, 1e-9, def.id .. " no charge at the press")
		T.near(ItemFlight.chargeOf(def, Throw.TapTime), 0, 1e-9, def.id .. " a tap has no charge")
		T.near(ItemFlight.chargeOf(def, Throw.TapTime + def.ChargeTime * 0.5), 0.5, 1e-9, def.id .. " halfway")
		T.near(ItemFlight.chargeOf(def, Throw.TapTime + def.ChargeTime), 1, 1e-9, def.id .. " full at its charge time")
		T.near(ItemFlight.chargeOf(def, 30), 1, 1e-9, def.id .. " clamped at the cap")
		T.near((ItemFlight.power(def, 0)), def.TossSpeed, 1e-9, def.id .. " charge 0 is the toss speed")
		T.near((ItemFlight.power(def, 1)), def.MaxSpeed, 1e-9, def.id .. " full is the max speed")
		T.near((ItemFlight.power(def, 5)), def.MaxSpeed, 1e-9, def.id .. " power clamped above")
		T.near((ItemFlight.power(def, -1)), def.TossSpeed, 1e-9, def.id .. " power clamped below")
	end
	local sword = assert(Pickups.findDef("Sword"))
	local rock = assert(Pickups.findDef("Rock"))
	T.check(sword.MaxSpeed ~= rock.MaxSpeed and sword.ChargeTime ~= rock.ChargeTime, "separate tuning per item")
	-- The sword's curve starts slower than the rock's even rise.
	local _, swordHalf = ItemFlight.power(sword, 0.5)
	local _, rockHalf = ItemFlight.power(rock, 0.5)
	T.check(swordHalf < rockHalf - 0.05, "sword power curve starts slower")
end)

-- A level aim north from just behind the hand.
local function levelThrow(pickups: Pickups.Pickups, from: Vector3): (ItemFlight.Launch?, number)
	return pickups:fire(function(held, charge)
		return pickups:tossLaunch(
			held,
			from,
			RIGHT,
			UPV,
			{ origin = from + Vector3.new(0, 0, 6), direction = Vector3.new(0, 0, -1) },
			Vector3.zero,
			charge
		)
	end)
end

T.test("charge: a quick right click sets the quick toss; a long hold sets the cap; left click throws at the set power", function()
	local from = Vector3.new(10, 3, 20)
	for _, id in { "Rock", "Sword" } do
		local pickups, item = holding(id)
		T.check(pickups:beginCharge() == "charging" and pickups.throwMode == "Charging", id .. ": right press starts charging")
		for _ = 1, math.floor(Throw.TapTime / DT) - 1 do
			pickups:step(DT)
		end
		T.check(pickups:charge() == 0, id .. ": no power during a quick click")
		pickups:holdCharge()
		T.check(pickups.throwMode == "Set" and pickups:charging(), id .. ": right release sets the power (meter and arc stay)")
		local tap, tapCharge = levelThrow(pickups, from)
		T.check(tap ~= nil and tapCharge == 0, id .. ": thrown with no charge")
		T.near((tap :: ItemFlight.Launch).velocity.Magnitude, item.def.TossSpeed, 1e-6, id .. ": the quick toss speed")

		local pickups2, item2 = holding(id)
		local previous = -1
		local monotonic = true
		pickups2:beginCharge()
		for _ = 1, math.floor(3 / DT) do
			pickups2:step(DT)
			local c = pickups2:charge()
			monotonic = monotonic and c >= previous and c <= 1
			previous = c
		end
		T.check(monotonic, id .. ": charge rises monotonically and stays within the cap")
		T.near(pickups2:charge(), 1, 1e-9, id .. ": held 3 s is at the cap")
		pickups2:holdCharge()
		local full = levelThrow(pickups2, from)
		T.near((full :: ItemFlight.Launch).velocity.Magnitude, item2.def.MaxSpeed, 1e-6, id .. ": full charge at its max speed")
		T.check(item2.status == "InFlight" and item2.throws == 1, id .. ": thrown once")
		T.check(
			pickups2:charge() == 0 and not pickups2:charging() and pickups2.throwMode == "Idle",
			id .. ": nothing pending after the throw"
		)
	end
end)

T.test("charge: a set power stays put until left click; right click again cancels; left click with nothing set does nothing", function()
	local from = Vector3.new(0, 3, 20)
	local pickups, rock = holding("Rock")
	T.check(levelThrow(pickups, from) == nil and rock.status == "Held", "left click with no power set: nothing")
	pickups:beginCharge()
	for _ = 1, math.floor((Throw.TapTime + rock.def.ChargeTime * 0.5) / DT + 0.5) do
		pickups:step(DT)
	end
	pickups:holdCharge()
	local set = pickups:charge()
	T.near(set, 0.5, 0.02, "set at about half")
	for _ = 1, 240 do
		pickups:step(DT) -- two seconds with the power set: it does not move
	end
	T.check(pickups:charge() == set and pickups.throwMode == "Set", "the set power stays where it was released")
	T.check(pickups:beginCharge() == "cancelled" and pickups.throwMode == "Idle", "right click again cancels")
	pickups:holdCharge() -- the cancelling click's release
	T.check(pickups.throwMode == "Idle" and pickups:charge() == 0, "its release sets nothing")
	T.check(levelThrow(pickups, from) == nil and rock.status == "Held" and rock.throws == 0, "left click after the cancel: zero throws")

	pickups:beginCharge()
	for _ = 1, 120 do
		pickups:step(DT)
	end
	pickups:holdCharge()
	local setAgain = pickups:charge()
	local launch, charge = levelThrow(pickups, from)
	T.check(launch ~= nil and setAgain > 0 and charge == setAgain, "a new charge throws at its set power")
	T.check(levelThrow(pickups, from) == nil and rock.throws == 1, "a second left click throws nothing")
end)

T.test("charge: the rock reaches the cap at its own charge time, the sword at its own", function()
	for _, id in { "Rock", "Sword" } do
		local pickups, item = holding(id)
		local launch = holdAndThrow(pickups, Throw.TapTime + item.def.ChargeTime * 0.5, Vector3.new(0, 3, 20))
		local expected = ItemFlight.power(item.def, 0.5)
		T.near((launch :: ItemFlight.Launch).velocity.Magnitude, expected, 0.2, id .. ": half the charge time gives its half-charge speed")
	end
end)

T.test("charge: a cancelled charge throws nothing on release, and the item stays in hand", function()
	local pickups, rock = holding("Rock")
	pickups:beginCharge()
	for _ = 1, 60 do
		pickups:step(DT)
	end
	T.check(pickups:charging(), "charging before the cancel")
	pickups:cancelThrow()
	T.check(pickups:charge() == 0 and not pickups:charging(), "cancel clears the charge")
	local launch = pickups:fire(function(item, charge)
		return pickups:tossLaunch(
			item,
			Vector3.new(0, 3, 20),
			RIGHT,
			UPV,
			{ origin = Vector3.new(0, 3, 26), direction = Vector3.new(0, 0, -1) },
			Vector3.zero,
			charge
		)
	end)
	T.check(launch == nil, "left click after the cancel: zero throws")
	T.check(rock.status == "Held" and pickups.held == "Rock" and rock.throws == 0, "still in hand")
end)

-- Predict a launch, then throw it for real and step it with Pickups, tick by tick.
local function agree(name: string, id: string, launchFor: (Pickups.Pickups, Pickups.Item) -> ItemFlight.Launch): ItemFlight.Prediction
	local pickups, item = holding(id)
	local launch = launchFor(pickups, item)
	local prediction = ItemFlight.predict(world, item.def, launch, DT, Preview.MaxTime)
	local again = ItemFlight.predict(world, item.def, launch, DT, Preview.MaxTime, { points = {}, contact = nil, normal = nil })
	T.check(#again.points == #prediction.points and again.contact == prediction.contact, name .. ": prediction is repeatable")
	T.check(item.status == "Held" and pickups.held == id, name .. ": predicting changes no item state")

	pickups:beginCharge()
	pickups:fire(function()
		return launch
	end)
	T.check(item.position == prediction.points[1], name .. ": the thrown item starts at the preview's first point")
	-- Every tick before the contact tick lands exactly on the preview, touching nothing; the contact tick is the
	-- thrown item's first contact, at the preview's contact point.
	local exact = true
	local untouched = true
	for index = 2, #prediction.points - 1 do
		pickups:step(DT)
		exact = exact and item.status == "InFlight" and item.position == prediction.points[index]
		untouched = untouched and item.impacts == 0 and not item.grounded
	end
	T.check(exact, name .. ": the thrown item follows every predicted point exactly")
	T.check(untouched, name .. ": nothing touched before the predicted contact")
	local contact = prediction.contact
	T.check(contact ~= nil and prediction.points[#prediction.points] == contact, name .. ": the arc ends at its contact")
	local result, actual = ItemFlight.step(world, item.def, item, DT)
	T.check(actual ~= nil and contact ~= nil and actual == contact, name .. ": the thrown item's first contact is the preview's")
	T.check(result ~= "Lost", name .. ": still in the arena")
	T.note(
		string.format(
			"%s: %d ticks to first contact at (%.2f, %.2f, %.2f)",
			name,
			#prediction.points - 1,
			contact and contact.X or 0,
			contact and contact.Y or 0,
			contact and contact.Z or 0
		)
	)
	return prediction
end

T.test("preview: the predicted arc is the thrown item's own path, ending at its first contact", function()
	-- A full-charge rock straight at the crate face from 6 studs behind it, aimed low.
	local crate = agree("rock at the crate", "Rock", function(pickups, item)
		local from = Vector3.new(0, 3, 7.25)
		local aim = { origin = Vector3.new(0, 6, 13), direction = (Vector3.new(0, 0.5, 1.25) - Vector3.new(0, 6, 13)).Unit }
		return pickups:tossLaunch(item, from, RIGHT, UPV, aim, Vector3.zero, 1)
	end)
	T.check(
		crate.contact ~= nil and math.abs((crate.contact :: Vector3).Z - 1.25) < 1e-3 and crate.normal == Vector3.new(0, 0, 1),
		"the rock's arc ends on the crate's near face"
	)

	-- A lob: the same spot, aimed high, clears the crate and comes down on the floor beyond it.
	local lob = agree("rock lobbed over the crate", "Rock", function(pickups, item)
		local from = Vector3.new(0, 3, 7.25)
		local aim = { origin = Vector3.new(0, 6, 13), direction = Vector3.new(0, 0.35, -1).Unit }
		return pickups:tossLaunch(item, from, RIGHT, UPV, aim, Vector3.zero, 0.4)
	end)
	T.check(
		lob.contact ~= nil and (lob.contact :: Vector3).Z < -1.25 and (lob.contact :: Vector3).Y < 1e-3,
		"the lob lands on the floor past the crate"
	)

	-- A half-charge spinning sword thrown while sprinting sideways: inherited velocity and rotation agree too.
	agree("sword while sprinting", "Sword", function(pickups, item)
		local from = Vector3.new(-12, 3, 25)
		local aim = { origin = Vector3.new(-12, 8, 32), direction = Vector3.new(0, -0.12, -1).Unit }
		return pickups:tossLaunch(
			item,
			from,
			Vector3.new(0, 0.940, -0.342),
			Vector3.new(0, -0.342, -0.940),
			aim,
			Vector3.new(14, 0, -10),
			0.5
		)
	end)
end)

T.test("preview: a throw blocked at hand height shows the near impact", function()
	-- Facing the north wall from 1.2 studs away, aimed level: the arc ends right at the wall.
	local near = agree("rock into a close wall", "Rock", function(pickups, item)
		local from = Vector3.new(5, 3, -38.8)
		local aim = { origin = Vector3.new(5, 3.5, -32), direction = Vector3.new(0, 0, -1) }
		return pickups:tossLaunch(item, from, RIGHT, UPV, aim, Vector3.zero, 1)
	end)
	T.check(near.contact ~= nil and math.abs((near.contact :: Vector3).Z + 40) < 1e-3, "contact on the wall face")
	T.check(#near.points <= 4, "within a few ticks of the hand")

	-- The hand already through the wall (hugging it): the first tick's push-out is the contact.
	local pickups, rock = holding("Rock")
	local launch = pickups:tossLaunch(
		rock,
		Vector3.new(5, 3, -39.9),
		RIGHT,
		UPV,
		{ origin = Vector3.new(5, 3.5, -32), direction = Vector3.new(0, 0, -1) },
		Vector3.zero,
		1
	)
	local inside = ItemFlight.predict(world, rock.def, launch, DT, Preview.MaxTime)
	T.check(inside.contact ~= nil and #inside.points == 2, "a start overlapping the wall ends the arc on the first tick")
end)

T.test("preview: a full charge carries farther than a tap, and an open-sky arc is capped by the time limit", function()
	local function reach(charge: number): number
		local pickups, rock = holding("Rock")
		local from = Vector3.new(0, 3, 30)
		local aim = { origin = Vector3.new(0, 5, 36), direction = Vector3.new(0, -0.05, -1).Unit }
		local prediction =
			ItemFlight.predict(world, rock.def, pickups:tossLaunch(rock, from, RIGHT, UPV, aim, Vector3.zero, charge), DT, Preview.MaxTime)
		return if prediction.contact then (prediction.contact :: Vector3 - from).Magnitude else math.huge
	end
	local tap, full = reach(0), reach(1)
	T.check(full > tap + 5, "full charge lands farther")
	T.note(string.format("level rock throw lands %.1f studs out at a tap, %.1f at the cap", tap, full))

	local pickups, rock = holding("Rock")
	local up = pickups:tossLaunch(
		rock,
		Vector3.new(0, 3, 0),
		RIGHT,
		UPV,
		{ origin = Vector3.new(0, 5, 6), direction = Vector3.new(0, 1, -0.05).Unit },
		Vector3.zero,
		1
	)
	local sky = ItemFlight.predict(world, rock.def, up, DT, 0.5)
	T.check(sky.contact == nil and #sky.points == 61, "still flying after the limit: no contact, capped length")
end)

-- Smallest distance from `point` to the path (the predicted points joined tick to tick).
local function pathDistance(points: { Vector3 }, point: Vector3): number
	local best = math.huge
	for index = 2, #points do
		local a, b = points[index - 1], points[index]
		local ab = b - a
		local s = if ab:Dot(ab) > 1e-12 then math.clamp((point - a):Dot(ab) / ab:Dot(ab), 0, 1) else 0
		best = math.min(best, (a + ab * s - point).Magnitude)
	end
	return best
end

local function distanceToRay(origin: Vector3, direction: Vector3, point: Vector3): number
	local d = direction.Unit
	local along = (point - origin):Dot(d)
	return (point - (origin + d * along)).Magnitude
end

T.test("aim: the arc passes through the crosshair in the shoulder view and in first person, standing and moving", function()
	local open = World.new({}) -- the same launch flown with nothing to hit, to follow the whole path
	local robot = Vector3.new(0, 0, 20)
	local hand = robot + Vector3.new(1.0, 3.2, -0.7)
	local views = {
		-- name, camera origin
		{ "shoulder", robot + Vector3.new(3.0, 5.8 + 4.8, 13.1) },
		{ "first person", robot + Vector3.new(0, 7.6, -0.4) },
	}
	local targets = {
		-- name, crosshair point the camera looks at
		{ "floor ahead", Vector3.new(4, 0, 6) },
		{ "crate top", Vector3.new(0.5, 1, 0) },
		{ "far wall", Vector3.new(-8, 2.5, -40) },
	}
	local motions =
		{ { "standing", Vector3.zero }, { "jogging", Vector3.new(0, 0, -15) }, { "sprinting sideways", Vector3.new(20, 0, -6) } }
	local worst, worstRay = 0, 0
	local reached, total = 0, 0
	for _, view in views do
		for _, target in targets do
			for _, motion in motions do
				for _, charge in { 0, 0.5, 1 } do
					for _, id in { "Rock", "Sword" } do
						local pickups, item = holding(id)
						local origin = view[2] :: Vector3
						local aim = { origin = origin, direction = ((target[2] :: Vector3) - origin).Unit }
						local launch = pickups:tossLaunch(item, hand, RIGHT, UPV, aim, motion[2] :: Vector3, charge)
						local path = ItemFlight.predict(open, item.def, launch, DT, 6)
						local miss = pathDistance(path.points, launch.through)
						local offRay = distanceToRay(aim.origin, aim.direction, launch.through)
						local surface = (launch.through - launch.aimPoint).Magnitude
						local inReach = math.abs(surface - item.def.CollisionRadius) < 1e-6
						worst = math.max(worst, miss)
						total += 1
						local label = string.format("%s, %s, %s, charge %.1f, %s", view[1], target[1], motion[1], charge, id)
						T.check(miss < 0.01, label .. ": the path passes through its aim point")
						if inReach then
							reached += 1
							worstRay = math.max(worstRay, distanceToRay(aim.origin, aim.direction, launch.aimPoint))
						else
							T.check(offRay < 1e-3, label .. ": out of reach, the aim point is on the crosshair ray")
						end
					end
				end
			end
		end
	end
	T.note(string.format("%d of %d throws reach the crosshair's own point; worst path miss %.4f studs", reached, total, worst))
	T.check(worstRay < 1e-3, "the crosshair's point is on the crosshair ray")
	T.check(reached > total / 2, "most throws reach the crosshair's point itself")
end)

T.test("aim: in reach, the throw lands at the crosshair; out of reach it still crosses the crosshair and falls short", function()
	local pickups, rock = holding("Rock")
	local hand = Vector3.new(1, 3.2, 19.3)
	local origin = Vector3.new(3, 10.6, 33.1)
	local floorPoint = Vector3.new(2, 0, 4)
	local aim = { origin = origin, direction = (floorPoint - origin).Unit }
	local launch = pickups:tossLaunch(rock, hand, RIGHT, UPV, aim, Vector3.zero, 1)
	T.check(launch.aimHit and (launch.aimPoint - floorPoint).Magnitude < 1e-3, "the crosshair is on that floor point")
	local landed = ItemFlight.predict(world, rock.def, launch, DT, Preview.MaxTime)
	local contact = landed.contact :: Vector3
	T.check(contact ~= nil and (contact - floorPoint).Magnitude < 0.05, "a full charge lands at the crosshair")
	T.note(string.format("full-charge rock lands %.2f studs from the crosshair point", (contact - floorPoint).Magnitude))

	-- The far wall at a quick toss: out of reach. The arc crosses the crosshair ray, then drops short of the wall.
	local wall = Vector3.new(0, 2, -40)
	local farAim = { origin = origin, direction = (wall - origin).Unit }
	local toss = pickups:tossLaunch(rock, hand, RIGHT, UPV, farAim, Vector3.zero, 0)
	T.check((toss.through - toss.aimPoint).Magnitude > 5, "out of reach: aims through a nearer point on the ray")
	local short = ItemFlight.predict(world, rock.def, toss, DT, 6)
	T.check(short.contact ~= nil and (short.contact :: Vector3).Z > -40 + 1, "falls short of the wall")
	T.check(pathDistance(short.points, toss.through) < 0.01, "but crosses the crosshair on the way")
end)

T.test("aim: the per-frame launch solve and preview stay cheap", function()
	local pickups, rock = holding("Rock")
	local hand = Vector3.new(1, 3.2, 19.3)
	local origin = Vector3.new(3, 10.6, 33.1)
	local aims = {
		{ origin = origin, direction = (Vector3.new(2, 0, 4) - origin).Unit }, -- in reach
		{ origin = origin, direction = (Vector3.new(0, 2, -40) - origin).Unit }, -- out of reach: the ray search
		{ origin = origin, direction = Vector3.new(0, 0.4, -1).Unit }, -- open sky
	}
	local prediction: ItemFlight.Prediction = { points = {}, contact = nil, normal = nil }
	local runs = 60
	local start = os.clock()
	for index = 1, runs do
		local aim = aims[(index % #aims) + 1]
		local launch = pickups:tossLaunch(rock, hand, RIGHT, UPV, aim, Vector3.new(6, 0, -8), 0.3)
		ItemFlight.predict(world, rock.def, launch, DT, Preview.MaxTime, prediction)
	end
	local each = (os.clock() - start) / runs * 1000
	local solveStart = os.clock()
	for index = 1, runs do
		pickups:tossLaunch(rock, hand, RIGHT, UPV, aims[(index % #aims) + 1], Vector3.new(6, 0, -8), 0.3)
	end
	local solve = (os.clock() - solveStart) / runs * 1000
	T.note(
		string.format("launch solve + preview: %.2f ms per frame, of which the solve %.2f ms (offline Luau CLI, interpreted)", each, solve)
	)
	T.check(each < 16, "well under a frame")
end)
