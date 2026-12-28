--!strict
-- Pass 3: the blade's visible path and the hit cue. During a cut the sword tip's swept path (Swing.trail, the same
-- ordered poses the hit test swept) is drawn as a thin bright trail that fades through recovery. A contact shows a
-- small impact marker at the contact point and a label naming what was hit: the region and "clean" or "glance", or
-- the arena box that stopped the blade. Each hit is shown once. Every instance is made once and reused, inert, and
-- lives under the local camera; leftovers are removed by name on start.

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("ShearForce")
local Tuning = require(Shared:WaitForChild("Tuning"))
local Swing = require(Shared:WaitForChild("Swing"))
local Damage = require(Shared:WaitForChild("Damage"))
local DuelEdges = require(Shared:WaitForChild("DuelEdges"))

local FOLDER_NAME = "ShearForceStrikeView"
local HIDDEN = CFrame.new(0, -10000, 0)
local MAX_SEGMENTS = 80
local TRAIL_COLOR = Color3.fromRGB(210, 240, 255)
local CLEAN_COLOR = Color3.fromRGB(255, 120, 40)
local GLANCE_COLOR = Color3.fromRGB(255, 230, 90)
local HILT_COLOR = Color3.fromRGB(255, 120, 200) -- Phase 8: the hilt took the contact (no damage), distinct from the rest
local BLOCKED_COLOR = Color3.fromRGB(170, 170, 170)
-- Pass 4 Phase 4: the cut cue per fighter (blade overlay, cut-plane arc, ready flash, an opponent's own short trail) and the
-- item impact cue (a pool of bursts), all made once.
local ARC_POINTS = 8
local CUE_TRAIL = 14
local READY_TIME = 0.3
local READY_COLOR = Color3.fromRGB(140, 255, 170)
local IMPACT_SLOTS = 3
local IMPACT_TIME = 0.4
local IMPACT_COLOR = Color3.fromRGB(110, 190, 255) -- cool blue-white: never the sword's orange
local SHARD_COLOR = ColorSequence.new(Color3.fromRGB(235, 245, 255), Color3.fromRGB(90, 140, 220))
local DUST_COLOR = ColorSequence.new(Color3.fromRGB(190, 170, 140), Color3.fromRGB(150, 135, 110))

local StrikeView = {}
StrikeView.__index = StrikeView

type ImpactSlot = { flash: Part, board: BillboardGui, text: TextLabel, left: number, size: number }

-- One fighter's cut cue (StrikeView.newCue).
export type CutCue = {
	overlay: Part,
	neon: boolean,
	arc: { Part },
	arcShown: number,
	ready: Part,
	readyLeft: number,
	trail: { Part }?,
	tips: { Vector3 },
	trailShown: number,
	phase: string, -- the phase last drawn (a Recovery to Idle step is the ready moment)
	grip: Vector3?, -- the hand's last drawn grip
	cue: DuelEdges.Cue,
	style: DuelEdges.Style,
	input: DuelEdges.CueInput,
}

export type StrikeView = typeof(setmetatable(
	{} :: {
		folder: Folder,
		segments: { Part },
		shown: number,
		marker: Part,
		label: BillboardGui,
		text: TextLabel,
		cueLeft: number,
		seen: number, -- the last hit serial shown
		impacts: { ImpactSlot },
		nextImpact: number,
		anchor: Part, -- where the shared emitters burst
		shards: ParticleEmitter,
		dust: ParticleEmitter,
	},
	StrikeView
))

local function inertPart(name: string, shape: Enum.PartType, size: Vector3, color: Color3, parent: Instance): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Shape = shape
	part.Size = size
	part.Color = color
	part.Material = Enum.Material.Neon
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Transparency = 1
	part.CFrame = HIDDEN
	part.Parent = parent
	return part
end

function StrikeView.new(): StrikeView
	local camera = workspace.CurrentCamera
	local stale = camera:FindFirstChild(FOLDER_NAME)
	if stale then
		stale:Destroy()
	end
	local folder = Instance.new("Folder")
	folder.Name = FOLDER_NAME
	local segments: { Part } = {}
	for index = 1, MAX_SEGMENTS do
		table.insert(segments, inertPart("Trail" .. index, Enum.PartType.Block, Vector3.new(0.08, 0.08, 1), TRAIL_COLOR, folder))
	end
	local marker = inertPart("Impact", Enum.PartType.Ball, Vector3.new(0.5, 0.5, 0.5), CLEAN_COLOR, folder)
	local label = Instance.new("BillboardGui")
	label.Name = "HitLabel"
	label.Size = UDim2.fromOffset(240, 48)
	label.StudsOffsetWorldSpace = Vector3.new(0, 1.2, 0)
	label.AlwaysOnTop = true
	label.Adornee = marker
	label.Enabled = false
	local text = Instance.new("TextLabel")
	text.Size = UDim2.fromScale(1, 1)
	text.BackgroundTransparency = 1
	text.Font = Enum.Font.GothamBold
	text.TextSize = 18
	text.TextColor3 = Color3.new(1, 1, 1)
	text.TextStrokeTransparency = 0.3
	text.Parent = label
	label.Parent = folder
	local impacts: { ImpactSlot } = {}
	for index = 1, IMPACT_SLOTS do
		local flash = inertPart("ItemImpact" .. index, Enum.PartType.Ball, Vector3.new(0.5, 0.5, 0.5), IMPACT_COLOR, folder)
		local board = Instance.new("BillboardGui")
		board.Name = "ItemImpactLabel" .. index
		board.Size = UDim2.fromOffset(240, 32)
		board.StudsOffsetWorldSpace = Vector3.new(0, 1.6, 0)
		board.AlwaysOnTop = true
		board.Adornee = flash
		board.Enabled = false
		local words = Instance.new("TextLabel")
		words.Size = UDim2.fromScale(1, 1)
		words.BackgroundTransparency = 1
		words.Font = Enum.Font.GothamBlack
		words.TextSize = 20
		words.TextColor3 = IMPACT_COLOR
		words.TextStrokeTransparency = 0.3
		words.Parent = board
		board.Parent = folder
		table.insert(impacts, { flash = flash, board = board, text = words, left = 0, size = 1 })
	end
	local anchor = inertPart("ImpactAnchor", Enum.PartType.Ball, Vector3.new(0.2, 0.2, 0.2), IMPACT_COLOR, folder)
	local point = Instance.new("Attachment")
	point.Parent = anchor
	local shards = Instance.new("ParticleEmitter")
	shards.Enabled = false
	shards.Color = SHARD_COLOR
	shards.LightEmission = 0.8
	shards.Size = NumberSequence.new(0.28, 0)
	shards.Lifetime = NumberRange.new(0.3, 0.6)
	shards.Speed = NumberRange.new(8, 20)
	shards.SpreadAngle = Vector2.new(180, 180)
	shards.Acceleration = Vector3.new(0, -30, 0)
	shards.Drag = 2
	shards.Parent = point
	local dust = Instance.new("ParticleEmitter")
	dust.Enabled = false
	dust.Color = DUST_COLOR
	dust.LightEmission = 0
	dust.Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.3), NumberSequenceKeypoint.new(1, 1.1) })
	dust.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.4), NumberSequenceKeypoint.new(1, 1) })
	dust.Lifetime = NumberRange.new(0.4, 0.7)
	dust.Speed = NumberRange.new(2, 6)
	dust.SpreadAngle = Vector2.new(90, 90)
	dust.Acceleration = Vector3.new(0, 1, 0)
	dust.Drag = 3
	dust.Parent = point
	folder.Parent = camera
	return setmetatable({
		folder = folder,
		segments = segments,
		shown = 0,
		marker = marker,
		label = label,
		text = text,
		cueLeft = 0,
		seen = 0,
		impacts = impacts,
		nextImpact = 1,
		anchor = anchor,
		shards = shards,
		dust = dust,
	}, StrikeView)
