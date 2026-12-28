--!nonstrict
local HttpService = game:GetService("HttpService")

local SCHEMA = 1

local DEFAULTS = {
	LEASE = 180,
	MARGIN = 20,
	AUTOSAVE = 60,
	MIN_WRITE_GAP = 6,
	RETRY_BASE = 1,
	RETRY_MAX = 8,
	LOAD_ATTEMPTS = 8,
	MAX_QUEUE = 20,
	MAX_BYTES = 3500000,
	MAX_OBJECT_BYTES = 1024,
}

local REAL_CLOCK = {
	now = function()
		return os.time()
	end,
	sleep = function(seconds)
		task.wait(seconds)
	end,
}

local function deepCopy(value)
	if type(value) ~= "table" then
		return value
	end
	local copy = {}
	for k, v in value do
		copy[k] = deepCopy(v)
	end
	return copy
end

local function deepEqual(a, b)
	if type(a) ~= "table" or type(b) ~= "table" then
		return a == b
	end
	for k, v in a do
		if not deepEqual(v, b[k]) then
			return false
		end
	end
	for k in b do
		if a[k] == nil then
			return false
		end
	end
	return true
end

local function isSerializable(value, seen)
	local kind = type(value)
	if kind == "boolean" then
		return true
	elseif kind == "number" then
		return value == value and math.abs(value) ~= math.huge
	elseif kind == "string" then
		return utf8.len(value) ~= nil
	elseif kind ~= "table" or seen[value] then
		return false
	end
	seen[value] = true
	local count, stringKeys = 0, 0
	for k, v in value do
		count += 1
		if type(k) == "string" and utf8.len(k) ~= nil then
			stringKeys += 1
		elseif type(k) ~= "number" or k < 1 or k % 1 ~= 0 then
			return false
		end
		if not isSerializable(v, seen) then
			return false
		end
	end
	seen[value] = nil
	if stringKeys == count then
		return true
	end
	return stringKeys == 0 and #value == count
end

local function encodedSize(value)
	if not isSerializable(value, {}) then
		return nil
	end
	local ok, json = pcall(HttpService.JSONEncode, HttpService, value)
	return if ok then #json else nil
end

local function isValidData(data)
	return type(data) == "table"
		and type(data.cash) == "number"
		and type(data.pending) == "table"
		and type(data.building) == "table"
end

local function isValidProfile(p)
	return type(p) == "table"
		and p.schema == SCHEMA
		and type(p.revision) == "number"
		and type(p.epoch) == "number"
		and type(p.lastWriteId) == "string"
		and (p.lock == nil or (type(p.lock) == "table"
			and type(p.lock.owner) == "string"
			and type(p.lock.leaseUntil) == "number"))
		and isValidData(p.data)
end

-- Starter data is created only when the DataStore key does not exist.
-- Existing profiles are never re-seeded during ACQUIRE.
local function newProfile()
	return {
		schema = SCHEMA,
		revision = 0,
		epoch = 0,
		lastWriteId = "",
		data = {
			cash = 500,
			pending = {},
			building = {
				starter_room_1 = {
					kind = "room",
					defId = "room_standard",
				},
			},
		},
	}
end

local function stamp(profile, request)
	profile.revision += 1
	profile.lastWriteId = request.writeId
	return profile
end

local transforms = {}

function transforms.ACQUIRE(current, request, now, cfg)
	if current ~= nil and not isValidProfile(current) then
		return nil, "CORRUPT"
	end
	local profile = if current then deepCopy(current) else newProfile()
	local lock = profile.lock
	if lock and profile.lastWriteId == request.writeId and lock.owner == request.owner then
		return profile, "ALREADY"
	end
	if lock and lock.owner ~= request.owner and now < lock.leaseUntil + cfg.MARGIN then
		return nil, "LOCKED"
	end
	profile.epoch += 1
	profile.lock = { owner = request.owner, leaseUntil = now + cfg.LEASE }
	return stamp(profile, request), "APPLIED"
end

local function checkOwned(current, request, now, cfg)
	local lock = current.lock
	if not lock or lock.owner ~= request.owner or current.epoch ~= request.epoch then
		return "LOST"
	end
	if now >= lock.leaseUntil - cfg.MARGIN then
		return "EXPIRED"
	end
	if current.revision ~= request.baseRevision then
		return "CONFLICT"
	end
	return nil
end

function transforms.COMMIT(current, request, now, cfg)
	if not isValidProfile(current) then
		return nil, "CORRUPT"
	end
	if current.lastWriteId == request.writeId then
		return deepCopy(current), "ALREADY"
	end
	local problem = checkOwned(current, request, now, cfg)
	if problem then
		return nil, problem
	end
	local profile = deepCopy(current)
	profile.data = deepCopy(request.newData)
	profile.lock.leaseUntil = now + cfg.LEASE
	return stamp(profile, request), "APPLIED"
