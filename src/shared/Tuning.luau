--!strict
-- Shear-Force tuning. Every movement, footing, balance, fall, arena, rig and pickup number lives here.
-- Units are studs, seconds and radians. Y is up; the arena floor top is at Y = 0.
-- The server builds the arena from Arena.Boxes and the client builds its collision World from the same
-- table, so editing a box here changes both the visible part and the movement queries.

local Tuning = {}

Tuning.Simulation = {
	-- Fixed simulation step. Movement integrates at this rate whatever the render frame rate is.
	StepRate = 120,
	-- Longest frame gap the accumulator will catch up on (avoids a spiral after a hitch).
	MaxFrameTime = 0.25,
}

Tuning.Arena = {
	SpawnPosition = Vector3.new(0, 0, 30), -- planar spawn at floor level; the body stands above it
	SpawnFacing = Vector3.new(0, 0, -1), -- face down the lane toward the crate
	-- Axis-aligned boxes. kind: "floor" | "crate" | "wall". Center and size are in studs.
	Boxes = {
		{ name = "Floor", kind = "floor", center = Vector3.new(0, -0.5, 0), size = Vector3.new(80, 1, 80) },
		-- The low crate: top at Y = 1.0, faces at Z = +-1.25 across the lane, ends at X = +-2.5.
		{ name = "Crate", kind = "crate", center = Vector3.new(0, 0.5, 0), size = Vector3.new(5, 1, 2.5) },
		{ name = "WallNorth", kind = "wall", center = Vector3.new(0, 2, -40.5), size = Vector3.new(82, 4, 1) },
		{ name = "WallSouth", kind = "wall", center = Vector3.new(0, 2, 40.5), size = Vector3.new(82, 4, 1) },
		{ name = "WallEast", kind = "wall", center = Vector3.new(40.5, 2, 0), size = Vector3.new(1, 4, 80) },
		{ name = "WallWest", kind = "wall", center = Vector3.new(-40.5, 2, 0), size = Vector3.new(1, 4, 80) },
	},
	-- Painted lane markers (visual only, never queried).
	LaneWidth = 6,
	LaneLength = 64,
}

Tuning.Rig = {
	-- Matches the Founder's saved rig Workspace.ShearForceRobotR15 (measured 2026-12-24): pelvis, torso and head
	-- 0.48 higher than Pass 2 (about 8.15 studs standing tall), long arms, the feet set forward of the ankles. Its
	-- legs stand nearly locked at 1.65 per segment; here they are 1.935 (x 1.173), so standing keeps the Pass 1-2
	-- knee bend (hip-to-ankle 86% of reach) and the gait has room. Leg-scaled tuning followed by the same factor:
	-- MaxCrouch, MaxStepReach, StepUpMax, StepDownMax, MaxLead, RecoveryReach; Body.CenterHeight rose 0.48.
	HipHeight = 4.08, -- pelvis centre above the average planted sole (was 3.6)
	-- Long enough that every foot the gait can plant is within reach once the pelvis settles a little (Legs.luau):
	-- a foot is never dragged along the floor to stay attached.
	ThighLength = 1.935, -- was 1.65
	ShinLength = 1.935,
	MaxCrouch = 1.29, -- most the pelvis drops (studs) to keep the legs on their feet
	-- The stance frame (Legs.luau) the simulation and the view share. The crouch follows what the planted feet will
	-- need over the next CrouchLookahead seconds and what the swing foot needs at its landing, dropping at most
	-- CrouchDropRate studs/s and rising back at CrouchRiseSharpness (1/s); it drops at once only as a guard, when a
	-- planted foot would otherwise be out of reach. A stumble crouches StumbleCrouch more (the legs only get closer).
	CrouchDropRate = 3,
	CrouchPlanShare = 0.5, -- the drop is planned at this share of CrouchDropRate, leaving room for prediction error
	CrouchLookahead = 0.12,
	CrouchRiseSharpness = 8,
	StumbleCrouch = 0.25,
	-- Knees bend forward over the foot and KneeOut of that toward their own side: never inward across the other leg.
	KneeOut = 0.25, -- was 0.15: the longer thighs need more to keep the knees a leg's width apart
	-- The hip-to-ankle distance never folds below this share of the leg: the knee does not collapse.
	MinLegFold = 0.38,
	StanceHalfWidth = 0.75, -- each hip's sideways offset from the body centre
	FootSize = Vector3.new(0.98, 0.45, 1.5),
	-- The foot's centre sits this far ahead of the ankle (toe out front, short heel), as drawn and as hit. The balance
	-- footprint (Controller addFootprint) stays centred under the ankle, as Founder-approved in Pass 1.
	FootForward = 0.31,
	PelvisSize = Vector3.new(2.1, 0.75, 1.35),
	TorsoSize = Vector3.new(2.7, 2.5, 1.65),
	HeadSize = Vector3.new(1.5, 1.2, 1.5),
	-- Each arm: shoulder -> upper arm -> elbow -> forearm -> wrist -> hand (see ArmChain.luau). Relaxed and upright,
	-- the bottom of each hand hangs about 0.8 studs below the pelvis joint (0.77 on the saved rig) (measured in tests/spec/arms.spec.luau).
	ArmThickness = 0.6,
	UpperArmLength = 1.4, -- was 1.1
	ForeArmLength = 1.3, -- was 1.0
	HandSize = Vector3.new(0.5, 0.75, 0.4), -- the hand hangs from the wrist along its long (Y) side (was 0.7 wide)
	JointSize = 0.8, -- diameter of the shoulder and elbow joint caps
	WristSize = 0.5, -- diameter of the wrist joint cap
	LegThickness = 0.6,
	-- Logical body collider: an upright cylinder. Its bottom sits BodyClearance above the support height so
	-- the legs, not the body, deal with anything lower than that (the crate top is 1.0).
	BodyRadius = 1.4,
	BodyClearance = 1.2,
	BodyHeight = 8.2, -- collider top: sole to head top standing (was 7.7)
}

Tuning.Posture = {
	-- Head and torso follow the camera aim (presentation only; see Posture.luau). Angles in radians.
	WaistYawMax = 0.6, -- torso yaw limit relative to the pelvis
	WaistYawShare = 0.45, -- fraction of the aim yaw the torso takes; the neck takes the rest
	NeckYawMax = 1.1, -- head yaw limit relative to the torso
	WaistPitchForwardMax = 0.7, -- looking down bends the torso forward up to this
	WaistPitchBackMax = 0.25,
	WaistPitchShare = 0.55, -- fraction of the aim pitch the torso takes
	NeckPitchDownMax = 0.6,
	NeckPitchUpMax = 0.5,
	NeckSharpness = 16, -- 1/s: the head leads
	WaistSharpness = 7, -- 1/s: the torso follows partway behind
	NeckMaxRate = 12, -- rad/s: the fastest a joint moves, so a whip across the back is a quick turn, not a snap
	WaistMaxRate = 7,
	WrapHold = 0.25, -- aim within this of straight behind holds the side the head is already on
	UnstableLimitScale = 0.3, -- joint limits shrink to this share at full instability, so the lean stays readable
}

