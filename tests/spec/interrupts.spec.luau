--!strict
-- Pass 2 Phase 4: interrupted charges (a fall, a cancel), reset from any state, and out-of-arena retrieval.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local Pickups = require(Shared.Pickups)
local ItemFlight = require(Shared.ItemFlight)

local world = World.fromLayout(Tuning.Arena.Boxes)
local DT = 1 / 120
local RIGHT, UPV = Vector3.new(1, 0, 0), Vector3.new(0, 1, 0)

local function holding(id: string): (Pickups.Pickups, Pickups.Item)
	local pickups = Pickups.new(world)
	assert(pickups:pickUp(id))
	return pickups, pickups:get(id) :: Pickups.Item
end

local function launchAt(pickups: Pickups.Pickups, from: Vector3, direction: Vector3): (Pickups.Item, number) -> ItemFlight.Launch
	return function(item, charge)
		return pickups:tossLaunch(item, from, RIGHT, UPV, { origin = from - direction * 6, direction = direction }, Vector3.zero, charge)
	end
end

local function chargeFor(pickups: Pickups.Pickups, seconds: number)
	pickups:beginCharge()
	for _ = 1, math.floor(seconds / DT + 0.5) do
		pickups:step(DT)
	end
end

local function settle(pickups: Pickups.Pickups, item: Pickups.Item, maxTime: number)
	local t = 0
	while item.status == "InFlight" and t < maxTime do
		pickups:step(DT)
		t += DT
	end
end

-- Every item at its spawn pose, resting; the hand empty; no throw pending; the same records.
local function checkReset(pickups: Pickups.Pickups, records: { Pickups.Item }, label: string)
	local ok = #pickups.items == #records and pickups.held == nil and pickups.throwMode == "Idle" and pickups:charge() == 0
	for index, item in pickups.items do
		local position, right, up = Pickups.spawnPose(world, item.def)
		ok = ok
			and item == records[index]
			and pickups.byId[item.id] == item
			and item.status == "Grounded"
			and item.position == position
			and item.right == right
			and item.up == up
			and item.velocity == Vector3.zero
	end
	T.check(ok, label .. ": both items at spawn, hand empty, nothing pending, no duplicates")
	local launch = pickups:fire(launchAt(pickups, Vector3.new(0, 3, 20), Vector3.new(0, 0, -1)))
	T.check(launch == nil, label .. ": releasing G afterwards throws nothing")
end

T.test("interrupts: a fall mid-charge drops the item, cancels the charge, and the release throws nothing", function()
	local controller = Drive.new()
	local pickups, rock = holding("Rock")
	chargeFor(pickups, 0.6)
	T.check(pickups:charging(), "charging before the fall")
	local start = controller:getState().position
	Drive.knockOver(controller, Drive.FORWARD)
	local dropped: Pickups.Item? = nil
	for _ = 1, 240 do
		controller:step({ move = Drive.NONE, sprint = false }, DT)
		pickups:step(DT)
		local state = controller:getState()
		if state.mode ~= "Upright" and state.mode ~= "Stumble" then
			-- What the client does every frame the robot is down (Main: dropOnFall).
			dropped = pickups:dropOnFall(function(item)
				local hand = state.position + Vector3.new(0.8, 3, 0)
				return ItemFlight.dropLaunch(item.def, hand, RIGHT, UPV, state.velocity)
			end) or dropped
		end
	end
	T.check(controller:getState().mode == "Fallen", "the robot fell")
	T.check(dropped == rock and pickups.held == nil, "the held rock left the hand")
	T.check(not pickups:charging() and pickups:charge() == 0, "the charge is cancelled")
	T.check(pickups:fire(launchAt(pickups, start, Vector3.new(0, 0, -1))) == nil, "releasing G after the fall: zero throws")
	settle(pickups, rock, 6)
	T.check(rock.status == "Grounded" and rock.throws == 0, "the drop lands and rests; it is not a throw")
	T.near(rock.position.Y, rock.def.RestHeight, 1e-6, "resting on the floor")
	T.note(string.format("dropped rock rests %.1f studs from the fall start", (rock.position - start).Magnitude))
	T.check(pickups:dropOnFall(function()
		error("no item to drop")
	end) == nil, "down with an empty hand: nothing to drop")
end)

T.test("interrupts: a dropped item keeps the body's momentum, lands and settles; a drop by the crate stays outside it", function()
	local pickups, sword = holding("Sword")
	local dropped = pickups:dropOnFall(function(item)
		return ItemFlight.dropLaunch(
			item.def,
			Vector3.new(0, 3, 3),
			Vector3.new(0, 0.940, -0.342),
			Vector3.new(0, -0.342, -0.940),
			Vector3.new(0, 0, -14)
		)
	end)
	T.check(dropped == sword and sword.status == "InFlight", "dropped")
	T.near(sword.velocity.Z, -14, 1e-9, "keeps the body's velocity, nothing added")
	settle(pickups, sword, 6)
	T.check(sword.status == "Grounded", "settled")
	local inside = sword.position.X > -2.5 and sword.position.X < 2.5 and sword.position.Z > -1.25 and sword.position.Z < 1.25
	T.check(not inside or sword.position.Y >= 1, "never inside the crate")
	T.note(
		string.format("sword dropped toward the crate rests at (%.2f, %.2f, %.2f)", sword.position.X, sword.position.Y, sword.position.Z)
	)
end)

