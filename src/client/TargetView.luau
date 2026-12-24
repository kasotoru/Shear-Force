--!strict
-- Pass 3: draws the practice robot. One part per PracticeTarget box, placed and sized exactly as the box Strike tests
-- the blade against, so what is seen is what is hit. Every part is anchored and inert (no collision, queries or
-- touches): the target is not part of the movement World. Each part carries its region as the ShearForceRegion
-- attribute. A hit flashes its region's parts briefly (orange for clean, yellow for a glance) and throws sparks.
--
-- Phase 3 damage (from Damage.luau, read by sync every frame):
--   damaged  the region's parts scorch toward dark corroded metal with its damage share
--   broken   its parts are shed as debris that tumbles to the floor and fades (DebrisTime); the part itself is hidden
--   down     head or torso lost: what is left goes grey and the visor goes dark
-- A board over the head lists the six regions. restore() undoes all of it (R). Client-local, like the robot;
-- leftovers of an earlier copy are removed by name on start.

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("ShearForce")
local Tuning = require(Shared:WaitForChild("Tuning"))
local PracticeTarget = require(Shared:WaitForChild("PracticeTarget"))
local Damage = require(Shared:WaitForChild("Damage"))

local MODEL_NAME = "ShearForcePracticeTarget"
local BODY_COLOR = Color3.fromRGB(150, 140, 130)
local LIMB_COLOR = Color3.fromRGB(110, 100, 95)
local ACCENT_LEFT = Color3.fromRGB(70, 140, 220)
local ACCENT_RIGHT = Color3.fromRGB(230, 120, 60)
local CLEAN_COLOR = Color3.fromRGB(255, 120, 40)
local GLANCE_COLOR = Color3.fromRGB(255, 230, 90)
local SCORCH_COLOR = Color3.fromRGB(45, 38, 34)
local DOWN_COLOR = Color3.fromRGB(85, 85, 88)
local VISOR_ON = Color3.fromRGB(255, 70, 70)
local VISOR_OFF = Color3.fromRGB(30, 20, 20)
local FLASH_TIME = 0.35
local GRAVITY = 60 -- studs/s^2 for the debris (a heavy, quick fall)
local FADE_TIME = 0.6 -- the last part of DebrisTime: debris fades out
-- Where a region's break sparks burst: its root part.
local ROOT_PART = {
	Head = "Head",
	Torso = "Torso",
	LeftArm = "LeftUpperArm",
	RightArm = "RightUpperArm",
	LeftLeg = "LeftThigh",
	RightLeg = "RightThigh",
}

local TargetView = {}
TargetView.__index = TargetView

type Debris = {
	part: Part,
	velocity: Vector3,
	spin: Vector3, -- radians per second about world axes
	rest: number, -- floor height of the part's centre when lying
	age: number,
	resting: boolean,
}

export type TargetView = typeof(setmetatable(
	{} :: {
		target: PracticeTarget.Target,
		model: Model,
		parts: { [string]: Part },
		home: { [string]: CFrame },
		base: { [string]: Color3 },
		tint: { [string]: Color3 }, -- the base colour after damage: what a flash fades back to
		visor: Part,
		board: TextLabel,
		sparks: ParticleEmitter,
		sparkPoint: Attachment,
		broken: { [string]: boolean }, -- regions already shed (a break is drawn once)
		down: boolean,
		debris: { Debris },
		flashRegion: string?,
		flashColor: Color3,
		flashLeft: number,
	},
	TargetView
))

local function colorFor(name: string): Color3
	if string.find(name, "Arm", 1, true) or string.find(name, "Hand", 1, true) then
		return if string.sub(name, 1, 4) == "Left" then ACCENT_LEFT else ACCENT_RIGHT
	end
	if name == "Torso" or name == "Head" then
		return BODY_COLOR
	end
	return LIMB_COLOR
end

local function inert(part: BasePart)
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
end

