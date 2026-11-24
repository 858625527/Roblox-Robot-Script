local AnimationPriority = {}
local itemMetatable = {}

function itemMetatable.__tostring(self)
    return "Enum.AnimationPriority." .. self.Name
end

local function priority(name, value)
    return table.freeze(setmetatable({
        Name = name,
        Value = value,
        EnumType = AnimationPriority,
    }, itemMetatable))
end

AnimationPriority.Core = priority("Core", 1000)
AnimationPriority.Idle = priority("Idle", 0)
AnimationPriority.Movement = priority("Movement", 1)
AnimationPriority.Action = priority("Action", 2)
AnimationPriority.Action2 = priority("Action2", 3)
AnimationPriority.Action3 = priority("Action3", 4)
AnimationPriority.Action4 = priority("Action4", 5)
table.freeze(itemMetatable)
table.freeze(AnimationPriority)

return table.freeze({AnimationPriority = AnimationPriority})
