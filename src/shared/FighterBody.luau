--!strict
-- Pass 4 Phase 3: a fighter's six live hit regions, built from its authoritative state. The server resolves sword
-- contact against exactly these boxes (Strike), the same oriented boxes PracticeTarget builds for the stationary
-- practice target (same names, same region of each part, same sizes from Tuning.Rig), but posed like RobotView poses
-- the visible robot: the stance frame (Legs), torso tilt, bank, twist and waist/neck posture, the relaxed or swinging
-- arms (ArmChain, Swing.Pose) and the kinematic fall (a rotation about the fall pivot). Pure Luau plus Vector3.
--
-- A broken region's boxes are omitted (Options.broken), so they stop intercepting cuts.
--
-- Approximations against what a client draws (it smooths and animates; the server must not):
--   * the lean the torso tilts to is the simulation's lean plus the push-off lean computed straight from acceleration and
--     velocity (RobotView low-passes both);
--   * both arms are the relaxed rest arm (no running pump or balance reach); the holding arm follows the swing pose
--     (grip, blade-side hand, elbow IK toward the hint) with the carry-to-swing blend linear in position and
--     normalized-linear in the hand's axes (RobotView slerps);
--   * a fallen fighter is the kinematic fall pose (RobotView drives the visible body with a ragdoll while Fallen) and a
--     getting-up fighter is the kinematic get-up pose (no blend from where the ragdoll lay);

local Tuning = require(script.Parent.Tuning)
local ArmChain = require(script.Parent.ArmChain)
local ArmBalance = require(script.Parent.ArmBalance)
local Legs = require(script.Parent.Legs)
local Posture = require(script.Parent.Posture)
local PracticeTarget = require(script.Parent.PracticeTarget)
local Controller = require(script.Parent.Controller)
local Swing = require(script.Parent.Swing)

local Rig = Tuning.Rig
local UP = Vector3.new(0, 1, 0)

local FighterBody = {}

export type Box = PracticeTarget.Box

export type Options = {
	posture: Posture.State?, -- the head and torso posture (a fresh, neutral one when omitted)
	swing: Swing.Pose?, -- the attack pose while swinging (Swing.pose), else nil
	broken: { [string]: boolean }?, -- Pass 4 Task 1: broken regions (DuelInjury.broken); their boxes are omitted
}

-- ---------------------------------------------------------------------------------------------------------
-- A rigid transform as columns (like a CFrame without the library): position and the three axes.

type Frame = { p: Vector3, x: Vector3, y: Vector3, z: Vector3 }

local function frame(p: Vector3, x: Vector3, y: Vector3, z: Vector3): Frame
	return { p = p, x = x, y = y, z = z }
end

local function rotate(f: Frame, v: Vector3): Vector3
	return f.x * v.X + f.y * v.Y + f.z * v.Z
end

local function toWorld(f: Frame, v: Vector3): Vector3
	return f.p + rotate(f, v)
end

local function multiply(a: Frame, b: Frame): Frame
	return frame(toWorld(a, b.p), rotate(a, b.x), rotate(a, b.y), rotate(a, b.z))
end

local function translation(v: Vector3): Frame
	return frame(v, Vector3.new(1, 0, 0), Vector3.new(0, 1, 0), Vector3.new(0, 0, 1))
end

local function axisAngle(axis: Vector3, angle: number): Frame
	local k = axis.Unit
	local c, s = math.cos(angle), math.sin(angle)
	local function turn(v: Vector3): Vector3
		return v * c + k:Cross(v) * s + k * (k:Dot(v) * (1 - c))
	end
	return frame(Vector3.zero, turn(Vector3.new(1, 0, 0)), turn(Vector3.new(0, 1, 0)), turn(Vector3.new(0, 0, 1)))
end