function TargetView.new(target: PracticeTarget.Target): TargetView
	local stale = workspace:FindFirstChild(MODEL_NAME)
	if stale then
		stale:Destroy()
	end
	local model = Instance.new("Model")
	model.Name = MODEL_NAME
	local parts: { [string]: Part } = {}
	local home: { [string]: CFrame } = {}
	local base: { [string]: Color3 } = {}
	local tint: { [string]: Color3 } = {}
	for _, box in target.boxes do
		local part = Instance.new("Part")
		part.Name = box.name
		part.Size = box.half * 2
		part.CFrame = CFrame.fromMatrix(box.center, box.right, box.up, box.back)
		part.Color = colorFor(box.name)
		part.Material = Enum.Material.SmoothPlastic
		inert(part)
		part:SetAttribute("ShearForceRegion", box.region)
		part.Parent = model
		parts[box.name] = part
		home[box.name] = part.CFrame
		base[box.name] = part.Color
		tint[box.name] = part.Color
	end
	-- A visor so the front reads (decoration only, not a hit volume).
	local head = target.byName.Head
	local visor = Instance.new("Part")
	visor.Name = "Visor"
	visor.Size = Vector3.new(Tuning.Rig.HeadSize.X * 0.8, 0.25, 0.1)
	visor.CFrame = CFrame.fromMatrix(head.center - head.back * (head.half.Z + 0.03) + head.up * 0.1, head.right, head.up, head.back)
	visor.Color = VISOR_ON
	visor.Material = Enum.Material.Neon
	inert(visor)
	visor.Parent = model
	-- Sparks: one emitter, moved to each contact and burst there.
	local anchor = Instance.new("Part")
	anchor.Name = "SparkAnchor"
	anchor.Size = Vector3.new(0.1, 0.1, 0.1)
	anchor.Transparency = 1
	anchor.CFrame = CFrame.new(target.position)
	inert(anchor)
	anchor.Parent = model
	local sparkPoint = Instance.new("Attachment")
	sparkPoint.Parent = anchor
	local sparks = Instance.new("ParticleEmitter")
	sparks.Enabled = false
	sparks.Color = ColorSequence.new(Color3.fromRGB(255, 220, 120), Color3.fromRGB(255, 90, 20))
	sparks.LightEmission = 1
	sparks.Size = NumberSequence.new(0.12, 0)
	sparks.Lifetime = NumberRange.new(0.25, 0.55)
	sparks.Speed = NumberRange.new(10, 22)
	sparks.SpreadAngle = Vector2.new(180, 180)
	sparks.Acceleration = Vector3.new(0, -40, 0)
	sparks.Drag = 3
	sparks.Parent = sparkPoint
	-- The status board over the head (adorned to the head's home position, so it stays when the head is shed).
	local boardAnchor = Instance.new("Part")
	boardAnchor.Name = "BoardAnchor"
	boardAnchor.Size = Vector3.new(0.1, 0.1, 0.1)
	boardAnchor.Transparency = 1
	boardAnchor.CFrame = CFrame.new(head.center + Vector3.new(0, head.half.Y + 1.6, 0))
	inert(boardAnchor)
	boardAnchor.Parent = model
	local boardGui = Instance.new("BillboardGui")
	boardGui.Name = "DamageBoard"
	boardGui.Size = UDim2.fromOffset(230, 110)
	boardGui.Adornee = boardAnchor
	boardGui.MaxDistance = 80
	local board = Instance.new("TextLabel")
	board.Size = UDim2.fromScale(1, 1)
	board.BackgroundTransparency = 0.45
	board.BackgroundColor3 = Color3.fromRGB(20, 20, 24)
	board.Font = Enum.Font.Code
	board.TextSize = 14
	board.TextColor3 = Color3.new(1, 1, 1)
	board.TextXAlignment = Enum.TextXAlignment.Left
	board.Text = ""
	board.Parent = boardGui
	boardGui.Parent = boardAnchor
	model.Parent = workspace
	return setmetatable({
		target = target,
		model = model,
		parts = parts,
		home = home,
		base = base,
		tint = tint,
		visor = visor,
		board = board,
		sparks = sparks,
		sparkPoint = sparkPoint,
		broken = {} :: { [string]: boolean },
		down = false,
		debris = {} :: { Debris },
		flashRegion = nil :: string?,
		flashColor = CLEAN_COLOR,
		flashLeft = 0,
	}, TargetView)
end

-- Flash a region's parts for a hit ("clean" or "glance"), with a burst of sparks at the contact.
function TargetView.flash(self: TargetView, region: string, result: string, point: Vector3?)
	self:clear()
	self.flashRegion = region
	self.flashColor = if result == "clean" then CLEAN_COLOR else GLANCE_COLOR
	self.flashLeft = FLASH_TIME
	if point then
		self.sparkPoint.WorldPosition = point
		self.sparks:Emit(if result == "clean" then 28 else 10)
	end
end

-- Every part back to its (damaged) colour; ends a flash.
function TargetView.clear(self: TargetView)
	for name, part in self.parts do
		part.Color = self.tint[name]
	end
	self.flashRegion = nil
	self.flashLeft = 0
end

-- Shed every part of `region` as debris and hide the originals.
function TargetView._shed(self: TargetView, region: string)
	local centre = self.target.position + Vector3.new(0, Tuning.Rig.HipHeight, 0)
	local floorY = self.target.position.Y
	for name, part in self.parts do
		if PracticeTarget.REGION_OF[name] == region then
			local piece = part:Clone()
			piece.Name = name .. "Debris"
			piece.Color = self.tint[name]
			piece.Parent = self.model
			local out = part.Position - centre
			out = Vector3.new(out.X, 0, out.Z)
			out = if out.Magnitude > 1e-3 then out.Unit else -self.target.facing
			local size = part.Size
			table.insert(self.debris, {
				part = piece,
				velocity = out * 6 + Vector3.new(0, 7, 0),
				spin = Vector3.new(math.random() - 0.5, math.random() - 0.5, math.random() - 0.5) * 14,
				rest = floorY + math.min(size.X, size.Y, size.Z) * 0.5,
				age = 0,
				resting = false,
			})
			part.Transparency = 1
		end
	end
	local root = (ROOT_PART :: any)[region]
	if root and self.parts[root] then
		self.sparkPoint.WorldPosition = self.home[root].Position
		self.sparks:Emit(60)
	end
end

-- Show the damage state: scorch, sheds, down, and the board. Cheap and idempotent: call every frame.
function TargetView.sync(self: TargetView, damage: Damage.Damage)
	for name, part in self.parts do
		local region = PracticeTarget.REGION_OF[name]
		local state = damage.regions[region]
		local share = state.damage / state.threshold
		local color = self.base[name]:Lerp(SCORCH_COLOR, 0.6 * share)
		if damage.down and not state.broken then
			color = color:Lerp(DOWN_COLOR, 0.7)
		end
		self.tint[name] = color
		if self.flashRegion ~= region then
			part.Color = color
		end
		part.Material = if share > 0 then Enum.Material.CorrodedMetal else Enum.Material.SmoothPlastic
	end
	for _, id in PracticeTarget.REGIONS do
		if damage.regions[id].broken and not self.broken[id] then
			self.broken[id] = true
			self:_shed(id)
		end
	end
	if damage.down ~= self.down then
		self.down = damage.down
		self.visor.Color = if damage.down then VISOR_OFF else VISOR_ON
		self.visor.Material = if damage.down then Enum.Material.SmoothPlastic else Enum.Material.Neon
		self.visor.Transparency = if damage.regions.Head.broken then 1 else 0
	end
	local lines = {}
	for _, id in PracticeTarget.REGIONS do
		local state = damage.regions[id]
		local bar = string.rep("#", state.damage) .. string.rep(".", state.threshold - state.damage)
		table.insert(lines, string.format("%-9s [%s]%s", id, bar, if state.broken then " BROKEN" else ""))
	end
	if damage.down then
		table.insert(lines, "DOWN (" .. tostring(damage.downBy) .. ")  R resets")
	end
	self.board.Text = table.concat(lines, "\n")
	self.board.TextColor3 = if damage.down then Color3.fromRGB(255, 120, 100) else Color3.new(1, 1, 1)
end

-- Everything as built: parts back in place, debris gone, visor on (R).
function TargetView.restore(self: TargetView)
	for _, piece in self.debris do
		piece.part:Destroy()
	end
	table.clear(self.debris)
	for name, part in self.parts do
		part.CFrame = self.home[name]
		part.Transparency = 0
		part.Material = Enum.Material.SmoothPlastic
		self.tint[name] = self.base[name]
	end
	table.clear(self.broken)
	self.down = false
	self.visor.Color = VISOR_ON
	self.visor.Material = Enum.Material.Neon
	self.visor.Transparency = 0
	self:clear()
end

function TargetView.update(self: TargetView, dt: number)
	-- Debris: a ballistic tumble to the floor, a short rest, then a fade.
	local keep = 1
	local life = Tuning.Damage.DebrisTime
	for index = 1, #self.debris do
		local piece = self.debris[index]
		piece.age += dt
		if not piece.resting then
			piece.velocity += Vector3.new(0, -GRAVITY * dt, 0)
			local cf = piece.part.CFrame
			local spin = piece.spin * dt
			local position = cf.Position + piece.velocity * dt
			if position.Y <= piece.rest then
				position = Vector3.new(position.X, piece.rest, position.Z)
				piece.resting = true
			end
			piece.part.CFrame = CFrame.new(position) * CFrame.fromEulerAnglesXYZ(spin.X, spin.Y, spin.Z) * cf.Rotation
		end
		if piece.age > life - FADE_TIME then
			piece.part.Transparency = math.clamp((piece.age - (life - FADE_TIME)) / FADE_TIME, 0, 1)
		end
		if piece.age >= life then
			piece.part:Destroy()
		else
			self.debris[keep] = piece
			keep += 1
		end
	end
	for index = #self.debris, keep, -1 do
		self.debris[index] = nil
	end

	local region = self.flashRegion
	if region == nil then
		return
	end
	self.flashLeft -= dt
	if self.flashLeft <= 0 then
		self:clear()
		return
	end
	local share = self.flashLeft / FLASH_TIME
	for name, part in self.parts do
		if PracticeTarget.REGION_OF[name] == region then
			part.Color = self.tint[name]:Lerp(self.flashColor, share)
		end
	end
end

function TargetView.destroy(self: TargetView)
	self.model:Destroy()
end

return TargetView
