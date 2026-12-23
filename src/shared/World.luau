--!strict
-- Collision queries for the movement simulation, over axis-aligned boxes.
-- The arena is source-built from Tuning.Arena.Boxes, so the same table describes the parts the server
-- spawns and the geometry the client and the offline tests query. Pure Luau plus Vector3.

export type Box = {
	name: string,
	kind: string,
	min: Vector3,
	max: Vector3,
}

export type Hit = {
	t: number, -- fraction along the swept segment
	position: Vector3, -- centre of the swept sphere at contact
	normal: Vector3,
	box: Box,
}

export type LayoutBox = {
	name: string,
	kind: string,
	center: Vector3,
	size: Vector3,
}

local EPSILON = 1e-4

local World = {}
World.__index = World

export type World = typeof(setmetatable({} :: { boxes: { Box } }, World))

function World.new(boxes: { Box }): World
	return setmetatable({ boxes = boxes }, World)
end

function World.fromLayout(layout: { LayoutBox }): World
	local boxes: { Box } = {}
	for _, entry in layout do
		local half = entry.size * 0.5
		table.insert(boxes, {
			name = entry.name,
			kind = entry.kind,
			min = entry.center - half,
			max = entry.center + half,
		})
	end
	return World.new(boxes)
end

local function containsXZ(box: Box, x: number, z: number): boolean
	return x >= box.min.X - EPSILON and x <= box.max.X + EPSILON and z >= box.min.Z - EPSILON and z <= box.max.Z + EPSILON
end

-- Highest walkable surface under (x, z) at or below fromY, as a downward ray from fromY would find it.
function World.groundAt(self: World, x: number, z: number, fromY: number): (number?, Box?)
	local bestY: number? = nil
	local bestBox: Box? = nil
	for _, box in self.boxes do
		local top = box.max.Y
		if top <= fromY + EPSILON and containsXZ(box, x, z) then
			if bestY == nil or top > bestY then
				bestY = top
				bestBox = box
			end
		end
	end
	return bestY, bestBox
end

-- Sweep a sphere of `radius` from a to b. Boxes that already contain the start point are ignored, so a foot
-- lifting off a surface does not hit the surface it stands on. Returns the earliest entry.
function World.sweep(self: World, a: Vector3, b: Vector3, radius: number): Hit?
	local delta = b - a
	local best: Hit? = nil
	-- The swept segment's bounds: a box (grown by the radius) entirely outside them cannot be entered, so it is skipped
	-- before the slab test. This only saves work; the result is the same.
	local minX, maxX = math.min(a.X, b.X) - radius, math.max(a.X, b.X) + radius
	local minY, maxY = math.min(a.Y, b.Y) - radius, math.max(a.Y, b.Y) + radius
	local minZ, maxZ = math.min(a.Z, b.Z) - radius, math.max(a.Z, b.Z) + radius
	for _, box in self.boxes do
		local bmin, bmax = box.min, box.max
		local apart = maxX < bmin.X or minX > bmax.X or maxY < bmin.Y or minY > bmax.Y or maxZ < bmin.Z or minZ > bmax.Z
		local lo = if apart then bmin else bmin - Vector3.new(radius, radius, radius)
		local hi = if apart then bmax else bmax + Vector3.new(radius, radius, radius)
		local inside = not apart and a.X > lo.X and a.X < hi.X and a.Y > lo.Y and a.Y < hi.Y and a.Z > lo.Z and a.Z < hi.Z
		if not apart and not inside then
			local tEnter, tExit = 0, 1
			local enterAxis = 0
			local enterSign = 0
			local missed = false
			local starts = { a.X, a.Y, a.Z }
			local deltas = { delta.X, delta.Y, delta.Z }
			local los = { lo.X, lo.Y, lo.Z }
			local his = { hi.X, hi.Y, hi.Z }
			for axis = 1, 3 do
				local s, d = starts[axis], deltas[axis]
				if math.abs(d) < 1e-9 then
					if s < los[axis] or s > his[axis] then
						missed = true
						break
					end
				else
					local t1 = (los[axis] - s) / d
					local t2 = (his[axis] - s) / d
					local sign = -1
					if t1 > t2 then
						t1, t2 = t2, t1
						sign = 1
					end
					if t1 > tEnter then
						tEnter = t1
						enterAxis = axis
						enterSign = sign
					end
					if t2 < tExit then
						tExit = t2
					end
					if tEnter > tExit then
						missed = true
						break
					end
				end
			end
			if not missed and enterAxis ~= 0 and (best == nil or tEnter < best.t) then
				local normal = if enterAxis == 1
					then Vector3.new(enterSign, 0, 0)
					elseif enterAxis == 2 then Vector3.new(0, enterSign, 0)
					else Vector3.new(0, 0, enterSign)
				best = { t = tEnter, position = a + delta * tEnter, normal = normal, box = box }
			end
		end
	end
	return best
end

-- Push an upright cylinder (planar centre, radius, vertical span) out of every box overlapping that span.
-- Returns the corrected planar centre and the summed outward normal (zero if nothing was touched).
function World.pushOut(self: World, center: Vector3, radius: number, bottomY: number, topY: number): (Vector3, Vector3, Box?)
	local x, z = center.X, center.Z
	local nx, nz = 0, 0
	local touched: Box? = nil
	for _ = 1, 2 do
		for _, box in self.boxes do
			if box.max.Y > bottomY and box.min.Y < topY then
				local cx = math.clamp(x, box.min.X, box.max.X)
				local cz = math.clamp(z, box.min.Z, box.max.Z)
				local dx, dz = x - cx, z - cz
				local distSq = dx * dx + dz * dz
				if distSq < radius * radius then
					touched = box
					if distSq > 1e-12 then
						local dist = math.sqrt(distSq)
						local push = radius - dist
						x += dx / dist * push
						z += dz / dist * push
						nx += dx / dist
						nz += dz / dist
					else
						-- Centre inside the box footprint: leave through the nearest side.
						local exits = {
							{ box.min.X - radius - x, 0, -1, 0 },
							{ box.max.X + radius - x, 0, 1, 0 },
							{ 0, box.min.Z - radius - z, 0, -1 },
							{ 0, box.max.Z + radius - z, 0, 1 },
						}
						local bestExit = exits[1]
						local bestCost = math.huge
						for _, exit in exits do
							local cost = math.abs(exit[1]) + math.abs(exit[2])
							if cost < bestCost then
								bestCost = cost
								bestExit = exit
							end
						end
						x += bestExit[1]
						z += bestExit[2]
						nx += bestExit[3]
						nz += bestExit[4]
					end
				end
			end
		end
	end
	return Vector3.new(x, center.Y, z), Vector3.new(nx, 0, nz), touched
end

-- True when an upright cylinder at this planar centre overlaps nothing in its vertical span.
function World.isClear(self: World, center: Vector3, radius: number, bottomY: number, topY: number): boolean
	for _, box in self.boxes do
		if box.max.Y > bottomY and box.min.Y < topY then
			local dx = center.X - math.clamp(center.X, box.min.X, box.max.X)
			local dz = center.Z - math.clamp(center.Z, box.min.Z, box.max.Z)
			if dx * dx + dz * dz < radius * radius - EPSILON then
				return false
			end
		end
	end
	return true
end

return World