end

local function hide(part: Part)
	part.Transparency = 1
	part.CFrame = HIDDEN
end

-- The words for a hit: "LEFT ARM · CLEAN", "TORSO · HILT" (too close to the grip), or "BLOCKED · CRATE" (cover).
function StrikeView.describe(hit: Swing.Hit): string
	if hit.region then
		local spaced = string.gsub(hit.region :: string, "(%l)(%u)", "%1 %2")
		return string.upper(spaced) .. "  ·  " .. string.upper(hit.result)
	end
	return "BLOCKED  ·  " .. string.upper(hit.part)
end

-- Phase 3: the damage line under the region ("+2  ·  2/3", "+3  ·  BROKEN", "TARGET DOWN", "no damage: fight over").
function StrikeView.describeDamage(event: Damage.Event): string
	if event.ignored then
		return "no damage: " .. event.ignored
	end
	local status = if event.down
		then "BROKEN  ·  TARGET DOWN"
		elseif event.broke then "BROKEN"
		else string.format("%d/%d", event.after, event.threshold)
	return string.format("+%d  ·  %s", event.dealt, status)
end

-- Show a hit once: the marker at the contact and its label (with the damage it did, if any).
function StrikeView.showHit(self: StrikeView, hit: Swing.Hit, event: Damage.Event?)
	if hit.serial == self.seen then
		return
	end
	self.seen = hit.serial
	local color = if hit.region == nil
		then BLOCKED_COLOR
		elseif hit.result == "hilt" then HILT_COLOR
		elseif hit.result == "clean" then CLEAN_COLOR
		else GLANCE_COLOR
	self.marker.Color = color
	self.marker.Size = if hit.result == "clean" and hit.region then Vector3.new(0.6, 0.6, 0.6) else Vector3.new(0.35, 0.35, 0.35)
	self.marker.CFrame = CFrame.new(hit.point)
	self.marker.Transparency = 0
	self.text.Text = StrikeView.describe(hit) .. (if event then "\n" .. StrikeView.describeDamage(event) else "")
	self.text.TextColor3 = color
	self.label.Enabled = true
	self.cueLeft = Tuning.Strike.CueTime
