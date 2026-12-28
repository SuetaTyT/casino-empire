--!nonstrict
local DataStoreService = game:GetService("DataStoreService")

local DataStoreAdapter = {}
DataStoreAdapter.__index = DataStoreAdapter

function DataStoreAdapter.new(storeName)
	return setmetatable({
		store = DataStoreService:GetDataStore(storeName),
	}, DataStoreAdapter)
end

-- Returns (true, value | nil) or (false, errorMessage).
-- false means the result is unknown, not that the write did not happen.
function DataStoreAdapter:update(key, userId, transform)
	local ok, result = pcall(function()
		local value = self.store:UpdateAsync(key, function(current, keyInfo)
			local newValue = transform(current)
			if newValue == nil then
				return nil
			end
			local userIds = if keyInfo then keyInfo:GetUserIds() else {}
			if #userIds == 0 then
				userIds = { userId }
			end
			local metadata = if keyInfo then keyInfo:GetMetadata() else {}
			return newValue, userIds, metadata
		end)
		return value
	end)
	return ok, result
end

return DataStoreAdapter