end

function transforms.RELEASE(current, request, now, cfg)
	if not isValidProfile(current) then
		return nil, "CORRUPT"
	end
	if current.lastWriteId == request.writeId then
		return deepCopy(current), "ALREADY"
	end
	local problem = checkOwned(current, request, now, cfg)
	if problem then
		return nil, problem
	end
	local profile = deepCopy(current)
	profile.lock = nil
	return stamp(profile, request), "APPLIED"
end

local function attempt(adapter, userId, request, clock, cfg)
	local verdict = "NO_CALLBACK"
	local ok, value = adapter:update("p_" .. userId, userId, function(current)
		verdict = "NO_CALLBACK"
		local safe, newValue, result = pcall(transforms[request.kind], current, request, clock.now(), cfg)
		if not safe then
			verdict = "CORRUPT"
			return nil
		end
		verdict = result
		return newValue
	end)
	if not ok or verdict == "NO_CALLBACK" then
		return "UNKNOWN"
	end
	if verdict == "APPLIED" or verdict == "ALREADY" then
		if type(value) == "table" and value.lastWriteId == request.writeId then
			return "COMMITTED", value
		end
		return "UNKNOWN"
	end
	return verdict
end

local ProfileWriter = {}
ProfileWriter.__index = ProfileWriter

local function result(ok, code, reason)
	return { ok = ok, code = code, reason = reason }
end

function ProfileWriter.load(adapter, userId, options)
	options = options or {}
	local clock = options.clock or REAL_CLOCK
	local cfg = table.clone(DEFAULTS)
	for k, v in options.config or {} do
		cfg[k] = v
	end
	local cancelled = options.isCancelled or function()
		return false
	end
	local request = {
		kind = "ACQUIRE",
		owner = options.ownerId or HttpService:GenerateGUID(false),
		writeId = HttpService:GenerateGUID(false),
	}
	local delay = cfg.RETRY_BASE
	local lastStatus = "UNKNOWN"

	for _ = 1, cfg.LOAD_ATTEMPTS do
		if cancelled() then
			return nil, "CANCELLED"
		end
		local status, value = attempt(adapter, userId, request, clock, cfg)
		lastStatus = status
		if status == "COMMITTED" then
			local self = setmetatable({
				adapter = adapter,
				userId = userId,
				clock = clock,
				cfg = cfg,
				owner = request.owner,
				epoch = value.epoch,
				revision = value.revision,
				leaseUntil = value.lock.leaseUntil,
				confirmed = deepCopy(value.data),
				patch = {},
				patchVersion = 0,
				queue = {},
				working = false,
				closing = false,
				closeJob = nil,
				state = "ACTIVE",
				lastWriteAt = clock.now(),
				onLost = options.onLost,
			}, ProfileWriter)
			if not self:isActive() then
				return nil, "EXPIRED"
			end
			if cancelled() then
				self:close()
				return nil, "CANCELLED"
			end
			return self
		end
		if status == "CORRUPT" then
			return nil, status
		end
		clock.sleep(delay * (0.5 + math.random() / 2))
		delay = math.min(delay * 2, cfg.RETRY_MAX)
	end
	return nil, lastStatus
end

function ProfileWriter:isActive()
	return self.state == "ACTIVE" and self.clock.now() < self.leaseUntil - self.cfg.MARGIN
end

function ProfileWriter:_lose(code)
	if self.state ~= "ACTIVE" then
		return
	end
	self.state = "LOST"
	self.patch = {}
	if self.onLost then
		task.spawn(self.onLost, code)
	end
end

function ProfileWriter:snapshot()
	return if self:isActive() then deepCopy(self.confirmed) else nil
end

function ProfileWriter:view()
	local data = self:snapshot()
	if data then
		for id, entry in self.patch do
			if data.building[id] ~= nil then
				data.building[id] = deepCopy(entry.value)
			end
		end
	end
	return data
end

function ProfileWriter:stageBuilding(objectId, value)
	if self.closing or not self:isActive() then
		return false, "NOT_ACTIVE"
	end
	if self.confirmed.building[objectId] == nil then
		return false, "UNKNOWN_OBJECT"
	end
	local size = if type(value) == "table" then encodedSize(value) else nil
	if not size or size > self.cfg.MAX_OBJECT_BYTES then
		return false, "INVALID_DATA"
	end
	self.patchVersion += 1
	self.patch[objectId] = { value = deepCopy(value), version = self.patchVersion }
	return true
end

function ProfileWriter:_execute(request)
	local delay = self.cfg.RETRY_BASE
	while true do
		local status, value = attempt(self.adapter, self.userId, request, self.clock, self.cfg)
		if status ~= "UNKNOWN" then
			return status, value
		end
		if self.clock.now() >= self.leaseUntil + self.cfg.MARGIN then
			return "UNCONFIRMED"
		end
		self.clock.sleep(delay * (0.5 + math.random() / 2))
		delay = math.min(delay * 2, self.cfg.RETRY_MAX)
	end