Tuning.Arm = {
	-- Relaxed standing arm.
	RestFlail = 0.08,
	RestElbow = 0.15,
	RestWrist = 0.0,
	RunSwing = 0.9, -- shoulder swing amplitude at sprint speed
	-- Balance reaction (ArmBalance.luau): driven by the body lean, not by a stumble mode.
	ReachLean = 0.9, -- lean at which the arms are fully out
	ReachFlail = 1.3, -- shoulder abduction at full reach (radians): arms out to the sides
	MaxFlail = 1.6,
	SideBias = 0.35, -- extra lift of the arm on the side away from a sideways lean
	SweepMax = 0.8, -- shoulders sweep up to this far opposite the lean (a counterweight)
	ReachElbow = 0.3, -- arms are nearly straight when they carry the load
	ReachWrist = 0.25,
	OutFrequency = 18, -- rad/s: arms shoot out fast, with a little overshoot
	OutDamping = 0.6,
	BackFrequency = 8, -- rad/s: and settle back slowly, without overshoot
	BackDamping = 1.0,
	SweepFrequency = 14,
	SweepDamping = 0.9,
	-- The body-lean used for the torso tilt and the arms is low-passed for drawing, faster when it grows.
	LeanRiseSharpness = 18,
	LeanFallSharpness = 7,
	GripOffset = Vector3.new(0, -0.3, -0.05), -- palm centre in each hand's own frame (the Grip attachment)
}

Tuning.Movement = {
	WalkSpeed = 15,
	SprintSpeed = 25,
	-- Top speed by direction relative to the facing (the facing follows the aim): full straight ahead, this share
	-- straight sideways and this share straight backward, blended by angle.
	StrafeSpeedScale = 0.85,
	BackpedalSpeedScale = 0.65,
	-- One predictable response (Locomotion.step). Speed rises toward the request at Acceleration and falls at the
	-- braking rate, Braking + BrakingPerSpeed x speed: releasing input from cruise stops in about 0.25 s at walk
	-- speed and 0.35 s at sprint speed. The same braking applies to slowing down and to a reversal.
	Acceleration = 60, -- studs/s^2 toward the requested speed
	Braking = 40, -- studs/s^2 braking at a standstill
	BrakingPerSpeed = 3.05, -- plus this per stud/s of speed
	-- Steering: the lateral acceleration the feet turn the heading with (studs/s^2), full at walk speed and below and
	-- SteeringSprint at sprint speed (blended between), so a sprint turn still carries some weight.
	Steering = 130,
	SteeringSprint = 85,
	-- A cut sharper than KeepAngle (radians) asks for less speed while the heading comes round, down to
	-- TurnSpeedKeep of the request at ReverseAngle; at ReverseAngle or more the robot brakes straight through zero
	-- and pushes off the other way instead of arcing round.
	KeepAngle = math.rad(30),
	TurnSpeedKeep = 0.35,
	ReverseAngle = math.rad(150),
	PivotSpeed = 1.5, -- below this speed the feet push straight toward the request (starts and push-offs)
	-- Control (a share of every rate above) while no planted foot is in reach and none is swinging to land.
	UnsupportedControl = 0.4,
	FacingTurnRateWalk = 10, -- rad/s, the fastest the body can turn
	FacingTurnRateSprint = 10,
	-- Turning is a spring, not a constant rate: the turn speed builds up at FacingTurnAccel (rad/s^2), eases out
	-- as the remaining angle shrinks (FacingTurnStiffness, 1/s) and coasts to a stop when input is released.
	-- A sprinting body is heavier, so it winds up and unwinds more slowly.
	FacingTurnAccelWalk = 60,
	FacingTurnAccelSprint = 60,
	FacingTurnStiffness = 9,
	-- Body language while turning (visual only): bank into the turn, twist the torso and lead with the head.
	BankPerTurnSpeed = 0.0035, -- radians of roll per (rad/s of turn x studs/s of speed)
	BankMax = 0.35,
	BankSharpness = 9, -- 1/s smoothing of the bank
	TorsoTwistPerTurnRate = 0.04, -- radians per rad/s
	HeadTwistPerTurnRate = 0.04,
	TwistMax = 0.4,
	StopSpeed = 0.05, -- below this the robot is treated as standing
}

Tuning.Footing = {
	StepTimeWalk = 0.22, -- swing duration at walk speed and below
	StepTimeSprint = 0.15, -- swing duration at sprint speed
	MaxStepReach = 3.05, -- planar distance from the hip (projected to landing time) a foot may land
	StepUpMax = 2.29, -- highest step up onto a surface
	StepDownMax = 2.8,
	StepTrigger = 0.68, -- planted foot error from its ideal spot that starts a step while moving
	SettleTrigger = 0.45, -- error that starts a tidy-up step while standing
	-- Landing lead ahead of the projected hip, as a fraction of travel during the swing: a half centres the stance, so
	-- a planted foot travels from as far ahead of its hip to as far behind it (within the comfortable reach).
	StanceLead = 0.5,
	MaxLead = 3.17,
	-- A foot never lands closer to the body's centreline than this on the wrong side of it, so the legs do not
	-- cross over when moving sideways or diagonally.
	MinSideOffset = 0.45,
	YawTolerance = 0.55, -- radians a planted foot may point away from the body before it steps round
	YawWeight = 2.5, -- studs of step error per radian beyond the tolerance
	MinFootGap = 0.3, -- and never lands past the other foot sideways: feet stay at least this far apart, left to right
	BaseArc = 0.5, -- swing lift on flat ground
	LiftRate = 6.3, -- studs of lift the foot can reach per second of swing: short sprint swings lift less
	Clearance = 0.12, -- planned sole clearance over edges in the swing path
	FootRadius = 0.3, -- swing-foot sweep radius for obstacle intercepts
	FootprintHalfLength = 0.7, -- toe/heel probes: a landing must be flat under the whole foot
	FlatTolerance = 0.2,
	-- Responsive first step and dynamic gait. From rest (or slow) a short first step starts as soon as there is
	-- intent: the swing foot is chosen from the stance and direction, the other foot pushes off. Later steps vary
	-- their cadence and stride with the actual velocity and acceleration.
	FirstStepSpeed = 8, -- below this speed the short first-step rule picks the steps
	FirstStepDelay = 0.03, -- seconds of held intent before the first step lifts
	FirstStepTime = 0.15, -- swing duration of a short first step
	FirstStepLengthWalk = 1.1, -- how far ahead of its hip the first step lands (studs)
	FirstStepLengthSprint = 1.7,
	FirstStepLengthBack = 1.5, -- a first step backward reaches further back, so the hips have a foot to move onto
	FirstStepMinProgress = 0.35, -- a first step must carry its foot at least this far along the intent
	FirstStepSettle = 0.04, -- seconds after a landing before the next step may lift
	StepLookahead = 0.08, -- planted-foot errors are measured against where the hip will be this far ahead
	AccelCadence = 0.3, -- swings are up to this much shorter at full acceleration or braking
	MinStepTime = 0.1, -- shortest ordinary swing (catch steps have their own timing)
	SideSpread = 3.2, -- widest the feet may drift apart sideways (studs); sideways cadence is set from it
	PushOffLean = 0.0035, -- visual: torso lean (lean units) per stud/s^2 of acceleration, so a start or a brake is visible
	RunLean = 0.3, -- visual: torso lean (lean units) leading the legs at full sprint speed
	BackpedalLean = 0.08, -- visual: forward torso lean (lean units) while backpedalling at walk speed
	BackStartLean = 0.14, -- visual: extra forward lean on the first push backward (at full acceleration)
	PushOffSharpness = 12, -- 1/s smoothing of that lean
	AccelSmoothing = 25, -- 1/s low-pass on the measured acceleration the gait reads
	-- Foot placement against the push being asked for: a landing moves this many studs per stud/s^2 of requested
	-- acceleration the other way (braking lands ahead, a turn lands outside), up to BraceMax. Moving sideways the
	-- stance widens by WidenPerSpeed per stud/s of sideways speed, up to WidenMax.
	BraceGain = 0.008,
	BraceMax = 0.5, -- steering no longer depends on footwork (Phase 1), so the brace is a lean, not a rescue
	WidenPerSpeed = 0.04,
	WidenMax = 0.6,
	LiftTiltShare = 0.7, -- standing, a foot lifts only if the other alone keeps the tilt under this share of a stumble
	BalanceGain = 1.0, -- every landing moves this share of the torso's capture point toward the fall
	-- Stable landings: an ordinary swing keeps the landing it chose at lift-off. It is moved only when the leg would
	-- no longer reach it comfortably at landing, or the ideal spot has moved more than RetargetMaterial studs (a real
	-- change of direction), and only while the swing is less than RetargetLimit of the way through. The move bends the
	-- swing's path from where the foot is (Footing.redirect): no jump, no change of timing. A late foot can still clip
	-- an edge.
	RetargetSwing = true,
	RetargetMaterial = 1.0,
	RetargetLimit = 0.7,
	RetargetLimitReach = 0.85, -- a landing the leg would no longer reach comfortably may be moved until this far
	-- Comfortable reach: an ordinary step lands where its leg reaches with at most ComfortCrouch of crouch at landing,
	-- and a planted foot that would need more than that within ReplantLookahead seconds is the next to step, so the
	-- hips do not dip to rescue a stride. Catch steps and replacement steps for a foot the leg is losing may use the
	-- full reach (MaxStepReach, MaxCrouch).
	ComfortCrouch = 0.35,
	ReplantLookahead = 0.06,
	StrandLookahead = 0.05, -- seconds: a planted foot the leg will not reach by then lifts for a replacement step
	CrossTolerance = 0.05, -- studs: a planted foot this far past the centreline (the body turned over it) steps back out
}

