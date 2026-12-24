-- Pass 2 Phase 1: pickup spawns, camera-centre targeting, reach, occlusion, one-item ownership and reset.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local Pickups = require(Shared.Pickups)
local Controller = require(Shared.Controller)

local world = World.fromLayout(Tuning.Arena.Boxes)
local Settings = Tuning.Pickups
local DT = 1 / 120

local function crateBox(): World.Box
	for _, box in world.boxes do
		if box.name == "Crate" then
			return box
		end
	end
	error("no crate")
end

-- A camera behind and above the body (facing -Z), aimed straight at `point`.
local function aimAt(body: Vector3, point: Vector3): Pickups.Query
	local origin = body + Vector3.new(0, 12, 20)
	return { origin = origin, direction = (point - origin).Unit, body = body }
end

local function itemPoint(pickups: Pickups.Pickups, id: string): Vector3
	return (pickups:get(id) :: Pickups.Item).position
end

T.test("pickups: sword and rock rest on the floor on opposite sides of the lane, clear of the approach and crate", function()
	local pickups = Pickups.new(world)
	T.check(#pickups.items == 2, "two items")
	local sword = pickups:get("Sword") :: Pickups.Item
	local rock = pickups:get("Rock") :: Pickups.Item
	T.near(sword.position.Y, Settings.Items[1].RestHeight, 1e-6, "sword rests on the floor")
	T.near(rock.position.Y, Settings.Items[2].RestHeight, 1e-6, "rock rests on the floor")
	local laneHalf = Tuning.Arena.LaneWidth * 0.5
	T.check(sword.position.X < -laneHalf and rock.position.X > laneHalf, "opposite sides of the lane")
	local crate = crateBox()
	for _, item in pickups.items do
		local a, b = Pickups.aimSegment(item)
		local halfWidth = item.def.Bounds.X * 0.5
		for _, p in { a, b, item.position } do
			T.check(math.abs(p.X) - halfWidth > laneHalf, item.id .. " stays outside the lane")
			local insideCrate = p.X > crate.min.X - halfWidth and p.X < crate.max.X + halfWidth and p.Z > crate.min.Z and p.Z < crate.max.Z
			T.check(not insideCrate, item.id .. " does not overlap the crate")
			-- The approach from the spawn pad down the lane to the crate's near face stays clear.
			T.check(p.Z < crate.max.Z, item.id .. " is beyond the crate's near face, off the approach")
		end
		T.note(string.format("%s spawn (%.2f, %.3f, %.2f)", item.id, item.position.X, item.position.Y, item.position.Z))
	end
end)

T.test("pickups: aiming at an item in reach targets it; outside reach or aimed away does not", function()
	local pickups = Pickups.new(world)
	local rock = itemPoint(pickups, "Rock")
	local near = Vector3.new(4.6, 0, 2.65)
	local target, reasons = pickups:findTarget(aimAt(near, rock))
	T.check(target ~= nil and target.id == "Rock", "rock targeted from the clear side: " .. tostring(reasons.Rock))
	T.note(string.format("rock reach from (4.6, 2.65): %.2f studs", (target :: Pickups.Target).reach))
	local far = Vector3.new(rock.X, 0, rock.Z + Settings.Reach + 0.3)
	local none, why = pickups:findTarget(aimAt(far, rock))
	T.check(none == nil and why.Rock == "out of reach", "out of reach: " .. tostring(why.Rock))
	local away = aimAt(near, rock)
	away.direction = Vector3.new(0, 0, 1)
	local missed, whyAway = pickups:findTarget(away)
	T.check(missed == nil and whyAway.Rock == "not under the crosshair", "aimed away: " .. tostring(whyAway.Rock))
	-- In reach and looking its way is not enough: the crosshair must be on the rock itself. Aiming at the floor
	-- just beside it (well inside the old 11 degree cone) targets nothing.
	local beside = rock + Vector3.new(Settings.Items[2].Bounds.X * 0.5 + Settings.HoverPadding + 0.15, -rock.Y, 0)
	local offTarget, whyBeside = pickups:findTarget(aimAt(near, beside))
	T.check(offTarget == nil and whyBeside.Rock == "not under the crosshair", "the floor beside it: " .. tostring(whyBeside.Rock))
	local edge = rock + Vector3.new(Settings.Items[2].Bounds.X * 0.5, 0, 0)
	local onEdge = pickups:findTarget(aimAt(near, edge))
	T.check(onEdge ~= nil and onEdge.id == "Rock", "the crosshair on its edge targets it")
end)

T.test("pickups: the sword can be targeted anywhere along its blade", function()
	local pickups = Pickups.new(world)
	local sword = pickups:get("Sword") :: Pickups.Item
	local body = Vector3.new(-4.6, 0, 2.65)
	local a, b = Pickups.aimSegment(sword)
	for _, s in { 0, 0.5, 1 } do
		local target = pickups:findTarget(aimAt(body, a:Lerp(b, s)))
		T.check(target ~= nil and target.id == "Sword", "sword targeted at blade fraction " .. s)
	end
	-- Beside the blade (past its width and the padding) is not on it.
	local off = sword.position + sword.right * (sword.def.Bounds.X * 0.5 + Settings.HoverPadding + 0.2)
	local missed = pickups:findTarget(aimAt(body, off))
	T.check(missed == nil or missed.id ~= "Sword", "the floor beside the blade does not target the sword")
end)

T.test("pickups: the crate blocks an item behind it; walking round clears it", function()
	local pickups = Pickups.new(world)
	-- Standing at the crate's near face, each item lies diagonally behind the crate, within reach.
	for _, case in
		{
			{ "Rock", Vector3.new(1.5, 0, 2.65), Vector3.new(4.6, 0, 2.65) },
			{ "Sword", Vector3.new(-1.5, 0, 2.65), Vector3.new(-4.6, 0, 2.65) },
		}
	do
		local id, blockedAt, clearAt = case[1] :: string, case[2] :: Vector3, case[3] :: Vector3
		local item = pickups:get(id) :: Pickups.Item
		local point, reach, why = pickups:reachable(item, blockedAt)
		T.check(point == nil and why == "blocked by Crate", id .. " blocked: " .. why)
		T.check(reach <= Settings.Reach, id .. " is within reach, so the crate is what blocks it")
		local target, reasons = pickups:findTarget(aimAt(blockedAt, item.position))
		T.check(target == nil and reasons[id] == "blocked by Crate", id .. " not targeted through the crate")
		T.check(not pickups:pickUp("Nothing"), "unknown id refused")
		local clear = pickups:findTarget(aimAt(clearAt, item.position))
		T.check(clear ~= nil and clear.id == id, id .. " targeted once clear of the crate")
		T.note(string.format("%s: blocked at reach %.2f from (%.1f, %.2f)", id, reach, blockedAt.X, blockedAt.Z))
	end
	-- The far side of a wall is blocked too (a probe through the north wall).
	local rock = pickups:get("Rock") :: Pickups.Item
	rock.position = Vector3.new(0, 0.33, -42.5)
	local _, _, whyWall = pickups:reachable(rock, Vector3.new(0, 0, -38.5))
	T.check(whyWall == "blocked by WallNorth", "wall blocks: " .. whyWall)
end)

T.test("pickups: one item in the hand; a full hand keeps its item and leaves the other in place", function()
	local pickups = Pickups.new(world)
	local body = Vector3.new(0, 0, -2.8) -- behind the crate, between the two items: both within reach
	local swordTarget = pickups:findTarget(aimAt(body, itemPoint(pickups, "Sword")))
	local rockTarget = pickups:findTarget(aimAt(body, itemPoint(pickups, "Rock")))
	T.check(swordTarget ~= nil and swordTarget.id == "Sword", "sword in reach behind the crate")
	T.check(rockTarget ~= nil and rockTarget.id == "Rock", "rock in reach behind the crate")
	T.check((pickups:pickUp("Sword")), "sword picked up")
	local rockBefore = itemPoint(pickups, "Rock")
	local ok, why = pickups:pickUp("Rock")
	T.check(not ok and string.find(why, "hand full", 1, true) ~= nil, "second pickup refused: " .. why)
	T.check(pickups.held == "Sword", "the sword stays in the hand")
	local rock = pickups:get("Rock") :: Pickups.Item
	T.check(rock.status == "Grounded" and rock.position == rockBefore, "the rock stays where it lay")
	local again = pickups:findTarget(aimAt(body, itemPoint(pickups, "Sword")))
	T.check(again == nil or again.id ~= "Sword", "a held item is never a target")
	local _, reasons = pickups:findTarget(aimAt(body, rockBefore))
	T.check(reasons.Sword == "not resting", "held item reason")
	T.check(not (pickups:pickUp("Sword")), "picking up the held item again is refused")
end)

T.test("pickups: with two items under the crosshair the nearest along the ray wins, every time", function()
	local pickups = Pickups.new(world)
	local sword = pickups:get("Sword") :: Pickups.Item
	local rock = pickups:get("Rock") :: Pickups.Item
	local body = Vector3.new(0, 0, -3.5)
	local origin = Vector3.new(0, 12, 16.5)
	local far = Vector3.new(0, 0.125, -6)
	sword.position = far
	-- The rock on the same line of sight, nearer the camera.
	local direction = (far - origin).Unit
	rock.position = origin + direction * ((far - origin).Magnitude - 2)
	local query = { origin = origin, direction = direction, body = body }
	for _ = 1, 3 do
		local target, reasons = pickups:findTarget(query)
		T.check(target ~= nil and target.id == "Rock", "the nearer rock wins")
		T.check(reasons.Sword == "another item is nearer the crosshair", "the sword's reason: " .. tostring(reasons.Sword))
	end
	-- An arena box between the camera and the item hides it.
	rock.position = Vector3.new(0, 0.33, -1.9) -- just behind the crate, seen through it from low down
	local low = Vector3.new(0, 0.6, 6)
	local _, why = pickups:findTarget({ origin = low, direction = (rock.position - low).Unit, body = Vector3.new(0, 0, -4.5) })
	T.check(why.Rock == "behind Crate", "hidden behind the crate: " .. tostring(why.Rock))
end)

T.test("pickups: reset reuses both items, restores their spawn transforms and empties the hand", function()
	local pickups = Pickups.new(world)
	local sword = pickups:get("Sword") :: Pickups.Item
	local rock = pickups:get("Rock") :: Pickups.Item
	local swordSpawn, rockSpawn = sword.position, rock.position
	pickups:pickUp("Sword")
	rock.position = Vector3.new(10, 0.33, 10)
	rock.up = Vector3.new(1, 0, 0)
	pickups:reset()
	T.check(pickups.held == nil, "hand empty")
	T.check(pickups:get("Sword") == sword and pickups:get("Rock") == rock and #pickups.items == 2, "same item records, no duplicates")
	T.check(sword.status == "Grounded" and sword.position == swordSpawn, "sword at spawn")
	T.check(rock.status == "Grounded" and rock.position == rockSpawn and rock.up == Settings.Items[2].RestUp, "rock at spawn")
end)

T.test("pickups: a missing asset has no item and targeting still works for the other", function()
	local pickups = Pickups.new(world, { "Rock" })
	T.check(#pickups.items == 1 and pickups:get("Sword") == nil, "only the rock exists")
	local target = pickups:findTarget(aimAt(Vector3.new(4.6, 0, 2.65), itemPoint(pickups, "Rock")))
	T.check(target ~= nil and target.id == "Rock", "rock still targeted")
	local none = Pickups.new(world, {})
	T.check(none:findTarget(aimAt(Vector3.zero, Vector3.new(0, 0, -5))) == nil, "no items, no target")
end)

T.test("pickups: E picks up while moving, and the gait's World is untouched by pickups", function()
	local boxesBefore = #world.boxes
	local pickups = Pickups.new(world)
	local controller = Controller.new(world, Vector3.new(4.6, 0, 8), Vector3.new(0, 0, -1))
	local reference = Controller.new(world, Vector3.new(4.6, 0, 8), Vector3.new(0, 0, -1))
	local intent = { move = Vector3.new(0, 0, -1), sprint = false, aim = Vector3.new(0, 0, -1) }
	local pickedAt: number? = nil
	for tick = 1, 240 do
		controller:step(intent, DT)
		reference:step(intent, DT)
		local state = controller:getState()
		if pickedAt == nil then
			local target = pickups:findTarget(aimAt(state.position, itemPoint(pickups, "Rock")))
			if target ~= nil then
				T.check((pickups:pickUp(target.id)), "picked up on the first targeted tick")
				pickedAt = state.velocity.Magnitude
				T.note(
					string.format("picked up the rock at tick %d, %.2f studs/s, reach %.2f", tick, state.velocity.Magnitude, target.reach)
				)
			end
		end
	end
	T.check(pickedAt ~= nil and (pickedAt :: number) > 5, "picked up at walking speed")
	T.check(#world.boxes == boxesBefore, "no box added to the World")
	local a, b = controller:getState(), reference:getState()
	T.check(a.position == b.position and a.velocity == b.velocity, "identical movement with and without a held item")
	T.check(a.feet[1].position == b.feet[1].position and a.feet[2].position == b.feet[2].position, "identical feet")
end)