-- CFrame.Angles(rx, ry, rz): Rx * Ry * Rz.
local function angles(rx: number, ry: number, rz: number): Frame
	local result = axisAngle(Vector3.new(1, 0, 0), rx)
	if ry ~= 0 then
		result = multiply(result, axisAngle(Vector3.new(0, 1, 0), ry))
	end
	if rz ~= 0 then
		result = multiply(result, axisAngle(Vector3.new(0, 0, 1), rz))
	end
	return result
end

-- CFrame.lookAt's rotation for a planar `facing` (-Z along it, +Y up).
local function heading(facing: Vector3): Frame
	local forward = Vector3.new(facing.X, 0, facing.Z)
	forward = if forward.Magnitude > 1e-6 then forward.Unit else Vector3.new(0, 0, -1)
	return frame(Vector3.zero, forward:Cross(UP), UP, -forward)
end

local function translate(f: Frame, by: Vector3): Frame
	return frame(f.p + by, f.x, f.y, f.z)
end

local function boxOf(name: string, center: Vector3, f: Frame, half: Vector3): Box
	return PracticeTarget.box(name, PracticeTarget.REGION_OF[name], center, f.x, f.y, half)
end

-- ---------------------------------------------------------------------------------------------------------

local function rest(): ArmChain.ArmPose
	return ArmBalance.restArm()
end

-- The torso lean RobotView tilts to: the simulation's lean plus the push-off lean (acceleration and the run lean, and
-- the forward tip of a backpedal).
function FighterBody.leanOf(state: Controller.State): Vector3
	local footing = Tuning.Footing
	local goal = state.accel * footing.PushOffLean + state.velocity * (footing.RunLean / Tuning.Movement.SprintSpeed)
	local facing = state.facing
	local backSpeed = math.max(0, -state.velocity:Dot(facing))
	local backPush = math.max(0, -state.accel:Dot(facing))
	if backSpeed > 0.5 or (backPush > 1 and state.velocity:Dot(facing) < 0.5) then
		local along = goal:Dot(facing)
		local forward = footing.BackpedalLean * math.clamp(backSpeed / Tuning.Movement.WalkSpeed, 0, 1)
			+ footing.BackStartLean * math.clamp(backPush / Tuning.Movement.Acceleration, 0, 1)
		goal += facing * (math.max(0, -along) + forward)
	end
	return state.lean + goal
end

type Pose = {
	lean: Vector3?, -- nil: derive it (upright)
	tilt: number?,
	tiltAxis: Vector3?,
	crouch: number?,
	posture: Posture.State,
	feet: { Vector3 }?,
	banking: boolean, -- whether bank and twist apply (upright and stumbling only)
	swing: Swing.Pose?,
}

-- The upright body's frames for a body at `base`: the pelvis height and yaw, the torso, and the head's twist.
local function torsoFrame(state: Controller.State, base: Vector3, pose: Pose): (Vector3, Frame, Frame, number, number)
	local facing = state.facing
	local right = Legs.right(facing)
	local lean = pose.lean or FighterBody.leanOf(state)
	local leanMagnitude = lean.Magnitude
	local tiltAxis = if leanMagnitude > 1e-4 then UP:Cross(lean.Unit) else right
	local tilt = math.min(leanMagnitude * Tuning.Balance.TorsoPitchPerLean, 1.2)
	local crouch = Rig.StumbleCrouch * state.stumbleBlend
	if pose.lean == nil then
		crouch += state.crouch
	end
	tiltAxis = pose.tiltAxis or tiltAxis
	tilt = pose.tilt or tilt
	crouch = pose.crouch or crouch
	local pelvisPos = base + UP * (Rig.HipHeight - crouch)
	local yaw = heading(facing)
	local bank, twist, headTwist = 0, 0, 0
	if pose.banking then
		local movement = Tuning.Movement
		bank = state.bank
		twist = math.clamp(state.turnRate * movement.TorsoTwistPerTurnRate, -movement.TwistMax, movement.TwistMax)
		headTwist = math.clamp(state.turnRate * movement.HeadTwistPerTurnRate, -movement.TwistMax, movement.TwistMax)
	end
	local waist = pelvisPos + UP * (Rig.PelvisSize.Y * 0.5)
	local upper = multiply(multiply(multiply(translation(waist), axisAngle(tiltAxis, tilt)), yaw), angles(0, 0, bank))
	local posture = pose.posture
	local torso = multiply(
		multiply(upper, angles(-posture.waistPitch, twist + posture.waistYaw, 0)),
		translation(Vector3.new(0, Rig.TorsoSize.Y * 0.5, 0))
	)
	return pelvisPos, yaw, torso, headTwist, crouch
