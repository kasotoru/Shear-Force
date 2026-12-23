-- Pass 2 Phase 2: quick toss, flight, contact, settling and retrieval.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local Pickups = require(Shared.Pickups)
local ItemFlight = require(Shared.ItemFlight)

local world = World.fromLayout(Tuning.Arena.Boxes)
local Throw = Tuning.Pickups.Throw
local DT = 1 / 120

local function holding(id: string): (Pickups.Pickups, Pickups.Item)
	local pickups = Pickups.new(world)
	assert(pickups:pickUp(id))
	return pickups, pickups:get(id) :: Pickups.Item
end

local function launchOf(position: Vector3, velocity: Vector3, right: Vector3?, up: Vector3?, spin: Vector3?): ItemFlight.Launch
	return {
		position = position,
		right = right or Vector3.new(1, 0, 0),
		up = up or Vector3.new(0, 1, 0),
		velocity = velocity,
		spin = spin or Vector3.zero,
		aimPoint = position + velocity,
		aimHit = false,
		through = position + velocity,
	}
end

local function throwWith(pickups: Pickups.Pickups, launch: ItemFlight.Launch): ItemFlight.Launch?
	pickups:beginCharge()
	return pickups:fire(function()
		return launch
	end)
end

-- Step until the item stops flying. `watch(item)` runs after each tick.
local function fly(pickups: Pickups.Pickups, item: Pickups.Item, maxTime: number, watch: ((Pickups.Item) -> ())?): number
	local t = 0
	while item.status == "InFlight" and t < maxTime do
		pickups:step(DT)
		t += DT
		if watch then
			watch(item)
		end
	end
	return t
end