end

-- Hide the trail and the cue (reset).
function StrikeView.clear(self: StrikeView)
	for index = 1, self.shown do
		hide(self.segments[index])
	end
	self.shown = 0
	hide(self.marker)
	self.label.Enabled = false
	self.cueLeft = 0
	for _, slot in self.impacts do
		slot.left = 0
		hide(slot.flash)
		slot.board.Enabled = false
	end
end

-- The trail of the current (or just finished) cut, fading out through recovery, and the cue's fade.
function StrikeView.update(self: StrikeView, swing: Swing.Swing, dt: number)
	local fade = 1
	if swing.phase == "Recovery" then
		fade = 1 - math.clamp(swing.time / Swing.recoveryTime(swing), 0, 1)
	elseif swing.phase ~= "Active" then
		fade = 0
	end
	local trail = swing.trail
	local count = 0
	if fade > 0 then
		local first = math.max(2, #trail - MAX_SEGMENTS + 1)
		for index = first, #trail do
			local a, b = trail[index - 1], trail[index]
			local length = (b - a).Magnitude
			if length > 1e-3 then
				count += 1
				local segment = self.segments[count]
				segment.Size = Vector3.new(0.08, 0.08, length)
				segment.CFrame = CFrame.lookAt((a + b) * 0.5, b)
				segment.Transparency = 1 - 0.75 * fade
			end
		end
	end
	for index = count + 1, self.shown do
		hide(self.segments[index])
	end
	self.shown = count

	for _, slot in self.impacts do
		if slot.left > 0 then
			slot.left -= dt
			if slot.left <= 0 then
				hide(slot.flash)
				slot.board.Enabled = false
			else
				local u = 1 - slot.left / IMPACT_TIME -- 0 at the burst .. 1 gone
				local size = slot.size * (0.4 + 1.8 * u)
				slot.flash.Size = Vector3.new(size, size, size)
				slot.flash.Transparency = 0.15 + 0.85 * u
				slot.text.TextTransparency = math.clamp(u * 1.6 - 0.6, 0, 1)
			end
		end
	end

	if self.cueLeft > 0 then
		self.cueLeft -= dt
		local share = math.clamp(self.cueLeft / Tuning.Strike.CueTime, 0, 1)
		self.marker.Transparency = 1 - share
		self.text.TextTransparency = 1 - math.min(1, share * 2)
		if self.cueLeft <= 0 then
			hide(self.marker)
			self.label.Enabled = false
		end
	end
end

-- Pass 4 Phase 4: an item's impact, from the server's cue. On a fighter: a blue-white burst with shards and, when `label`
-- names the struck region, "ROCK -> HEAD" over it. On the arena: a small dust puff only. `strength` is
-- DuelEdges.impactStrength.
function StrikeView.showImpact(self: StrikeView, point: Vector3, onFighter: boolean, label: string?, strength: number)
	self.anchor.CFrame = CFrame.new(point)
	if not onFighter then
		self.dust:Emit(math.max(3, math.floor(7 * strength)))
		return
	end
	self.shards:Emit(math.max(6, math.floor(18 * strength)))
	local slot = self.impacts[self.nextImpact]
	self.nextImpact = self.nextImpact % #self.impacts + 1
	slot.left, slot.size = IMPACT_TIME, 0.6 + 0.8 * strength
	slot.flash.CFrame = CFrame.new(point)
	slot.flash.Transparency = 0.15
	slot.text.Text = label or ""
	slot.text.TextTransparency = 0
	slot.board.Enabled = label ~= nil
end

-- ---------------------------------------------------------------------------------------------------------
-- Pass 4 Phase 4: the cut cue. One CutCue per fighter, drawn from that fighter's Swing (the own prediction, or the
-- opponent's replicated state restored into a scratch Swing) and the pose the robot view draws it at.

local function colorOf(rgb: { number }): Color3
	return Color3.fromRGB(rgb[1] :: number, rgb[2] :: number, rgb[3] :: number)
end

function StrikeView.newCue(self: StrikeView, withTrail: boolean): CutCue
	local overlay = inertPart("BladeCue", Enum.PartType.Block, Vector3.new(0.1, 1, 0.08), TRAIL_COLOR, self.folder)
	local arc: { Part } = {}
	for index = 1, ARC_POINTS - 1 do
		table.insert(arc, inertPart("CutPlane" .. index, Enum.PartType.Block, Vector3.new(0.05, 0.05, 1), CLEAN_COLOR, self.folder))
	end
	local ready = inertPart("ReadyFlash", Enum.PartType.Ball, Vector3.new(0.5, 0.5, 0.5), READY_COLOR, self.folder)
	local trail: { Part }? = nil
	if withTrail then
		trail = {}
		for index = 1, CUE_TRAIL - 1 do
			table.insert(
				trail :: { Part },
				inertPart("CueTrail" .. index, Enum.PartType.Block, Vector3.new(0.08, 0.08, 1), TRAIL_COLOR, self.folder)
			)
		end
	end
	return {
		overlay = overlay,
		neon = true,
		arc = arc,
		arcShown = 0,
		ready = ready,
		readyLeft = 0,
		trail = trail,
		tips = {},
		trailShown = 0,
		phase = "Idle",
		grip = nil,
		cue = { phase = "Idle", kind = nil, progress = 0 },
		style = {
			word = "",
			color = { 255, 255, 255 },
			opacity = 0,
			width = 0.08,
			glow = false,
			preview = 0,
			previewWidth = 0,
			pulse = false,
		},
		input = { phase = "Idle", kind = nil, pressTime = 0, time = 0, drawElapsed = 0, drawDuration = 0, locked = true },
	}
end

local function hideCut(cue: CutCue)
	hide(cue.overlay)
	for index = 1, cue.arcShown do
		hide(cue.arc[index])
	end
	cue.arcShown = 0
end

local function hideTrail(cue: CutCue)
	local trail = cue.trail
	if trail then
		for index = 1, cue.trailShown do
			hide(trail[index])
		end
	end
	cue.trailShown = 0
	table.clear(cue.tips)
end

-- Draw one fighter's cut this frame. `cut` is its Swing, `pose` the attack pose (nil when not swinging or not standing),
-- `waist` the body's waist (for the cut-plane arc). Returns the HUD word ("" when free).
function StrikeView.updateCue(cue: CutCue, cut: Swing.Swing, pose: Swing.Pose?, waist: Vector3?, dt: number, now: number): string
	local input = cue.input
	input.phase, input.kind, input.pressTime, input.time = cut.phase, cut.kind, cut.pressTime, cut.time
	input.drawElapsed, input.drawDuration = cut.draw.elapsed, cut.draw.duration
	input.locked = cut.locked -- Phase 7: a Recovery that is not locked is a feint's (its own, shorter length)
	input.interrupted = cut.interrupted -- Phase 9: ...or a rock interruption's (Tuning.Interrupt.Recovery)
	local shape = DuelEdges.swingCue(input, cue.cue)
	local style = DuelEdges.cueStyle(shape, cue.style)

	if DuelEdges.cueReady(cue.phase, shape.phase) and cue.grip ~= nil then
		cue.readyLeft = READY_TIME
		cue.ready.CFrame = CFrame.new(cue.grip :: Vector3)
	end
	cue.phase = shape.phase

	if cue.readyLeft > 0 then
		cue.readyLeft -= dt
		if cue.readyLeft <= 0 then
			hide(cue.ready)
		else
			local u = 1 - cue.readyLeft / READY_TIME
			local size = 0.5 + 1.6 * u
			cue.ready.Size = Vector3.new(size, size, size)
			cue.ready.Transparency = 0.2 + 0.8 * u
		end
	end

	if pose == nil or shape.phase == "Idle" then
		hideCut(cue)
		hideTrail(cue)
		return ""
	end
	cue.grip = pose.grip

	-- The blade overlay: the tint (draw), the bright edge (cut) or the spent grey (recovery), over the cutting part.
	local overlay = cue.overlay
	if style.opacity <= 0.01 then
		hide(overlay)
	else
		local material = if style.glow or shape.phase ~= "Recovery" then Enum.Material.Neon else Enum.Material.SmoothPlastic
		if (material == Enum.Material.Neon) ~= cue.neon then
			cue.neon = material == Enum.Material.Neon
			overlay.Material = material
		end
		local length = math.max((pose.tip - pose.grip).Magnitude - Tuning.Strike.BladeStart, 0.1)
		local start = pose.grip + pose.blade * Tuning.Strike.BladeStart
		local thick = style.width * (if style.glow then 1 else 1.7)
		local opacity = style.opacity
		if style.pulse then
			opacity *= 0.75 + 0.25 * math.sin(now * 18)
		end
		local edgeShift = if style.glow then pose.edge * 0.06 else Vector3.zero
		overlay.Size = Vector3.new(thick, length, thick * 0.7)
		overlay.CFrame = CFrame.fromMatrix(start + pose.blade * (length * 0.5) + edgeShift, pose.edge, pose.blade)
		overlay.Color = colorOf(style.color)
		overlay.Transparency = 1 - opacity
	end

	-- The cut plane: the arc the blade is about to sweep, from where it is now to the end angle.
	local count = 0
	if style.preview > 0.01 and waist ~= nil then
		local timing = Swing.timing((cut.kind or "Quick") :: Swing.Kind)
		local from = cut:angleAndWeight()
		local roll = cut:roll() -- the plane the swing itself is on (it rolls over through a committed draw)
		local previous: Vector3? = nil
		local color = colorOf(style.color)
		for index = 0, ARC_POINTS - 1 do
			local angle = from + (timing.EndAngle - from) * (index / (ARC_POINTS - 1))
			local swept = if pose ~= nil and pose.elbow ~= nil
				then Swing.combatPoseAt(waist, cut.aim, roll, angle, pose.shoulder)
				else Swing.poseAt(waist, cut.aim, roll, angle, 1)
			local tip = swept.tip
			if previous ~= nil then
				local length = (tip - previous).Magnitude
				if length > 1e-3 then
					count += 1
					local segment = cue.arc[count]
					segment.Size = Vector3.new(style.previewWidth, style.previewWidth, length)
					segment.CFrame = CFrame.lookAt((previous + tip) * 0.5, tip)
					segment.Color = color
					segment.Transparency = 1 - 0.85 * style.preview
				end
			end
			previous = tip
		end
	end
	for index = count + 1, cue.arcShown do
		hide(cue.arc[index])
	end
	cue.arcShown = count

	-- An opponent's trail (the own one is the authoritative Swing.trail drawn by update): the tip's recent positions.
	local trail = cue.trail
	if trail ~= nil then
		if shape.phase == "Active" then
			local tips = cue.tips
			if #tips >= CUE_TRAIL then
				table.remove(tips, 1)
			end
			table.insert(tips, pose.tip)
		end
		local fade = if shape.phase == "Active" then 1 elseif shape.phase == "Recovery" then 1 - shape.progress else 0
		local shown = 0
		if fade > 0 then
			for index = 2, #cue.tips do
				local a, b = cue.tips[index - 1], cue.tips[index]
				local length = (b - a).Magnitude
				if length > 1e-3 then
					shown += 1
					local segment = trail[shown]
					segment.Size = Vector3.new(0.08, 0.08, length)
					segment.CFrame = CFrame.lookAt((a + b) * 0.5, b)
					segment.Transparency = 1 - 0.75 * fade
				end
			end
		elseif #cue.tips > 0 then
			table.clear(cue.tips)
		end
		for index = shown + 1, cue.trailShown do
			hide(trail[index])
		end
		cue.trailShown = shown
	end
	return style.word
end

-- Hide a fighter's cut cue (a slot reset or a departure).
function StrikeView.clearCue(cue: CutCue)
	hideCut(cue)
	hideTrail(cue)
	hide(cue.ready)
	cue.readyLeft, cue.phase, cue.grip = 0, "Idle", nil
end

function StrikeView.destroy(self: StrikeView)
	self.folder:Destroy()
end

return StrikeView