end

-- The combat waist stops following the aim past this many radians off the facing and is square again straight behind.
local WAIST_UNWIND_FROM = 2.0

-- The posture the combat torso takes for a swing aimed along `forward` at `pitch` (the swing's own aim, which every
-- machine has exactly): Posture.goal, never the time-smoothed state. Posture.goal turns the waist to the side the aim
-- is on, which alone would swing it from one limit to the other (and the holding shoulder and sword with it) as the aim
-- crosses straight behind, so the waist eases back to square there.
function FighterBody.combatPosture(state: Controller.State, forward: Vector3, pitch: number): Posture.State
	local aimYaw = math.atan2(-forward.X, -forward.Z)
	local facingYaw = math.atan2(-state.facing.X, -state.facing.Z)
	local relative = Posture.wrap(aimYaw - facingYaw)
	local posture = Posture.goal(relative, pitch, state.stumbleBlend)
	local u = math.clamp((math.abs(relative) - WAIST_UNWIND_FROM) / (math.pi - WAIST_UNWIND_FROM), 0, 1)
	posture.waistYaw *= 1 - u * u * (3 - 2 * u)
	return posture
end

-- `posture` with its waist blended toward the combat posture by the swing's weight (the head keeps its own).
function FighterBody.blendPosture(posture: Posture.State, combat: Posture.State, weight: number): Posture.State
	local w = math.clamp(weight, 0, 1)
	return {
		neckYaw = posture.neckYaw,
		neckPitch = posture.neckPitch,
		waistYaw = posture.waistYaw + (combat.waistYaw - posture.waistYaw) * w,
		waistPitch = posture.waistPitch + (combat.waistPitch - posture.waistPitch) * w,
	}
end

-- The posed shoulder of the holding arm (`side` +1 right, -1 left) while a swing aimed by `aim` is up, on the same
-- torso frame the hit boxes use. A pure function of replicated state and the swing's aim.
function FighterBody.combatShoulder(state: Controller.State, aim: { forward: Vector3, pitch: number }, side: number): Vector3
	local _, _, torso = torsoFrame(state, state.position, {
		lean = nil,
		tilt = nil,
		tiltAxis = nil,
		crouch = nil,
		posture = FighterBody.combatPosture(state, aim.forward, aim.pitch),
		feet = nil,
		banking = true,
		swing = nil,
	})
	return toWorld(torso, ArmChain.shoulderPosition(if side < 0 then -1 else 1))
end

