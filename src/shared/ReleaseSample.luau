--!strict
-- Pass 4 Phase 6, step 1: one camera sample per throw release. Pure (Vector3 only), tested offline.
--
-- A throw record carries THIS frame's aim sample (yaw, pitch), but the launch origin it needs is the camera that rendered
-- that same sample, and the camera is only updated after the fixed steps. So a step only MARKS the throw (its seq and the
-- post-step body frame it will be encoded in); once per frame, after the camera update and before the send, `fill` builds
-- each marked record's sample from the now-current camera. A frame with no step marks nothing (the release stays pending
-- and the next frame's first record carries it); a frame with many steps fills every throw record with the same camera.
-- Pending entries never carry to a later frame, and an existing sample is never overwritten, so resends stay frozen.

local ReleaseSample = {}
ReleaseSample.__index = ReleaseSample

export type Entry = { position: Vector3, facing: Vector3, item: number }

export type Tracker = typeof(setmetatable(
	{} :: {
		pending: { [number]: Entry },
	},
	ReleaseSample
))

function ReleaseSample.new(): Tracker
	return setmetatable({ pending = {} }, ReleaseSample)
end

-- Call in the fixed step for a record that predicts a throw: its seq, post-step position and facing, and the held item order.
function ReleaseSample.mark(self: Tracker, seq: number, position: Vector3, facing: Vector3, item: number)
	self.pending[seq] = { position = position, facing = facing, item = item }
end

-- Call once per frame after the camera update. `build` returns the quantized sample or nil (then the seq stays unset and
-- the server uses its default hold). Returns how many samples were stored.
function ReleaseSample.fill(self: Tracker, samples: { [number]: any }, build: (Entry) -> any?): number
	local filled = 0
	for seq, entry in self.pending do
		if samples[seq] == nil then
			local sample = build(entry)
			if sample ~= nil then
				samples[seq] = sample
				filled += 1
			end
		end
	end
	table.clear(self.pending)
	return filled
end

function ReleaseSample.pendingCount(self: Tracker): number
	local count = 0
	for _ in self.pending do
		count += 1
	end
	return count
end

function ReleaseSample.clear(self: Tracker)
	table.clear(self.pending)
end

return ReleaseSample
