-- Offline stand-in for Roblox's Vector3, covering only the members src/shared uses:
-- new, zero, X/Y/Z, Magnitude, Unit, Dot, Cross, Lerp, + - * / unary minus, ==, tostring.
-- Evidence from tests that run on this shim is SCRIPT-RUNTIME (offline), not Roblox engine evidence.

local Vector3 = {}
local meta = {}

local function new(x: number?, y: number?, z: number?)
	return setmetatable({ X = x or 0, Y = y or 0, Z = z or 0 }, meta)
end

local methods = {}

function methods.Dot(a, b)
	return a.X * b.X + a.Y * b.Y + a.Z * b.Z
end

function methods.Cross(a, b)
	return new(a.Y * b.Z - a.Z * b.Y, a.Z * b.X - a.X * b.Z, a.X * b.Y - a.Y * b.X)
end

function methods.Lerp(a, b, t)
	return new(a.X + (b.X - a.X) * t, a.Y + (b.Y - a.Y) * t, a.Z + (b.Z - a.Z) * t)
end

meta.__index = function(v, key)
	if key == "Magnitude" then
		return math.sqrt(v.X * v.X + v.Y * v.Y + v.Z * v.Z)
	elseif key == "Unit" then
		local m = math.sqrt(v.X * v.X + v.Y * v.Y + v.Z * v.Z)
		return new(v.X / m, v.Y / m, v.Z / m) -- NaN for zero, as in Roblox
	end
	local method = methods[key]
	if method == nil then
		error("Vector3 shim has no member " .. tostring(key), 2)
	end
	return method
end

meta.__newindex = function()
	error("Vector3 is immutable", 2)
end

meta.__add = function(a, b)
	return new(a.X + b.X, a.Y + b.Y, a.Z + b.Z)
end

meta.__sub = function(a, b)
	return new(a.X - b.X, a.Y - b.Y, a.Z - b.Z)
end

meta.__mul = function(a, b)
	if type(a) == "number" then
		return new(a * b.X, a * b.Y, a * b.Z)
	elseif type(b) == "number" then
		return new(a.X * b, a.Y * b, a.Z * b)
	end
	return new(a.X * b.X, a.Y * b.Y, a.Z * b.Z)
end

meta.__div = function(a, b)
	if type(b) == "number" then
		return new(a.X / b, a.Y / b, a.Z / b)
	end
	return new(a.X / b.X, a.Y / b.Y, a.Z / b.Z)
end

meta.__unm = function(a)
	return new(-a.X, -a.Y, -a.Z)
end

meta.__eq = function(a, b)
	return a.X == b.X and a.Y == b.Y and a.Z == b.Z
end

meta.__tostring = function(v)
	return string.format("%.3f, %.3f, %.3f", v.X, v.Y, v.Z)
end

Vector3.new = new
Vector3.zero = new(0, 0, 0)
Vector3.one = new(1, 1, 1)
Vector3.xAxis = new(1, 0, 0)
Vector3.yAxis = new(0, 1, 0)
Vector3.zAxis = new(0, 0, 1)

return Vector3