end

function ProfileWriter:_request(kind, newData)
	return {
		kind = kind,
		owner = self.owner,
		epoch = self.epoch,
		baseRevision = self.revision,
		writeId = HttpService:GenerateGUID(false),
		newData = newData,
	}
end

local function runMutation(mutate, draft)
	local thread = coroutine.create(mutate)
	local ok, accepted, reason = coroutine.resume(thread, draft)
	if coroutine.status(thread) ~= "dead" then
		coroutine.close(thread)
		return false, "MUTATION_YIELDED"
	end
	if not ok then
		return false, "MUTATION_ERROR", tostring(accepted)
	end
	if accepted ~= true then
		return false, "REJECTED", reason
	end
	return true
end

function ProfileWriter:_commit(mutate)
	if not self.closing then
		local wait = self.lastWriteAt + self.cfg.MIN_WRITE_GAP - self.clock.now()
		if wait > 0 then
			self.clock.sleep(wait)
		end
	end
	if not self:isActive() then
		self:_lose("EXPIRED")
		return result(false, "NOT_ACTIVE")
	end

	local base = deepCopy(self.confirmed)
	local included = {}
	for id, entry in self.patch do
		if base.building[id] ~= nil then
			base.building[id] = deepCopy(entry.value)
			included[id] = entry.version
		end
	end

	local draft = deepCopy(base)
	if mutate then
		local ok, code, reason = runMutation(mutate, draft)
		if not ok then
			return result(false, code, reason)
		end
	end
	local size = if isValidData(draft) then encodedSize(draft) else nil
	if not size or size > self.cfg.MAX_BYTES then
		return result(false, "INVALID_DATA")
	end
	if mutate and deepEqual(draft, self.confirmed) then
		return result(true, "NOOP")
	end

	local request = self:_request("COMMIT", deepCopy(draft))
	local status, value = self:_execute(request)
	if status ~= "COMMITTED" then
		self:_lose(status)
		return result(false, status)
	end

	for id in self.patch do
		if not deepEqual(base.building[id], request.newData.building[id]) then
			self.patch[id] = nil
		end
	end
	for id, version in included do
		if self.patch[id] and self.patch[id].version == version then
			self.patch[id] = nil
		end
	end

	self.confirmed = deepCopy(value.data)
	self.revision = value.revision
	self.leaseUntil = value.lock.leaseUntil
	self.lastWriteAt = self.clock.now()
	return result(true, "OK")
end

function ProfileWriter:_release()
	if not self:isActive() then
		self:_lose("EXPIRED")
		return result(false, "NOT_ACTIVE")
	end
	local status = self:_execute(self:_request("RELEASE"))
	if status ~= "COMMITTED" then
		self:_lose(status)
		return result(false, status)
	end
	self.state = "CLOSED"
	return result(true, "OK")
end

function ProfileWriter:_drain()
	while #self.queue > 0 do
		local job = table.remove(self.queue, 1)
		local ok, outcome = pcall(job.run)
		if not ok then
			warn("[ProfileWriter] " .. tostring(outcome))
			self:_lose("INTERNAL")
			outcome = result(false, "INTERNAL")
		end
		job.result = outcome
	end
	self.working = false
end

function ProfileWriter:_enqueue(run)
	local job = { run = run }
	table.insert(self.queue, job)
	if not self.working then
		self.working = true
		task.defer(self._drain, self)
	end
	return job
end

local function await(job)
	while job.result == nil do
		task.wait()
	end
	return job.result
end

function ProfileWriter:commit(mutate)
	if self.closing or not self:isActive() then
		return result(false, "NOT_ACTIVE")
	end
	if #self.queue >= self.cfg.MAX_QUEUE then
		return result(false, "BUSY")
	end
	return await(self:_enqueue(function()
		return self:_commit(mutate)
	end))
end

function ProfileWriter:tick()
	if self.state ~= "ACTIVE" then
		return
	end
	if not self:isActive() then
		self:_lose("EXPIRED")
	elseif not self.closing and not self.working
		and self.clock.now() - self.lastWriteAt >= self.cfg.AUTOSAVE then
		self:_enqueue(function()
			return self:_commit(nil)
		end)
	end
end

function ProfileWriter:close()
	if not self.closeJob then
		self.closing = true
		self.closeJob = self:_enqueue(function()
			local flushed = result(true, "OK")
			if next(self.patch) ~= nil then
				flushed = self:_commit(nil)
			end
			if self.state ~= "ACTIVE" then
				return result(false, if flushed.ok then "NOT_ACTIVE" else flushed.code)
			end
			local released = self:_release()
			return if flushed.ok then released else flushed
		end)
	end
	return await(self.closeJob)
end

return ProfileWriter
