local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Adapter = require(script.Parent.DataStoreAdapter)
local ProfileWriter = require(script.Parent.ProfileWriter)

local ProfileService = {}
local sessions = {}
local shuttingDown = false
local started = false

local function finish(session)
	if session.finishing then
		return
	end
	session.finishing = true
	task.spawn(function()
		if session.writer then
			local outcome = session.writer:close()
			if not outcome.ok then
				warn("[Profile] close not confirmed:", session.userId, outcome.code)
			end
		end
		session.done = true
		if sessions[session.userId] == session then
			sessions[session.userId] = nil
		end
	end)
end

function ProfileService.get(player)
	local session = sessions[player.UserId]
	if session and session.player == player and not session.leaving then
		return session.writer
	end
	return nil
end

function ProfileService.start()
	if started then
		return
	end
	started = true
	local storeName = if RunService:IsStudio() then "Profiles_dev_v1" else "Profiles_v1"
	local adapter = Adapter.new(storeName)

	local function onAdded(player)
		local previous = sessions[player.UserId]
		if previous and previous.player == player then
			return
		end
		local session = { player = player, userId = player.UserId, done = false }
		sessions[player.UserId] = session
		while previous and not previous.done do
			task.wait()
		end

		local function cancelled()
			return shuttingDown or session.leaving or player.Parent ~= Players
		end
		local writer, code = ProfileWriter.load(adapter, player.UserId, {
			isCancelled = cancelled,
			onLost = function()
				player:Kick("Сессия сохранения потеряна. Зайдите снова.")
			end,
		})
		session.writer = writer
		session.loaded = true

		if cancelled() then
			finish(session)
		elseif not writer then
			warn("[Profile] load failed:", player.UserId, code)
			finish(session)
			player:Kick("Не удалось загрузить профиль. Попробуйте позже.")
		else
			player:SetAttribute("ProfileReady", true)
		end
	end

	Players.PlayerAdded:Connect(onAdded)
	Players.PlayerRemoving:Connect(function(player)
		local session = sessions[player.UserId]
		if session and session.player == player then
			session.leaving = true
			if session.loaded then
				finish(session)
			end
		end
	end)
	for _, player in Players:GetPlayers() do
		task.spawn(onAdded, player)
	end

	task.spawn(function()
		while true do
			task.wait(1)
			for _, session in sessions do
				if session.writer then
					session.writer:tick()
				end
			end
		end
	end)

	game:BindToClose(function()
		shuttingDown = true
		for _, session in sessions do
			session.leaving = true
			if session.loaded then
				finish(session)
			end
		end
		local deadline = os.clock() + 25
		while next(sessions) ~= nil and os.clock() < deadline do
			task.wait()
		end
		for userId in sessions do
			warn("[Profile] shutdown: not confirmed:", userId)
		end
	end)
end

return ProfileService
