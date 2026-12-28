local ProfileWriter = require(script.Parent.ProfileWriter)

local function copy(v)
	if type(v) ~= "table" then
		return v
	end
	local out = {}
	for k, x in v do
		out[k] = copy(x)
	end
	return out
end

local function waitFor(predicate)
	for _ = 1, 600 do
		if predicate() then
			return
		end
		task.wait()
	end
	error("waitFor timeout", 2)
end

local Fake = {}
Fake.__index = Fake

local function newFake()
	return setmetatable({ data = {}, faults = {}, calls = 0, inflight = 0, peak = 0 }, Fake)
end

function Fake:inject(kind, extra)
	local fault = extra or {}
	fault.kind = kind
	table.insert(self.faults, fault)
	return fault
end

function Fake:update(key, _userId, transform)
	self.calls += 1
	self.inflight += 1
	self.peak = math.max(self.peak, self.inflight)
	local fault = table.remove(self.faults, 1) or {}
	local function done(ok, value)
		self.inflight -= 1
		return ok, value
	end
	task.wait()
	if self.down or fault.kind == "error_before" then
		return done(false, "injected error")
	end
	local value = transform(copy(self.data[key]))
	if fault.kind == "repeat_callback" then
		value = transform(copy(self.data[key]))
	elseif fault.kind == "concurrent" then
		fault.change(self.data[key])
		value = transform(copy(self.data[key]))
	end
	if value == nil then
		return done(true, nil)
	end
	self.data[key] = copy(value)
	if fault.kind == "lose_response" then
		return done(false, "response lost")
	elseif fault.kind == "delay_response" then
		while not fault.release do
			task.wait()
		end
	end
	return done(true, copy(value))
end

local function newClock()
	local clock = { t = 1000000 }
	clock.now = function()
		return clock.t
	end
	clock.sleep = function(seconds)
		clock.t += seconds
		task.wait()
	end
	return clock
end

local function setup()
	local env = { fake = newFake(), clock = newClock() }
	env.load = function(owner)
		return ProfileWriter.load(env.fake, 1, {
			clock = env.clock,
			ownerId = owner,
			config = { MIN_WRITE_GAP = 0, MAX_QUEUE = 200, LOAD_ATTEMPTS = 3 },
		})
	end
	env.stored = function()
		return env.fake.data["p_1"]
	end
	return env
end

local function addCash(data)
	data.cash += 1
	return true
end

local function addTable(data)
	data.building.t1 = { x = 0 }
	return true
end

local tests = {}
local function test(name, run)
	table.insert(tests, { name = name, run = run })
end

test("acquire creates lock", function(e)
	assert(e.load("A"))
	assert(e.stored().epoch == 1 and e.stored().lock.owner == "A")
end)

test("new profile receives starter cash and one standard room", function(e)
	local writer = e.load("A")
	assert(writer)
	local data = writer:snapshot()
	assert(data.cash == 500)
	assert(#(function()
		local rooms = {}
		for _, object in data.building do
			if object.kind == "room" then
				table.insert(rooms, object)
			end
		end
		return rooms
	end)() == 1)
	assert(data.building.starter_room_1.defId == "room_standard")
end)

test("starter data is not granted again after spending or removing room", function(e)
	local first = e.load("A")
	assert(first)
	assert(first:commit(function(data)
		data.cash = 125
		data.building.starter_room_1 = nil
		return true
	end).ok)
	assert(first:close().ok)

	local second = e.load("B")
	assert(second)
	local data = second:snapshot()
	assert(data.cash == 125)
	assert(next(data.building) == nil)
end)

test("existing empty profile is not re-seeded", function(e)
	local first = e.load("A")
	assert(first)
	assert(first:commit(function(data)
		data.cash = 0
		data.building = {}
		return true
	end).ok)
	assert(first:close().ok)

	local second = e.load("B")
	assert(second)
	local data = second:snapshot()
	assert(data.cash == 0 and next(data.building) == nil)
end)

test("default owner is unique for each profile session on the same server", function(e)
	local first = e.load()
	assert(first)
	local firstOwner = first.owner
	assert(first:close().ok)
	local second = e.load()
	assert(second)
	assert(second.owner ~= firstOwner)
	assert(second:close().ok)
end)

test("two same-server sessions cannot share a profile owner", function(e)
	local first = e.load()
	assert(first)
	local second, code = e.load()
	assert(second == nil and code == "LOCKED", tostring(code))
	assert(e.stored().lock.owner == first.owner)
end)

test("stale session release cannot clear a newer owner's lock", function(e)
	local old = e.load()
	assert(old)
	local stored = e.stored()
	stored.epoch += 1
	stored.lock.owner = "new-session"
	stored.lastWriteId = "external-takeover"
	local outcome = old:close()
	assert(not outcome.ok and outcome.code == "LOST", outcome.code)
	assert(e.stored().lock.owner == "new-session")
end)

test("second owner is rejected", function(e)
	assert(e.load("A"))
	local writer, code = e.load("B")
	assert(writer == nil and code == "LOCKED", tostring(code))
end)