-- RobotView's uprightPose, as oriented boxes, for a body at `base`.
local function uprightBoxes(state: Controller.State, base: Vector3, pose: Pose): { Box }
	local facing = state.facing
	local posture = pose.posture
	local swingPose = pose.swing
	if swingPose ~= nil then
		-- At full weight the torso is the combat torso, so the holding shoulder is exactly the swept one.
		posture = FighterBody.blendPosture(posture, FighterBody.combatPosture(state, swingPose.forward, swingPose.pitch), swingPose.weight)
	end
	local framed = table.clone(pose)
	framed.posture = posture
	local pelvisPos, yaw, torso, headTwist, crouch = torsoFrame(state, base, framed)
	local head = multiply(
		multiply(
			multiply(torso, translation(Vector3.new(0, Rig.TorsoSize.Y * 0.5, 0))),
			angles(-posture.neckPitch, headTwist + posture.neckYaw, 0)
		),
		translation(Vector3.new(0, Rig.HeadSize.Y * 0.5 + 0.05, 0))
	)
	local boxes: { Box } = {}
	table.insert(boxes, boxOf("Pelvis", pelvisPos, yaw, Rig.PelvisSize * 0.5))
	table.insert(boxes, boxOf("Torso", torso.p, torso, Rig.TorsoSize * 0.5))
	table.insert(boxes, boxOf("Head", head.p, head, Rig.HeadSize * 0.5))

	local thick = Rig.ArmThickness
	local swing = pose.swing
	for _, sideSign in { -1, 1 } do
		local side = if sideSign < 0 then "Left" else "Right"
		local chain = ArmChain.solve(sideSign, rest())
		local shoulder = toWorld(torso, chain.shoulder)
		local elbow = toWorld(torso, chain.elbow)
		local wrist = toWorld(torso, chain.wrist)
		local hand = multiply(torso, frame(chain.hand.position, chain.hand.rotation.x, chain.hand.rotation.y, chain.hand.rotation.z))
		local reference = facing
		if swing ~= nil and (if swing.side < 0 then -1 else 1) == sideSign then
			-- RobotView.applySwing: the hand is put on the solved pose (Swing.solve from the combat shoulder; blended
			-- from the carry grip by the weight), the elbow solved from the torso's shoulder to the wrist.
			local resolved = if swing.elbow then swing else Swing.solve(swing, FighterBody.combatShoulder(state, swing, sideSign))
			local w = math.clamp(swing.weight, 0, 1)
			local offset = Tuning.Arm.GripOffset
			offset = if sideSign < 0 then Vector3.new(-offset.X, offset.Y, offset.Z) else offset
			local carryGrip = toWorld(hand, offset)
			local gx = hand.x:Lerp(resolved.handRight, w)
			local gy = hand.y:Lerp(resolved.handUp, w)
			gy = if gy.Magnitude > 1e-6 then gy.Unit else hand.y
			gx = gx - gy * gx:Dot(gy)
			gx = if gx.Magnitude > 1e-6 then gx.Unit else hand.x
			local gz = gx:Cross(gy)
			local grip = carryGrip:Lerp(resolved.grip, w)
			local blended = frame(grip - (gx * offset.X + gy * offset.Y + gz * offset.Z), gx, gy, gz)
			hand = blended
			wrist = hand.p + hand.y * (Rig.HandSize.Y * 0.5)
			local pole = Swing.elbowPole(swing.forward, swing.side, shoulder, wrist)
			local ikElbow, _, reachedWrist = ArmChain.reachTo(shoulder, wrist, pole)
			-- Part way into the carry blend a wrist can lie out of reach: the hand comes in with it.
			hand = translate(hand, reachedWrist - wrist)
			wrist = reachedWrist
			elbow = elbow:Lerp(ikElbow, w)
			reference = swing.forward
		end
		table.insert(boxes, PracticeTarget.segmentBox(side .. "UpperArm", shoulder, elbow, thick, reference))
		table.insert(boxes, PracticeTarget.segmentBox(side .. "ForeArm", elbow, wrist, thick, reference))
		table.insert(boxes, boxOf(side .. "Hand", hand.p, hand, Rig.HandSize * 0.5))
	end

	for index, sideSign in { -1, 1 } do
		local side = if sideSign < 0 then "Left" else "Right"
		local foot = state.feet[index]
		local sole = if pose.feet then pose.feet[index] else foot.position
		local hip = Legs.hipJoint(base, facing, sideSign, crouch)
		local footFacing = if pose.banking then foot.facing else facing
		local leg = Legs.solve(hip, sole, facing, footFacing, sideSign)
		table.insert(boxes, PracticeTarget.segmentBox(side .. "Thigh", hip, leg.knee, Rig.LegThickness, facing))
		table.insert(boxes, PracticeTarget.segmentBox(side .. "Shin", leg.knee, leg.ankle, Rig.LegThickness, facing))
		local flat = Vector3.new(footFacing.X, 0, footFacing.Z)
		local forward = if flat.Magnitude > 1e-6 then flat.Unit else facing
		local center = leg.sole + UP * (Rig.FootSize.Y * 0.5) + forward * Rig.FootForward
		table.insert(boxes, boxOf(side .. "Foot", center, heading(forward), Rig.FootSize * 0.5))
	end
	return boxes