T.test("interrupts: a cancel (focus lost, cursor freed) throws nothing; the next press charges from zero", function()
	local pickups, rock = holding("Rock")
	local throwAt = launchAt(pickups, Vector3.new(0, 3, 20), Vector3.new(0, 0, -1))
	chargeFor(pickups, 1.5)
	T.near(pickups:charge(), 1, 1e-9, "at the cap")
	pickups:cancelThrow()
	for _ = 1, 30 do
		pickups:step(DT) -- G still held after the cancel: no charge builds
	end
	T.check(pickups:charge() == 0 and not pickups:charging(), "nothing builds after a cancel")
	T.check(pickups:fire(throwAt) == nil and rock.status == "Held", "release after the cancel: zero throws, still held")
	chargeFor(pickups, 0.05)
	local launch, charge = pickups:fire(throwAt)
	T.check(launch ~= nil and charge == 0, "a new press starts again from zero (a tap)")
	T.near((launch :: ItemFlight.Launch).velocity.Magnitude, rock.def.TossSpeed, 1e-6, "quick toss")
	T.check(rock.throws == 1, "exactly one throw")
end)

T.test("interrupts: R resets the robot's items from every state", function()
	-- Held and charging.
	local pickups, rock = holding("Rock")
	local records = table.clone(pickups.items)
	chargeFor(pickups, 0.5)
	pickups:reset()
	checkReset(pickups, records, "held and charging")

	-- One in flight, the other held.
	pickups:pickUp("Rock")
	pickups:beginCharge()
	pickups:fire(launchAt(pickups, Vector3.new(0, 3, 20), Vector3.new(0, 0.2, -1).Unit))
	for _ = 1, 20 do
		pickups:step(DT)
	end
	T.check(rock.status == "InFlight", "rock flying")
	local sword = pickups:get("Sword") :: Pickups.Item
	sword.position = Vector3.new(-10, sword.def.RestHeight, 10) -- as if thrown and settled earlier
	assert(pickups:pickUp("Sword"))
	pickups:reset()
	checkReset(pickups, records, "one flying, one held")
	for _ = 1, 120 do
		pickups:step(DT)
	end
	T.check(rock.status == "Grounded" and rock.position == (Pickups.spawnPose(world, rock.def)), "the reset rock stays at spawn")

	-- Dropped mid-fall, then reset before it lands.
	pickups:pickUp("Rock")
	pickups:dropOnFall(function(item)
		return ItemFlight.dropLaunch(item.def, Vector3.new(5, 3, 15), RIGHT, UPV, Vector3.new(4, 0, 0))
	end)
	pickups:reset()
	checkReset(pickups, records, "dropped mid-fall")

	-- Resting somewhere else after a throw.
	pickups:pickUp("Rock")
	pickups:beginCharge()
	pickups:fire(launchAt(pickups, Vector3.new(10, 3, 25), Vector3.new(0, -0.1, -1).Unit))
	settle(pickups, rock, 6)
	T.check(rock.status == "Grounded" and rock.position ~= (Pickups.spawnPose(world, rock.def)), "resting away from spawn")
	pickups:reset()
	checkReset(pickups, records, "resting after a throw")
end)

T.test("interrupts: an item out of the arena returns to its spawn once, and can be picked up there", function()
	local pickups, rock = holding("Rock")
	local spawn = Pickups.spawnPose(world, rock.def)
	pickups:beginCharge()
	pickups:fire(function()
		return {
			position = Vector3.new(30, 6, -36),
			right = RIGHT,
			up = UPV,
			velocity = Vector3.new(10, 30, -30),
			spin = Vector3.zero,
			aimPoint = Vector3.zero,
			aimHit = false,
			through = Vector3.zero,
		}
	end)
	settle(pickups, rock, 10)
	T.check(rock.status == "Grounded" and rock.position == spawn, "back at its spawn")
	T.check(#pickups.items == 2 and pickups.byId.Rock == rock, "one rock record, no duplicate")
	local count = 0
	for _, item in pickups.items do
		if item.id == "Rock" then
			count += 1
		end
	end
	T.check(count == 1, "exactly one rock")

	-- A dropped item that falls over the wall (the robot down on top of it) comes back the same way.
	local pickups2, sword = holding("Sword")
	pickups2:dropOnFall(function(item)
		return ItemFlight.dropLaunch(
			item.def,
			Vector3.new(-39.6, 4.8, 10),
			Vector3.new(0, 1, 0),
			Vector3.new(-1, 0, 0),
			Vector3.new(-12, 0, 0)
		)
	end)
	settle(pickups2, sword, 10)
	T.check(
		sword.status == "Grounded" and sword.position == (Pickups.spawnPose(world, sword.def)),
		"a sword dropped over the wall returns to spawn"
	)

	-- Retrievable at spawn, from beside it.
	local body = spawn + Vector3.new(0, -spawn.Y, 3)
	local origin = body + Vector3.new(0, 7, 8)
	local target = pickups:findTarget({ origin = origin, direction = (spawn - origin).Unit, body = body })
	T.check(target ~= nil and target.id == "Rock", "targeted at its spawn")
	T.check((pickups:pickUp("Rock")), "picked up at its spawn")
end)