Tuning.Balance = {
	-- A stumble is announced (arms reach out, catch steps start) when the torso is tipped this far from vertical,
	-- by speed: StumbleTilt walking, StumbleTiltSprint from StumbleSprintSpeed up, blended between. It does not
	-- decide a fall: the physics in Body (TorsoBody.luau) and the catch forecast do.
	StumbleTilt = 0.14, -- radians
	StumbleTiltSprint = 0.2,
	StumbleSprintSpeed = 18, -- speed (studs/s) from which the sprint value applies in full
	StumbleExit = 0.11, -- radians: a stumble ends once the torso is back within this and nearly still
	StumbleExitRate = 0.35, -- rad/s
	StumbleBlendIn = 0.2, -- seconds for grip, control, turning and arm reach to move fully to their stumble values
	StumbleBlendOut = 0.5, -- and back again after a stumble ends
	StumbleControl = 0.85, -- share of acceleration, braking and steering available while stumbling
	-- Stumbles are for readable physical events (a clip, a hard collision, no usable ground). A tip the support
	-- cannot arrest starts one only within EventWindow seconds of such an event; with no event at all only a torso
	-- tipped past UnexplainedStumbleTilt does (a safety net, named on F3).
	EventWindow = 0.6,
	UnexplainedStumbleTilt = 0.45,
	-- A stumble lasts at least StumbleMinTime and, once a recovery step can land, until one has (at most
	-- StumbleMaxStepWait without one), so the recovery reads.
	StumbleMinTime = 0.3,
	StumbleMaxStepWait = 0.8,
	RecoveryReach = 3.17, -- farthest from the hip (planar) a catch step may land (the leg's own reach also applies)
	-- Trips: a swing foot that hits a face below the top of an obstacle gives the torso an angular kick (rad/s).
	TripMinSpeed = 17, -- below this a caught foot is a scuff
	TripKickBase = 0.5,
	TripKickAtSprint = 0.5, -- extra kick at sprint speed
	ScuffKick = 0.35,
	-- Body impact on a wall or crate side, per stud/s of speed into it above WallImpactSpeed.
	WallImpactSpeed = 12,
	WallImpactKick = 0.04, -- rad/s per stud/s
	HardImpactSpeed = 18, -- from this speed into it, a body impact always starts a stumble
	TorsoPitchPerLean = 0.6, -- the tilt (radians) shown per unit of "lean" (lean = tilt / this; kept for the arms and display)
	-- The robot cannot fall unless its torso is tipped at least this far from vertical.
	MinFallTilt = math.pi / 4,
}

-- The torso as a physical body (TorsoBody.luau): an inverted pendulum riding on the hips. Gravity tips it over; a
-- compliant drive pushes it upright, but only as hard as the feet's support allows (a limited restoring torque);
-- unheld braking and turning demand, trips and impacts push it.
Tuning.Body = {
	CenterHeight = 5.08, -- centre of mass above the soles (studs)
	Gravity = 12, -- omega0^2 (1/s^2): a tipping body diverges at e^(omega0 t), omega0 = 3.5/s
	DriveKp = 45, -- upright drive stiffness (1/s^2)
	DriveKd = 12, -- and damping (1/s)
	Damping = 0.5, -- passive joint friction (1/s)
	-- Support: the drive can only shift the centre of pressure inside the planted feet's footprints. Room is how
	-- far that reaches from the hips in the direction the torso is tipping, floored by the ankle's own torque.
	-- Hip strategy: torque the hips add against a loaded leg when the centre of pressure alone cannot hold the torso,
	-- full while the centre of mass is over the support and none HipOutTolerance studs outside it.
	HipAuthority = 4,
	HipOutTolerance = 1.2,
	RoomMax = 4.0,
	UnsupportedTip = 40, -- rad/s^2 along the travel direction while no planted foot is in reach
	-- Running under a sideways fall (stumbling only): the hips steer toward the sideways part of the capture point at
	-- FallDriftGain studs/s^2 per stud (at most FallDriftMax), keeping their speed, and that acceleration tips the torso
	-- back by FallDriftCoupling x accel / CenterHeight.
	FallDriftMinSpeed = 4,
	FallDriftGain = 12,
	FallDriftMax = 40,
	FallDriftCoupling = 1.0,
	MaxTilt = 1.5,
	HardFallTilt = 1.35, -- radians: past this nothing holds it
	PointOfNoReturn = 1.1, -- a catch must land before the free-tipping torso gets this far
	-- Catch forecast.
	ArrestHorizon = 1.0, -- seconds simulated to see whether the current support arrests the tipping
	ArrestStep = 1 / 40,
	CatchMinTime = 0.1, -- quickest a foot can get to the ground (seconds)
	FootMaxSpeed = 48, -- fastest a swing foot moves (studs/s)
	CatchOvershoot = 1.1, -- land a touch beyond the capture point
	CatchTolerance = 0.8, -- a landing this far from where it is needed no longer arrests the fall
	CatchRestepMin = 0.6, -- a planted foot lifts for a catch only to land at least this far from where it is
	CatchTimeWeight = 0.5, -- choosing a catch foot: radians of forecast tilt worth one second of swing
	RetargetCutoff = 0.04, -- a catch foot this close to landing is left to land
	RetargetTolerance = 0.4, -- an in-flight catch foot is only retargeted when the plan moves this far
}

Tuning.Fall = {
	-- The knockdown starts from the pose the robot was in (no tilt jump): the body rotates about its feet from 0,
	-- with the torso pitch, crouch and arm flail of the stumble fading out as it goes.
	StartAngularSpeed = 0.9, -- rad/s: roughly the rate the stumble was already tipping at
	TipGravity = 12, -- angular acceleration scale: theta'' = TipGravity * sin(theta); lower is a slower topple
	SlideFriction = 14, -- studs/s^2 planar slowdown during the knockdown
	BounceDamping = 0.35,
	LyingAngle = math.pi / 2,
	MinDownTime = 0.8, -- seconds before Space can stand the robot up
	GetUpTime = 0.6,
	StandSearchRadii = { 1, 2, 3 }, -- rings searched for a clear spot when standing where it lies is blocked
	StandSearchDirections = 8,
}

-- Physics ragdoll used when the robot falls (client-side, built by RobotView/Ragdoll). When Enabled the
-- Controller hands the knockdown to the physics sample the view feeds back; if it is off, or no ragdoll attaches,
-- the kinematic knockdown in Tuning.Fall runs instead.
Tuning.Ragdoll = {
	Enabled = true,
	Density = 0.7,
	Friction = 0.8,
	Elasticity = 0.05,
	-- Joint limits in degrees.
	SpineAngle = 35,
	NeckAngle = 55,
	ShoulderAngle = 110,
	ElbowMin = -5, -- hinge limits: the elbow bends one way only
	ElbowMax = 150,
	WristMin = -70, -- the wrist is a hinge about the same axis as the elbow
	WristMax = 70,
	HipAngle = 75,
	KneeAngle = 60,
	AnkleAngle = 35,
	TwistAngle = 35,
	-- The robot counts as lying still once its fastest main part stays under SettleSpeed (studs/s) for SettleTime
	-- (seconds). MaxTime is a backstop so a jittering ragdoll cannot keep the robot down forever.
	SettleSpeed = 1.0,
	SettleTime = 0.5,
	MaxTime = 6,
}

Tuning.Camera = {
	-- Third person: an over-the-shoulder view. The camera orbits a pivot Height above the body base at Distance,
	-- shifted ShoulderRight to the robot's right and ShoulderUp above, and looks along the aim, so the robot (and
	-- the item in its right hand) sits left of the centre reticle and the throw arc is in plain view.
	Distance = 14,
	Height = 5.68, -- pivot above the body base (raised with the 0.48 taller Pass 3 body)
	ShoulderRight = 3.0,
	ShoulderUp = 0.6,
	MinPitch = -1.2,
	MaxPitch = 0.35,
	StartPitch = -0.35,
	Sensitivity = 0.004, -- radians per pixel of mouse movement
	FollowSharpness = 14, -- 1/s exponential follow
	BaseFov = 70,
	SprintFovBoost = 5, -- degrees added at full sprint speed
	FovSharpness = 3.5, -- spring stiffness (1/s): the field of view accelerates smoothly toward its target
	DownFollowSharpness = 8, -- 1/s: how fast the view eases to the aim while the robot is down
	-- The duel's framing (CameraRig.new profile; solo practice keeps the values above). Pulled back from practice so the
	-- stance, injured limbs, right-hand item and a nearby opponent share the frame (fighters stand about 8 studs tall,
	-- the crate is 5 wide, so duel range is a few body lengths).
	Duel = {
		Distance = 16.5, -- +2.5 over practice: room for the swing arc and a close opponent
		Height = 6.0, -- pivot a little higher (head/shoulder line), so the limbs and legs read from above
		ShoulderRight = 2.6, -- less lateral shift than practice (3.0): the right-hand item stays left of centre, the opponent stays on screen
		ShoulderUp = 1.0, -- lifts the view over the body so the swing clearance and floor ahead show
		StartPitch = -0.3, -- a slightly shallower look-down than practice (-0.35)
		MinPitch = -1.2,
		MaxPitch = 0.35,
		ViewFollowsAim = true, -- the rendered yaw is the mouse aim (not the robot's eased facing), so reticle, preview and release agree
		BaseFov = 72, -- two more degrees for the longer boom, keeping the opponent in frame
		-- Boom collision against the arena boxes (crate, walls).
		CollisionRadius = 0.8, -- lens sphere swept from the pivot to the camera
		MinFraction = 0.2, -- never closer than this share of the boom (the camera stays outside the body)
		RestoreSharpness = 5, -- 1/s: the boom eases back out once clear (it comes in at once)
	},
	-- First person (Q toggles; only while on the feet, the view returns to third person while down): from the head,
	-- with the head hidden locally. The view turns with the mouse directly; the robot turns to follow.
	FirstPerson = {
		EyeForward = 0.35, -- studs ahead of the head centre
		EyeUp = 0.15,
		MinPitch = -1.3,
		MaxPitch = 1.25, -- higher than third person, for lobs
		Fov = 78,
		Sharpness = 40, -- 1/s: eye smoothing over the head's motion
	},
}

-- Pass 2 pickups. The visuals are the authored Workspace assets named by `Asset` (a Model or a BasePart, moved by its
-- pivot); nothing here generates geometry. Positions and axes are world space unless a comment says otherwise.
-- `Bounds` records the authored asset's bounding box in its pivot frame (read from the place on 2026-12-23); the
-- pickup and throw extents below are tuned separately and do not follow the render geometry.
Tuning.Pickups = {
	-- Reach: planar studs from the body centre to the nearest point of the item, and how far above or below the
	-- soles that point may be.
	Reach = 5.0,
	ReachAbove = 3.0,
	ReachBelow = 1.0,
	-- The hand approaches an item at the item's own height: a probe of this radius is swept from the body centre
	-- (at that height) to the item. Anything in the World in between (the crate, a wall) blocks the pickup.
	ReachProbeRadius = 0.08,
	-- Crosshair targeting: the camera's centre ray must pass through the item's bounds grown by HoverPadding, within
	-- HoverDistance, with nothing in the arena in front of it. Several under the crosshair: the nearest wins.
	HoverPadding = 0.2,
	HoverDistance = 60,
	-- Throwing (ItemFlight). Hold the right mouse button to charge toward the item's MaxSpeed (per item below) and
	-- release it to set the power (a quick click sets the quick toss, TossSpeed); the meter keeps it. Left click
	-- throws at that power along an arc through the crosshair; right click again cancels.
	Throw = {
		TapTime = 0.15, -- seconds: power starts rising only after the right button has been held this long
		MinThrough = 2, -- studs along the crosshair ray: the nearest point an out-of-reach arc aims through
		Gravity = 60, -- studs/s^2 for thrown items (a game value: Roblox's 196.2 would drop a toss at the feet)
		AimDistance = 300, -- the camera ray's reach; with no hit the throw aims at this open-sky point
		InheritVelocity = 0.6, -- share of the robot's planar velocity the item keeps
		RestingImpactSpeed = 2.5, -- hits slower than this do not bounce (resting contact)
		GroundSpinDamp = 10, -- 1/s: spin lost while touching the ground
		LayFlatRate = 12, -- 1/s: how fast a long item on the ground lies down flat
		SettleSpeed = 0.8, -- an item on the ground slower than this...
		SettleTime = 0.15, -- ...for this long rests and can be picked up again
		MaxFlightTime = 8, -- backstop: settle where it is (or return to spawn with no ground under it)
		KillY = -20, -- below this the item has left the world and returns to its spawn
		DropSpin = 3, -- rad/s tumble of an item dropped when the robot falls
	},
	-- The dotted arc shown while charging: the thrown item's own predicted path, ending at its first contact.
	Preview = {
		MaxTime = 2.5, -- seconds of flight predicted; a path still flying then ends there, with no impact marker
		MaxDots = 48, -- reused dot instances: with DotSpacing this caps the arc at about 60 studs
		DotSpacing = 1.25, -- studs along the path between dots
		SkipNear = 1.0, -- studs: no dots this close to the release point (inside the hand)
		DotSize = 0.2,
		MarkerSize = 1.0, -- impact disc diameter
	},
	Items = {
		{
			id = "Sword",
			Asset = "ShearForceSword",
			-- Model: "Blade core" (1 x 5 x 0.2 mesh, blade along its local Y, the pivot at its centre), "Blade core2"
			-- (the grip, 0.15 x 0.82 x 0.15 at local Y -1.79) and "Handle" (0.25 cube at local Y -1.85). The hilt
			-- is toward local -Y.
			Bounds = Vector3.new(1.0, 5.0, 0.25),
			-- Beyond the -X end of the crate on its far side, lying flat (blade width along X, thickness up), the
			-- blade pointing away from the spawn and the hilt toward it.
			SpawnPosition = Vector3.new(-3.8, 0, -3.5), -- planar; the height comes from the ground plus RestHeight
			RestRight = Vector3.new(1, 0, 0), -- the asset's local X in the world while resting
			RestUp = Vector3.new(0, 0, -1), -- the asset's local Y in the world while resting
			RestHeight = 0.125, -- pivot above the ground at rest: half the local Z bound
			-- Targeting: a segment along local Y through the pivot (aim anywhere along the blade).
			AimHalfLength = 2.4,
			-- Throw collision: a capsule along local Y, about the blade's thickness, shorter than the blade.
			CollisionRadius = 0.15,
			CollisionHalfLength = 2.2,
			-- Toss feel: a lighter, slower throw that turns end over end, barely bounces and slides a little.
			TossSpeed = 30, -- studs/s along the aim
			-- Charge: hold the right button past TapTime; power rises over ChargeTime to the cap (MaxSpeed). The power
			-- fraction is the charge raised to ChargeCurve (above 1: a slow start, the top end harder to reach).
			MaxSpeed = 62,
			ChargeTime = 1.0,
			ChargeCurve = 1.4,
			-- Arc: the gravity this item flies under (ItemFlight.gravity; Throw.Gravity is the default for an item
			-- without one). A future hammer is data only: a longer ChargeTime, lower TossSpeed/MaxSpeed and a higher
			-- Gravity (say 90 to 110) give it a slow charge and a pronounced, lobbed arc. Matched charge and aim: the
			-- rock must stay faster and flatter than the sword (tests/spec/throwarc.spec.luau).
			Gravity = 60,
			Spin = 13, -- rad/s end over end (about two turns a second)
			Restitution = 0.2, -- share of the impact speed returned as a bounce
			Friction = 0.55, -- share of the sliding speed kept through an impact
			SpinKeep = 0.35, -- share of the spin kept through an impact
			GroundDrag = 45, -- studs/s^2 sliding on the ground
			-- Grip: the hilt point (asset local) held at the hand's grip, the blade angled forward and 20 degrees
			-- down. HoldRight and HoldUp are the asset's local X and Y in the hand's grip frame (Y up the forearm,
			-- -Z the front of the hand).
			GripPoint = Vector3.new(0, -1.82, 0),
			HoldRight = Vector3.new(0, 0.940, -0.342),
			HoldUp = Vector3.new(0, -0.342, -0.940),
		},
		{
			id = "Rock",
			Asset = "ShearForceRock",
			-- MeshPart, 0.68 x 0.66 x 0.64, pivot at its centre (the robot's hand is 0.7 x 0.75 x 0.4).
			Bounds = Vector3.new(0.68, 0.66, 0.64),
			-- Beyond the +X end of the crate on its far side.
			SpawnPosition = Vector3.new(3.6, 0, -1.8),
			RestRight = Vector3.new(1, 0, 0),
			RestUp = Vector3.new(0, 1, 0),
			RestHeight = 0.33,
			AimHalfLength = 0,
			CollisionRadius = 0.32,
			CollisionHalfLength = 0,
			-- Toss feel: a faster, flatter throw with a little tumble, a livelier bounce and a longer skid.
			TossSpeed = 36,
			-- Charge: quicker to full and harder at the cap, rising evenly.
			MaxSpeed = 80,
			ChargeTime = 0.8,
			ChargeCurve = 1.0,
			Gravity = 60, -- a dense little stone: the flat arc comes from its speed (36 to 80) and quick charge
			Spin = 5,
			Restitution = 0.35,
			Friction = 0.7,
			SpinKeep = 0.6,
			GroundDrag = 26,
			-- In front of the palm: the centre a little ahead of the grip so the rock sits against the hand.
			GripPoint = Vector3.new(0, 0, 0.34),
			HoldRight = Vector3.new(1, 0, 0),
			HoldUp = Vector3.new(0, 1, 0),
		},
	},
}

-- Pass 3: sword swings (Swing.luau). Left mouse with the sword held and no throw pending: a tap (released before
-- HoldThreshold) is the quick cut, a hold draws the committed cut and its release lets it go. Times are seconds on
-- the fixed step. The blade sweeps a fan about a centre near the right shoulder, in a plane that turns with the aim
-- (yaw) and pitches toward the crosshair's height (aim height); the aim is locked when the active window starts.
-- Angles are measured in that plane from straight ahead, positive toward the robot's right (the windup side).
Tuning.Swing = {
	Item = "Sword", -- the only item that swings; the rock and an empty hand have no attack
	HoldThreshold = 0.18, -- a press held this long becomes the committed cut
	-- Phase 7: calling off a held cut (Throw Prep pressed while Attack is down, before the release) lowers the blade over
	-- this long, during which no cut or throw can start; the release is the commitment point, after which a cut cannot
	-- be called off.
	FeintRecovery = 0.22,
	BlendIn = 0.08, -- the arm moves from the carry pose onto the swing path over this long after the press
	-- The fan: its centre relative to the waist (right, up, forward in the attack frame) and the grip's radius.
	-- Pass 4 Phase 9 pose pass (the Founder: the elbow may add sword reach): the hand stays at the old carry height
	-- (Y 2.2) and is carried further out to the side (X 2.4 against 1.3), with a shorter grip radius (0.9 against 1.15)
	-- and the cut reaching out (Extension), so the arm is nearly straight mid-cut (wrist 0.92 quick / 0.97 committed of
	-- the arm's length, about 0.62 before). The reach grows with it: forward tip reach (along the aim, pitch 0) 6.38
	-- against 5.75, and the 45-degree cone (planar waist-to-tip within 45 degrees of forward) 7.57 quick / 7.83 committed (swingpose.spec)
	-- against 6.45 / 6.11.
	Center = Vector3.new(2.4, 2.2, 0.2),
	GripRadius = 0.9,
	-- The cut reaches out: the grip radius grows by up to Extension studs through the Active window, peaking at
	-- ExtensionAngle (a parabola that is 0 at ExtensionSpan either side), so the arm is nearly straight mid-cut and
	-- bent in the draw and the recovery. The blade's reach grows with it (see Center).
	Extension = 1.1,
	ExtensionAngle = math.rad(25),
	ExtensionSpan = math.rad(60), -- 0 at the quick cut's windup angle (85) and below -35, so the cut starts and ends bent
	MinArmReach = 0.0, -- ...nor nearer than this (the draw over the shoulder pushes its grip out to keep the arm unfolded)
	MaxArmReach = 0.97, -- a high or low aim gives way: the wrist never lies further than this share of the arm's length from the shoulder
	GuardAngle = math.rad(35), -- where a press starts drawing from and where recovery returns to
	-- Aim height: the crosshair ray is read at StrikeReach studs ahead of the fan centre, and the plane pitches toward
	-- that point, within these limits. The centre also rises or drops with the pitch.
	StrikeReach = 4.5,
	AimReach = 6.0, -- Phase 2: a crosshair hit this close ahead of the centre (about the tip's reach) is aimed at directly
	MinAimAhead = 1.5, -- a hit nearer than this ahead is pitched toward as if this far (no near-vertical planes)
	MaxPitchUp = math.rad(35),
	MaxPitchDown = math.rad(75), -- deep enough for a low cut to reach the shins and, from its near face, the crate top
	-- Pitch moves the fan's centre (CenterRisePerPitch studs per radian) and tilts its plane only by PlaneTilt of the
	-- pitch, so a cut stays a mostly horizontal sweep and a high or low aim mostly changes where it passes.
	CenterRisePerPitch = 0.9,
	PlaneTilt = 0.6,
	-- Deep downward aim: beyond DeepOnset (radians below level) the plane tilts further, in a squared ramp that reaches
	-- DeepPlaneTilt radians more at the lowest aim (MaxPitchDown). With the crate top at Y 1.0, the lowest cut's tip then
	-- sweeps down to about Y 0.8 (it was 1.4-1.6, over the crate and onto the legs behind it), so the crate intercepts a
	-- low cut aimed past it; a moderate low aim (to about -1.0) is unchanged and still meets the legs. Level and up are
	-- unchanged. The centre is not dropped further (the arm could not reach the grip).
	DeepOnset = 0.9,
	DeepPlaneTilt = 0.26,
	DeepCenterForward = 0.6, -- studs: the centre also moves forward so the lowest cut still reaches a leg 4 studs out
	ElbowHint = Vector3.new(0.5, -0.8, -0.3), -- where the elbow points while swinging (right, up, forward)
	-- The elbow is undefined with the wrist along ElbowHint from the shoulder. A wrist within ElbowBlendNone of that line
	-- adds a share of ElbowHintNear (the part of it square to the hint) to the hint, ElbowNearShare of it from
	-- ElbowBlendFull inward (Swing.elbowPole).
	ElbowHintNear = Vector3.new(0.4, 0.7, -0.6), -- right, up, forward
	ElbowNearShare = 1.9,
	ElbowBlendNone = math.rad(80),
	ElbowBlendFull = math.rad(40),
	HandUpShoulder = 0.5, -- the hand's up axis (toward the wrist) is this much of the unit direction to the shoulder across the blade...
	HandUpFade = 2.5, -- studs: nearer the shoulder than this the shoulder direction counts for less (the normal takes over)
	HandUpNormal = -1.0, -- ...and this much of the plane's normal (negative: the wrist hangs below the grip), so the hand frame never flips
	WristCock = math.rad(0), -- the hand rests this far cocked back along the blade (armChain adds more only when the forearm needs clearing)
	CockGain = 1.0, -- radians of extra cock per radian the hand falls short of HandClear
	MaxCock = math.rad(50), -- the most the hand cocks further back to stay clear of the forearm
	-- A hand still within HandClear after the cock rolls about the blade (Swing.armChain): rolls from HandRollFrom inside
	-- the clear range are pressed into it, and it is let out to straight toward the forearm (which it cannot avoid and
	-- stay continuous) at HandRollRate, so larger is a narrower unclear band and a faster turn through it.
	HandRollRate = 3,
	HandRollFrom = math.rad(40),
	HandClear = math.rad(80), -- least angle between the hand's up axis and the forearm (Swing.armChain): never folded back
	Quick = {
		Windup = 0.10, -- from the release (the draw already started at the press)
		Active = 0.12,
		Recovery = 0.22,
		WindupAngle = math.rad(85),
		EndAngle = math.rad(-55),
		Roll = math.rad(3), -- plane roll: the right side higher, an almost horizontal cut
	},
	Committed = {
		Windup = 0.40, -- from the press: the full draw; a release before it completes the draw first
		Active = 0.22,
		Recovery = 0.52,
		WindupAngle = math.rad(140), -- drawn back over the shoulder
		EndAngle = math.rad(-65),
		Roll = math.rad(12), -- a slightly diagonal cut, high right to low left
	},
}

-- Pass 3 Phase 2: the blade's contact test (Strike.luau). The cutting blade runs from BladeStart past the grip to the
-- tip; it is sampled every SampleSpacing studs and each sample is swept as a BladeRadius sphere along the arc, in
-- sub-steps of at most MaxSubAngle.
-- Pass 4 Phase 9: a thrown rock can break a sword preparation (Swing.interrupt, applied by DuelSession from the item
-- impact). Only a preparation still Held (before the release, the commitment point) is exposed; a cut after its release
-- follows through. A qualifying impact is a fighter hit (never the crate) by an item at least MinSpeed fast (a quick toss
-- is 36, a charged throw is faster) on one of Regions (legs do not count). One interruption per flight (a flight strikes
-- a fighter once), and Immunity seconds after one the fighter cannot be interrupted again, so rapid rocks cannot lock a
-- fighter out; Recovery is the blade's lowering (longer than Swing.FeintRecovery: it can be punished).
Tuning.Interrupt = {
	Item = "Rock", -- only a thrown rock interrupts (a thrown sword does not)
	MinSpeed = 38, -- studs/s of the item at impact
	Regions = { "Head", "Torso", "LeftArm", "RightArm" },
	Recovery = 0.45, -- seconds
	Immunity = 0.8, -- seconds from the interruption
}

-- Pass 4 Phases 10-11: the shove (Shove.luau for the attacker's timers and the kick formula, DuelSession for the
-- server's checks, Controller.shove for the effect on the torso). Reach is planar centre to centre; ConeCos the facing
-- (the record's aim against the direction to the target); the cover ray runs CoverHeight above the floor so the low crate
-- blocks it. The kick goes through the balance physics (a torso rate and a little velocity), so a fall only comes from
-- the catch failing: Base 1.8 rad/s tips a stable target into a short stumble that recovers in about half a second; across-the-push speed and a stumble in
-- progress raise it, as does the recovery of a released cut (RecoveryGain) (to MaxKick). A repeat within Immunity gets RepeatScale of the kick.
Tuning.Shove = {
	Reach = 3.2,
	MaxDy = 1.5,
	ConeCos = 0.64, -- about 50 degrees each side
	CoverHeight = 0.6,
	Cooldown = 1.2, -- seconds before the attacker can start another
	Recovery = 0.35, -- seconds the attacker cannot cut, press power or throw
	RecoveryMove = 0.6, -- movement scale during the recovery
	Base = 1.8, -- rad/s torso kick on a stable target (a visible stumble step, no fall)
	SidewaysGain = 1.2, -- extra share of Base at SidewaysSpeed across the push
	SidewaysSpeed = 10, -- studs/s across the push for the full sideways gain
	StumbleGain = 0.6, -- extra share of Base at full stumbleBlend
	RecoveryGain = 0.5, -- extra share of Base on a target in the recovery of a released cut (quick or committed)
	MaxKick = 4.2,
	Speed = 7.0, -- studs/s: initial slide speed along the push (Controller.shove); it dies at SlideDecay: about Speed / SlideDecay studs
	SlideDecay = 7, -- 1/s
	Immunity = 2.0, -- seconds after a shove took effect in which another one counts at RepeatScale
	RepeatScale = 0.35,
}

Tuning.Strike = {
	BladeStart = 0.55, -- studs from the grip: the hilt and guard before this do not cut
	SampleSpacing = 0.25,
	BladeRadius = 0.1, -- about half the blade's width across its flat
	MaxSubAngle = math.rad(3),
	-- Clean or glancing: the bite is measured BiteDistance further along the arc at the contact point.
	BiteDistance = 0.3,
	CleanBite = 0.45, -- studs of blade inside the region (an arm or leg is 0.6 thick)
	CleanEdge = 0.7, -- the leading edge within about 45 degrees of the blade's motion
	-- Phase 8: a fighter contact closer to the grip than this (studs along the blade) is a hilt hit (crowding the swing).
	HiltReach = 1.6,
	-- Feedback: the impact marker and label.
	CueTime = 1.2,
}

-- Pass 3 Phase 3: component damage and break rules (Damage.luau), the same for the practice target and (Phase 4)
-- the player. A region breaks once its damage reaches its threshold. One swing damages at most the one region its
-- blade met first. A glance deals Glance whatever the cut; a clean cut deals by kind. Head or torso loss ends the
-- fight; a broken arm or leg leaves the rest in play.
Tuning.Damage = {
	Thresholds = { Head = 2, Torso = 3, LeftArm = 3, RightArm = 3, LeftLeg = 4, RightLeg = 4 },
	Glance = 1,
	Clean = { Quick = 2, Committed = 3 },
	Hilt = 0, -- Phase 8: a near-grip fighter hit (Strike.zone "hilt"): it still ends the swing but deals nothing
	Vital = { Head = true, Torso = true }, -- losing one ends the fight
	-- Feedback (TargetView): the parts darken and scorch with damage; a break sheds them as debris.
	DebrisTime = 2.5, -- seconds a broken part tumbles and lies before fading
}

-- Pass 3 Phase 4: player injuries (PlayerInjury.luau, the one-legged and legless paths in Controller.luau). The
-- player takes the same damage and break rules as the target (Tuning.Damage).
Tuning.Injury = {
	-- One leg: the robot hops. The foot stays planted at least HopStance seconds, then hops HopTime to a landing under
	-- the body (HopSideOffset toward its own side, HopLead of the travel during the hop ahead, plus where the torso is
	-- falling), lifting the body HopBodyLift at mid-hop. Top speed HopSpeed; in the air only HopAirControl of the
	-- usual control steers. Standing, it hops only to correct a foot more than HopTrigger from where it should be.
	HopSpeed = 6,
	HopTime = 0.3,
	HopStance = 0.1,
	HopTrigger = 0.3,
	HopSideOffset = 0.25,
	HopLead = 0.5, -- share of the stance travel the foot lands ahead
	HopBalanceGain = 0.6,
	HopBodyLift = 0.35,
	HopCrouch = 0.3, -- the standing leg's bend (studs of crouch) between hops
	HopAirControl = 0.35,
	-- No legs: the pelvis rests on the ground and the arms drag the body (CrawlSpeed, CrawlControl of the usual
	-- control), the torso bent forward CrawlTilt radians. The body collides from CrawlClearance above the ground, so
	-- the crate blocks it.
	CrawlSpeed = 3,
	CrawlControl = 0.5,
	CrawlTilt = 0.55,
	CrawlClearance = 0.15,
	-- Throws: with no legs only light throws (power capped at LightThrowCap of the full charge).
	LightThrowCap = 0.35,
	-- The F3-only debug control: 1-6 pick a player component (Tuning.Damage regions in PracticeTarget.REGIONS
	-- order), Z, X and C apply a glance, a clean quick cut and a clean committed cut to it.
	DebugSelect = { "One", "Two", "Three", "Four", "Five", "Six" },
	DebugGlance = "Z",
	DebugQuick = "X",
	DebugCommitted = "C",
}

-- Pass 3: the stationary practice robot (PracticeTarget.luau). Just past the crate's far face, facing the spawn, so a
-- low cut from the near side meets the crate first. It is not in the World: nothing collides with it. Position is planar:
-- the robot stands on the arena's ground there, wherever the arena sits in the place.
Tuning.Practice = {
	Position = Vector3.new(0, 0, -3.0),
	Facing = Vector3.new(0, 0, 1),
}

-- Pass 4: the two-player duel. `Mode` picks what the place runs: "Duel" (two server-assigned fighter slots, the
-- server owns movement, each client predicts its own robot) or "Practice" (the Pass 3 solo build: one client-local
-- robot, the practice target, the F3 damage keys and R reset). The duel runs in the same arena; the practice target and
-- its debug keys do not exist there.
Tuning.Duel = {
	Mode = "Duel", -- "Duel" | "Practice"
	-- Slot 1 starts on the arena's SpawnPad facing the crate; slot 2 starts mirrored through the crate's centre, facing
	-- back toward it, so both have the same run to the crate.
	SlotNames = { "P1", "P2" },
	VisorColors = { { 40, 220, 255 }, { 255, 70, 110 } }, -- RGB per slot, so the fighters differ at a glance
	-- Client to server: movement and aim intent, one record per fixed step, batched.
	SendRate = 60, -- input packets per second at most
	MaxBatch = 24, -- records per packet: everything not yet consumed, newest last, at most this many (0.2 s)
	MaxPacketsPerSecond = 90, -- the server drops packets beyond this rate per player
	-- Server stepping: each fighter advances one fixed step per input record, paced by server time.
	MaxLead = 0.3, -- seconds of steps a fighter may bank (bounds catch-up bursts and speed-ups)
	StaleTime = 0.2, -- with no input this far behind server time, the server steps a neutral (no move) input
	MaxQueue = 60, -- records the server holds ahead of the next one it needs (0.5 s); later ones are dropped
	History = 64, -- server-side positions kept per fighter, to judge late prediction checks
	HitLog = 2048, -- sword contacts DuelSession.hits keeps (the oldest are dropped past this)
	ImpactLog = 512, -- item impacts DuelSession.impacts keeps (the oldest are dropped past this)
	ImpactHistory = 4, -- recent impacts per item a pose carries (a flight makes at most 1 arena cue + 1 hit per fighter = 3)
	ItemSelfIgnore = 0.25, -- seconds after release a thrown or dropped item cannot strike its own thrower
	ArenaImpactCueSpeed = 6, -- studs/s: the first arena impact of a flight publishes a cue only at least this fast (resting 2.5)
	DisabledResetTime = 5, -- seconds after a fighter is destroyed (head or torso broken) before the server fully restores it
	-- Reconciling the owner's prediction.
	CheckTolerance = 0.02, -- studs between the client's predicted and the server's position before a correction
	CorrectionInterval = 0.1, -- seconds between corrections to one fighter at most
	-- After a rebase correction the server holds the fighter until the client's first packet built on it, at most this
	-- long (then the client counts as unavailable and neutral steps resume). Also the least time between full states
	-- sent to a client that keeps answering with an old generation.
	RecoverTimeout = 1.0,
	ReplayTicks = 120, -- inputs a client keeps (1 s) to replay after a correction
	-- Server to every client: each fighter's pose for drawing the opponent.
	PoseRate = 30, -- snapshots per second
	InterpDelay = 0.1, -- seconds the opponent is drawn behind the newest snapshot (smooths 30 Hz into the frame rate)
	PoseBuffer = 12, -- snapshots kept per fighter
	-- Phase 2: the shared sword and rock. The client reports where its hand holds the item and where its camera is, in the
	-- fighter's body frame (X right, Y up, -Z forward, origin at the fighter's position); the server bounds the report
	-- and launches or drops from it. With no valid report it uses the defaults, about where the right hand carries an item.
	Items = {
		MaxHoldOffset = 6, -- studs: the most the held item's pivot may be from the body origin in a report
		-- studs: the most the camera may be from the body origin in a report. Duel camera at MinPitch -1.2: |(2.6, 6 + 15.74,
		-- 5.05)| = 22.5, plus the focus lag SprintSpeed / FollowSharpness = 1.8 = 24.3; 28 leaves 3.7 (still bounds a forged
		-- view; the wire holds +-127). Recompute if Camera.Duel or the follow changes.
		MaxViewOffset = 28,
		DefaultHold = Vector3.new(1.2, 4.2, -1.0),
		DefaultView = Vector3.new(3.0, 6.3, 14.0), -- over the right shoulder, behind
	},
}

-- Pass 4 Phase 6: the two-thumb touch layout (duel only). Sizes are fractions of the viewport HEIGHT (H) so a phone in landscape
-- (844x390, 667x375) and a tablet share one shape; x offsets are measured from the right edge, y from the bottom. The screen
-- centre (reticle, throw preview, meter, held label) and the top bar (injury notice) stay clear of every zone's art.
Tuning.Touch = {
	AimSensitivity = 0.0035, -- radians of yaw or pitch per pixel of right-thumb drag (the mouse uses Camera.Sensitivity)
	StickRadius = 0.16, -- min(safe width, safe height): drag distance for a full stick
	Deadzone = 0.15, -- of the radius, rescaled so the output starts at 0
	SprintThreshold = 0.92, -- raw stick magnitude that sprints (push the thumb to the rim); above 1 would disable it
	StickZone = { x = 0, y = 0.3, w = 0.4, h = 0.7 }, -- fractions of the safe rect: the lower-left
	AimZone = { x = 0.5, y = 0.12, w = 0.5, h = 0.88 }, -- fractions of the safe rect: the right half below the top bar; buttons take precedence
	-- Buttons, in units of u (the layout scale: the safe height on a wide screen, smaller where the arc would not fit):
	-- { right = centre from the safe right edge, bottom = centre from the safe bottom edge, size = diameter }.
	Buttons = {
		Attack = { right = 0.2, bottom = 0.2, size = 0.27 },
		ThrowPrep = { right = 0.48, bottom = 0.14, size = 0.2 },
		Interact = { right = 0.42, bottom = 0.4, size = 0.17 },
		Recover = { right = 0.18, bottom = 0.5, size = 0.17 },
		Shove = { right = 0.66, bottom = 0.34, size = 0.17 }, -- Phase 10: SHOVE, dimmed during its cooldown
	},
	CentreClear = { halfWidth = 130, above = 56, below = 64 }, -- px around the viewport centre kept free of active buttons (the throw HUD)
	ZoneGap = 8, -- px between the stick zone and the button arc
	MinUnit = 160, -- px: u is not shrunk below this to clear the centre (fitting the screen wins over it)
	Labels = { Attack = "CUT", ThrowPrep = "POWER", Interact = "TAKE", Recover = "STAND", Shove = "SHOVE" },
	IdleTransparency = 0.55,
	HeldTransparency = 0.25,
}

Tuning.Bindings = {
	-- Keyboard and mouse only. Names are Enum.KeyCode members.
	MoveUp = "W",
	MoveDown = "S",
	MoveLeft = "A",
	MoveRight = "D",
	Sprint = "LeftShift",
	Recover = "Space",
	Reset = "R",
	DebugToggle = "F3",
	CursorToggle = "M",
	PickUp = "E", -- Pass 2: pick up the targeted item
	PowerThrow = "MouseRightButton", -- Pass 2: hold to charge, release to set the power; press again to cancel it
	Throw = "MouseLeftButton", -- Pass 2: throw the held item at the set power; Pass 3: otherwise cut with the sword
	ViewToggle = "Q", -- Pass 2: first person or the shoulder view
	Shove = "F", -- Phase 10: short-range shove (duel only); Space stays get-up (Recover)
}

return Tuning
