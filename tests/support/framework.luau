-- Minimal offline test framework. Specs receive it as the global `T`.

local T = {}

local results = { passed = 0, failed = 0 }
T.results = results

local AssertionFailed = {}

function T.check(condition: any, message: string?)
	if not condition then
		error({ marker = AssertionFailed, message = message or "check failed" }, 2)
	end
end

function T.near(actual: number, expected: number, tolerance: number, message: string?)
	if math.abs(actual - expected) > tolerance or actual ~= actual then
		error({
			marker = AssertionFailed,
			message = string.format("%s: expected %.4f +- %.4f, got %.4f", message or "near", expected, tolerance, actual),
		}, 2)
	end
end

function T.test(name: string, body: () -> ())
	local ok, err = pcall(body)
	if ok then
		results.passed += 1
		print("PASS " .. name)
	else
		results.failed += 1
		local message = if type(err) == "table" and err.marker == AssertionFailed then err.message else tostring(err)
		print("FAIL " .. name .. " :: " .. message)
	end
end

-- Notes are printed with the evidence so reviewers can see the measured numbers behind each check.
function T.note(text: string)
	print("NOTE " .. text)
end

return T
