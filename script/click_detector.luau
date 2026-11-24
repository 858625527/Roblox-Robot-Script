local Instance = require("instance")
local ClickDetector = {}
ClickDetector.__newindex = Instance.__newindex
ClickDetector.__tostring = Instance.__tostring

local mouseClickAction = 0

function ClickDetector.__index(self, key)
    return ClickDetector[key] or Instance.__index(self, key)
end

function ClickDetector.new(owner)
    return setmetatable(Instance.create("ClickDetector", owner), ClickDetector)
end

function ClickDetector:fireclickdetector()
    local owner = self.m_game
    if owner == nil or self.m_destroyed or self.m_generation ~= owner.m_generation then
        error("ClickDetector is not bound to a live session", 2)
    end
    local class = owner.m_schema and owner.m_schema.classes[self.m_classId]
    local event = class and class.eventsByName.MouseActionReplicated
    if event == nil or event.argumentCount ~= 2
        or (event.arguments[1].type ~= 0x1C and event.arguments[1].type ~= 0x45)
        or event.arguments[2].type ~= 0x0A then
        error("[ClickDetector] Schema must provide MouseActionReplicated(Instance, Int32)", 2)
    end
    local player = owner.Players.LocalPlayer
    if player == nil then
        error("[ClickDetector] LocalPlayer has not replicated yet", 2)
    end
    -- 0735 fireMouseClick replicates this event with action 0. Hover is separate.
    return owner:FireServer(self, event, table.pack(player, mouseClickAction))
end

return ClickDetector