test("acquire with lost response applies once", function(e)
	e.fake:inject("lose_response")
	assert(e.load())
	assert(e.stored().epoch == 1 and e.stored().revision == 1)
end)

for _, kind in { "error_before", "lose_response", "repeat_callback" } do
	test("commit applies once: " .. kind, function(e)
		local w = e.load()
		e.fake:inject(kind)
		assert(w:commit(addCash).ok)
		assert(e.stored().data.cash == 1 and w:snapshot().cash == 1)
		assert(e.stored().revision == 2)
	end)
end

test("concurrent revision change is not success", function(e)
	local w = e.load()
	e.fake:inject("concurrent", { change = function(p)
		p.revision += 1
		p.lastWriteId = "external"
	end })
	local r = w:commit(addCash)
	assert(not r.ok and r.code == "CONFLICT", r.code)
	assert(e.stored().data.cash == 0 and not w:isActive())
end)

test("concurrent takeover stops old writer", function(e)
	local w = e.load()
	e.fake:inject("concurrent", { change = function(p)
		p.epoch += 1
		p.lock.owner = "B"
		p.lastWriteId = "external"
	end })
	assert(w:commit(addCash).code == "LOST")
	local calls = e.fake.calls
	assert(not w:commit(addCash).ok and e.fake.calls == calls)
end)

test("delayed response is not acknowledged early", function(e)
	local w = e.load()
	local fault = e.fake:inject("delay_response")
	local r
	task.spawn(function()
		r = w:commit(addCash)
	end)
	waitFor(function()
		return e.stored().data.cash == 1
	end)
	assert(r == nil and w:snapshot().cash == 0)
	fault.release = true
	waitFor(function()
		return r ~= nil
	end)
	assert(r.ok and w:snapshot().cash == 1)
end)

test("100 commits are serialized", function(e)
	local w = e.load()
	local finished = 0
	for _ = 1, 100 do
		task.spawn(function()
			assert(w:commit(addCash).ok)
			finished += 1
		end)
	end
	waitFor(function()
		return finished == 100
	end)
	assert(e.stored().data.cash == 100 and e.fake.peak == 1)
end)

test("critical commit includes staged changes", function(e)
	local w = e.load()
	assert(w:commit(addTable).ok)
	assert(w:stageBuilding("t1", { x = 5 }))
	assert(e.stored().data.building.t1.x == 0)
	assert(w:commit(addCash).ok)
	assert(e.stored().data.building.t1.x == 5 and next(w.patch) == nil)
end)

test("autosave waits 60 seconds", function(e)
	local w = e.load()
	assert(w:commit(addTable).ok)
	w:stageBuilding("t1", { x = 7 })
	e.clock.t += 59
	w:tick()
	assert(not w.working)
	e.clock.t += 1
	w:tick()
	waitFor(function()
		return not w.working
	end)
	assert(e.stored().data.building.t1.x == 7)
end)

test("sale drops staged change", function(e)
	local w = e.load()
	assert(w:commit(addTable).ok)
	w:stageBuilding("t1", { x = 9 })
	assert(w:commit(function(data)
		data.building.t1 = nil
		return true
	end).ok)
	assert(e.stored().data.building.t1 == nil and next(w.patch) == nil)
end)

test("expired lease blocks writes", function(e)
	local w = e.load()
	e.clock.t += 160
	local calls = e.fake.calls
	assert(not w:commit(addCash).ok and e.fake.calls == calls)
end)

test("takeover after expiry increments epoch", function(e)
	local old = e.load("A")
	e.clock.t += 201
	assert(e.load("B"))
	assert(e.stored().epoch == 2 and not old:commit(addCash).ok)
end)

test("outage gives UNCONFIRMED", function(e)
	local w = e.load()
	e.fake.down = true
	local r = w:commit(addCash)
	assert(not r.ok and r.code == "UNCONFIRMED", r.code)
	assert(e.stored().data.cash == 0 and not w:isActive())
end)

test("release with lost response is confirmed", function(e)
	local w = e.load()
	e.fake:inject("lose_response")
	assert(w:close().ok and e.stored().lock == nil)
end)

test("parallel close releases once", function(e)
	local w = e.load()
	local finished = 0
	for _ = 1, 2 do
		task.spawn(function()
			assert(w:close().ok)
			finished += 1
		end)
	end
	waitFor(function()
		return finished == 2
	end)
	assert(e.fake.calls == 2 and e.stored().revision == 2)
end)

test("yielding or failing mutation is rejected", function(e)
	local w = e.load()
	local r = w:commit(function()
		task.wait()
		return true
	end)
	assert(r.code == "MUTATION_YIELDED", r.code)
	assert(w:commit(function()
		error("boom")
	end).code == "MUTATION_ERROR")
	assert(e.stored().revision == 1)
end)

return function()
	local passed, failed = 0, 0
	for _, t in tests do
		local ok, err = pcall(t.run, setup())
		if ok then
			passed += 1
			print("PASS", t.name)
		else
			failed += 1
			warn("FAIL", t.name, err)
		end
	end
	print(`ProfileWriter tests: {passed} passed, {failed} failed, {#tests} total`)
end
