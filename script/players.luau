local Instance = require("instance")
local Players = {}
Players.__tostring = Instance.__tostring

function Players.new(owner)
    return setmetatable(Instance.create("Players", owner), Players)
end

function Players:GetPlayers()
    local players = {}
    for _, child in ipairs(self.m_children) do
        if child.ClassName == "Player" then
            players[#players + 1] = child
        end
    end
    return players
end

function Players.__index(self, key)
    if key == "LocalPlayer" then
        local expected = self.m_game.m_localUserId
        if expected == nil or self.m_destroyed then
            return nil
        end
        for _, player in ipairs(self.m_children) do
            if player.ClassName == "Player" and not player.m_destroyed
                and player.m_generation == self.m_game.m_generation then
                local user = player.User
                local userId = player.UserId or player.userId or (user and user.robloxUserId)
                if type(userId) == "table" then
                    if userId.low == expected.low and userId.high == expected.high then
                        return player
                    end
                elseif type(userId) == "number" then
                    if userId % 4294967296 == expected.low
                        and math.floor(userId / 4294967296) == expected.high then
                        return player
                    end
                end
            end
        end
        return nil
    end
    return Players[key] or Instance.__index(self, key)
end

function Players.__newindex(self, key, value)
    if key == "LocalPlayer" then
        error("Players.LocalPlayer is read-only", 2)
    end
    Instance.__newindex(self, key, value)
end

return Players