T.test("throws: a quick rock toss lands, settles on the floor and can be picked up again where it lies", function()
	local boxes = #world.boxes
	local pickups, rock = holding("Rock")
	local from = Vector3.new(10, 3.2, 20)
	local aim = { origin = Vector3.new(10, 9, 40), direction = Vector3.new(0, -0.08, -1).Unit }
	local launch = assert(throwWith(pickups, pickups:tossLaunch(rock, from, Vector3.new(1, 0, 0), Vector3.new(0, 1, 0), aim, Vector3.zero)))
	T.check(rock.status == "InFlight" and pickups.held == nil, "in flight, hand empty")
	T.near(launch.velocity.Magnitude, rock.def.TossSpeed, 1e-6, "quick-toss speed")
	local time = fly(pickups, rock, 6)
	T.check(rock.status == "Grounded", "settled")
	T.near(rock.position.Y, rock.def.RestHeight, 1e-6, "rests on the floor at its rest height")
	T.check(rock.impacts >= 1, "it hit the ground")
	T.note(string.format("rock toss: %.1f studs in %.2f s, %d impacts", (rock.position - from).Magnitude, time, rock.impacts))
	local body = rock.position + Vector3.new(0, -rock.position.Y, 3)
	local origin = body + Vector3.new(0, 12, 20)
	local target = pickups:findTarget({ origin = origin, direction = (rock.position - origin).Unit, body = body })
	T.check(target ~= nil and target.id == "Rock", "retrievable where it landed")
	T.check((pickups:pickUp("Rock")), "picked up again")
	T.check(#world.boxes == boxes, "flight never changes the World")
end)

T.test("throws: a sword toss while jogging turns end over end, keeps the jog's momentum and lands flat", function()
	local pickups, sword = holding("Sword")
	local from = Vector3.new(-10, 3.0, 20)
	local jog = Vector3.new(0, 0, -15)
	local aim = { origin = Vector3.new(-10, 9, 40), direction = Vector3.new(0, -0.1, -1).Unit }
	local held = Vector3.new(0, -0.342, -0.940)
	local launch = pickups:tossLaunch(sword, from, Vector3.new(0, 0.940, -0.342), held, aim, jog)
	local still = pickups:tossLaunch(sword, from, Vector3.new(0, 0.940, -0.342), held, aim, Vector3.zero)
	T.near(still.velocity.Magnitude, sword.def.TossSpeed, 1e-6, "standing: the toss speed")
	T.near(
		(launch.velocity - jog * Throw.InheritVelocity).Magnitude,
		sword.def.TossSpeed,
		1e-6,
		"jogging: the toss speed plus a share of the jog"
	)
	throwWith(pickups, launch)
	local turned = 0
	local previous = sword.up
	fly(pickups, sword, 6, function(item)
		if item.impacts == 0 then
			turned += math.acos(math.clamp(previous:Dot(item.up), -1, 1))
		end
		previous = item.up
	end)
	T.check(turned > math.pi * 0.75, string.format("visible end-over-end rotation before landing (%.0f deg)", math.deg(turned)))
	T.check(sword.status == "Grounded", "settled")
	T.near(sword.up.Y, 0, 1e-6, "blade axis level")
	T.near(sword.right.Y, 0, 1e-6, "blade width level")
	T.near(sword.position.Y, sword.def.RestHeight, 1e-6, "lying on the floor")
	T.note(
		string.format(
			"sword toss while jogging: turned %.0f deg in the air, landed %.1f studs ahead",
			math.deg(turned),
			from.Z - sword.position.Z
		)
	)
end)

T.test("throws: a fast throw into the crate stops at the crate face, never through it", function()
	local crateFace = 1.25
	for _, case in
		{
			{ "Rock", Vector3.new(0, 1, 0), Vector3.zero },
			{ "Sword", Vector3.new(0, 0, -1), Vector3.zero }, -- tip first
			{ "Sword", Vector3.new(1, 0, 0), Vector3.zero }, -- broadside
			{ "Sword", Vector3.new(0, 0, -1), Vector3.new(-13, 0, 0) }, -- spinning
		}
	do
		local id, up, spin = case[1] :: string, case[2] :: Vector3, case[3] :: Vector3
		local pickups, item = holding(id)
		local right = if math.abs(up.Y) > 0.5 then Vector3.new(1, 0, 0) else Vector3.new(0, 1, 0)
		throwWith(pickups, launchOf(Vector3.new(0.3, 0.55, 8), Vector3.new(0, 0, -120), right, up, spin))
		local deepest = math.huge
		local hitCrate = false
		fly(pickups, item, 6, function(it)
			hitCrate = hitCrate or string.find(it.lastImpact, "Crate", 1, true) ~= nil
			for _, offset in ItemFlight.samples(it.def) do
				local p = it.position + it.up * offset
				if p.Y < 1 then
					deepest = math.min(deepest, p.Z - it.def.CollisionRadius)
				end
			end
		end)
		T.note(
			string.format(
				"%s crate impact (axis %s): deepest %.3f, %d impacts, rests at z = %.2f",
				id,
				tostring(up),
				deepest,
				item.impacts,
				item.position.Z
			)
		)
		T.check(deepest > crateFace - 0.02, string.format("%s stays out of the crate (deepest %.3f)", id, deepest))
		T.check(hitCrate, id .. " struck the crate")
		T.check(item.status == "Grounded" and item.position.Z > crateFace, id .. " settles on the near side")
	end
end)

T.test("throws: a rock thrown at a wall bounces back and settles in the arena", function()
	local pickups, rock = holding("Rock")
	throwWith(pickups, launchOf(Vector3.new(0, 2, -30), Vector3.new(0, 4, -60)))
	local hitWall = false
	fly(pickups, rock, 6, function(it)
		if string.find(it.lastImpact, "WallNorth", 1, true) then
			hitWall = true
		end
	end)
	T.check(hitWall, "hit the north wall")
	T.check(rock.status == "Grounded" and rock.position.Z > -40 + rock.def.CollisionRadius - 1e-3, "rests inside the arena")
	T.note(string.format("rock off the wall: rests at z = %.2f", rock.position.Z))
end)

T.test("throws: one throw per press; a release without a press, or with an empty hand, throws nothing", function()
	local pickups = Pickups.new(world)
	local function launch(_item: Pickups.Item): ItemFlight.Launch
		return launchOf(Vector3.new(0, 3, 20), Vector3.new(0, 0, -20))
	end
	pickups:beginCharge() -- empty hand
	pickups:pickUp("Rock")
	T.check(pickups:fire(launch) == nil, "pressed with an empty hand: no throw")
	T.check(pickups:fire(launch) == nil, "release without a press: no throw")
	pickups:beginCharge()
	T.check(pickups:fire(launch) ~= nil, "press then release throws")
	T.check(pickups:fire(launch) == nil, "a second release does not throw again")
	local rock = pickups:get("Rock") :: Pickups.Item
	T.check(rock.throws == 1 and rock.status == "InFlight", "exactly one launch")
	pickups:beginCharge()
	T.check(pickups:fire(launch) == nil, "nothing held while it flies")
	fly(pickups, rock, 6)
	T.check(rock.throws == 1, "still one launch after landing")
end)

T.test("throws: the aim point is the camera ray's first hit, or the open sky", function()
	local pickups, rock = holding("Rock")
	local from = Vector3.new(0, 3.2, 6)
	local atCrate = pickups:tossLaunch(rock, from, Vector3.new(1, 0, 0), Vector3.new(0, 1, 0), {
		origin = Vector3.new(0, 9, 26),
		direction = (Vector3.new(0, 0.5, 1.25) - Vector3.new(0, 9, 26)).Unit,
	}, Vector3.zero)
	T.check(atCrate.aimHit, "the ray hits the crate")
	T.near(atCrate.aimPoint.Z, 1.25, 1e-4, "aim point on the crate face")
	local sky = pickups:tossLaunch(rock, from, Vector3.new(1, 0, 0), Vector3.new(0, 1, 0), {
		origin = Vector3.new(0, 9, 26),
		direction = Vector3.new(0, 0.3, -1).Unit,
	}, Vector3.zero)
	T.check(not sky.aimHit, "open sky")
	T.check(sky.velocity.Magnitude > 1 and sky.velocity.Unit.Y > 0.25, "the throw still goes up toward the sky point")
	-- A camera close behind the hand looking down: hits between the camera and the hand are ignored.
	local down = pickups:tossLaunch(rock, from, Vector3.new(1, 0, 0), Vector3.new(0, 1, 0), {
		origin = Vector3.new(0, 9, 12),
		direction = Vector3.new(0, -0.6, -1).Unit,
	}, Vector3.zero)
	T.check(down.aimPoint.Z < from.Z, "aim point ahead of the hand")
end)

T.test("throws: an item lobbed onto the crate settles on its top", function()
	local pickups, rock = holding("Rock")
	throwWith(pickups, launchOf(Vector3.new(0.5, 4, 0.2), Vector3.new(0, 2, 0)))
	fly(pickups, rock, 6)
	T.check(rock.status == "Grounded", "settled")
	T.near(rock.position.Y, 1 + rock.def.RestHeight, 1e-6, "on the crate top")
	local pickups2, sword = holding("Sword")
	throwWith(pickups2, launchOf(Vector3.new(0, 4, 0), Vector3.new(0, 0, 0), Vector3.new(0, 1, 0), Vector3.new(1, 0, 0)))
	fly(pickups2, sword, 6)
	T.near(sword.position.Y, 1 + sword.def.RestHeight, 1e-6, "sword flat on the crate top")
end)

T.test("throws: an item thrown out of the arena returns to its spawn", function()
	local pickups, rock = holding("Rock")
	local spawn = Pickups.spawnPose(world, rock.def)
	throwWith(pickups, launchOf(Vector3.new(0, 6, -36), Vector3.new(0, 30, -30)))
	fly(pickups, rock, 10)
	T.check(rock.status == "Grounded" and rock.position == spawn, "back at spawn, resting")
	T.check(#pickups.items == 2, "no duplicate")
	T.note("out of the arena: " .. rock.lastImpact)
end)
