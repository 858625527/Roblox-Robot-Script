local Instance = require("instance")
local Signal = require("signal")
local Player = {}
Player.__tostring = Instance.__tostring

function Player.new(owner)
    local self = setmetatable(Instance.create("Player", owner), Player)
    self.m_properties.CharacterAdded = Signal.new("Player.CharacterAdded")
    return self
end

function Player.__index(self, key)
    if key == "Character" then
        return self.m_character
    end
    return Player[key] or Instance.__index(self, key)
end

function Player.__newindex(self, key, value)
    if key == "CharacterAdded" then
        error("Player.CharacterAdded is read-only", 2)
    elseif key == "Character" then
        if value ~= nil and (not Instance.is(value) or value.ClassName ~= "Model") then
            error("Player.Character expects a Model or nil", 2)
        end
        if self.m_game then
            self.m_game:WatchCharacter(self, value and value.m_reference)
        end
        self.m_valueReferences.Character = nil
        self.m_properties.Character = value
        self:_RefreshCharacter()
    else
        Instance.__newindex(self, key, value)
    end
end

function Player:_SetCharacterReference(reference)
    self.m_game:WatchCharacter(self, reference)
    self.m_properties.Character = nil
    self.m_valueReferences.Character = reference
    self:_RefreshCharacter()
end

function Player:_RefreshCharacter()
    local reference = self.m_valueReferences.Character
    local character
    if reference then
        character = self.m_game:FindByReference(reference)
    else
        character = self.m_properties.Character
    end
    if self.m_destroyed or (character and (character.m_destroyed or character.ClassName ~= "Model")) then
        character = nil
    end
    if self.m_character == character then
        return
    end
    self.m_character = character
    if character then
        self.CharacterAdded:Fire(character)
    end
end

function Player:Destroy()
    if self.m_destroyed then
        return
    end
    if self.m_game then
        self.m_game:WatchCharacter(self, nil)
    end
    self.m_character = nil
    self.CharacterAdded:DisconnectAll()
    Instance.Destroy(self)
end

return Player