end

-- RobotView.kinematicFallPose: the upright pose at the fall's support point, rotated down about it.
local function fallBoxes(state: Controller.State, posture: Posture.State): { Box }
	local fall = state.fall :: Controller.FallState
	local base: Vector3
	local direction: Vector3
	local angle: number
	local blend = 0
	if state.mode == "Fallen" then
		base, direction, angle = fall.pivot, fall.direction, fall.angle
	else
		local getUp = state.getUp :: Controller.GetUpState
		local u = math.clamp(getUp.elapsed / Tuning.Fall.GetUpTime, 0, 1)
		blend = 1 - (1 - u) * (1 - u)
		base, direction, angle = state.position, getUp.direction, getUp.fromAngle * (1 - blend)
	end
	local right = Vector3.new(-direction.Z, 0, direction.X)
	local fade = if fall.entryTilt > 1e-3 and state.mode == "Fallen" then math.clamp(1 - angle / fall.entryTilt, 0, 1) else 0
	local stanceOffsets = { -right * Rig.StanceHalfWidth, right * Rig.StanceHalfWidth }
	local feet = {}
	for index = 1, 2 do
		feet[index] = base + fall.footOffsets[index]:Lerp(stanceOffsets[index], blend)
	end
	local scaled = Posture.scaled(posture, if state.mode == "Fallen" then math.clamp(1 - angle / 0.6, 0, 1) else 0)
	local boxes = uprightBoxes(state, base, {
		lean = state.lean,
		tilt = fall.entryTilt * fade,
		tiltAxis = -right,
		crouch = if fall.entryStumble then 0.25 * fade else 0,
		posture = scaled,
		feet = feet,
		banking = false,
		swing = nil,
	})
	local lift = math.sin(angle) * (Rig.TorsoSize.Z * 0.5)
	local turn = axisAngle(right, -angle)
	local lifted = UP * lift
	for index, box in boxes do
		boxes[index] = PracticeTarget.box(
			box.name,
			box.region,
			base + rotate(turn, box.center - base) + lifted,
			rotate(turn, box.right),
			rotate(turn, box.up),
			box.half
		)
	end
	return boxes
end

-- The six regions' boxes for a fighter in `state` (a Controller.State, or a replicated pose's fields): upright and
-- stumbling bodies as RobotView.uprightPose, fallen and getting-up bodies as its kinematic fall.
local function allBoxes(state: Controller.State, options: Options?): { Box }
	local posture = if options and options.posture then options.posture else Posture.new()
	if (state.mode == "Fallen" or state.mode == "GettingUp") and state.fall ~= nil and (state.mode == "Fallen" or state.getUp ~= nil) then
		return fallBoxes(state, posture)
	end
	return uprightBoxes(state, state.position, {
		lean = nil,
		tilt = nil,
		tiltAxis = nil,
		crouch = nil,
		posture = posture,
		feet = nil,
		banking = true,
		swing = if options then options.swing else nil,
	})
end

function FighterBody.boxes(state: Controller.State, options: Options?): { Box }
	local boxes = allBoxes(state, options)
	local broken = if options then options.broken else nil
	if broken == nil or next(broken) == nil then
		return boxes
	end
	local kept: { Box } = {}
	for _, box in boxes do
		local region = box.region
		if region == nil or not broken[region] then
			table.insert(kept, box)
		end
	end
	return kept
end

return FighterBody
