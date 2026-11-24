local Instance = require("instance")
local Scheduler = require("scheduler")
local RemoteFunction = {}
RemoteFunction.__newindex = Instance.__newindex
RemoteFunction.__tostring = Instance.__tostring

function RemoteFunction.__index(self, key)
    return RemoteFunction[key] or Instance.__index(self, key)
end

function RemoteFunction.new(owner)
    local self = setmetatable(Instance.create("RemoteFunction", owner), RemoteFunction)
    self.m_nextRequestId = 0
    self.m_pendingInvocations = {}
    return self
end

function RemoteFunction:InvokeServer(...)
    if not Scheduler.CanYield() then
        error("InvokeServer requires a LocalScript or Signal callback coroutine", 2)
    end
    local owner = self.m_game
    if owner == nil or self.m_destroyed then
        error("RemoteFunction is not bound to a live session", 2)
    end
    local class = owner.m_schema and owner.m_schema.classes[self.m_classId]
    local event = class and class.eventsByName.RemoteOnInvokeServer
    if event == nil or event.argumentCount ~= 3 or event.arguments[1].type ~= 0x0A
        or event.arguments[2].type ~= 0x1C or event.arguments[3].type ~= 0x1D then
        error("[RemoteFunction] Schema must provide RemoteOnInvokeServer(Int32, Instance, Tuple)", 2)
    end
    local player = owner.Players.LocalPlayer
    if player == nil then
        error("[RemoteFunction] LocalPlayer has not replicated yet", 2)
    end

    self.m_nextRequestId = self.m_nextRequestId % 0x7FFFFFFF + 1
    local requestId = self.m_nextRequestId
    if not owner:FireServer(self, event, table.pack(requestId, player, table.pack(...))) then
        error("[RemoteFunction] could not queue InvokeServer", 2)
    end
    -- Sending only queues bytes and does not yield; failed encoding leaves no pending call.
    local pending = {}
    self.m_pendingInvocations[requestId] = pending
    Scheduler.Await(function()
        if pending.m_done then
            if pending.m_error then
                error(pending.m_error, 0)
            end
            return true
        end
        if self.m_destroyed then
            error("RemoteFunction was destroyed while waiting for InvokeServer", 0)
        end
        return false
    end, nil, function()
        self.m_pendingInvocations[requestId] = nil
    end)
    return table.unpack(pending.m_values, 1, pending.m_count)
end

function RemoteFunction:_ReceiveEvent(item, event)
    local success = event.name == "RemoteOnInvokeSuccess"
    if not success and event.name ~= "RemoteOnInvokeError" then
        return
    end
    local resultType = if success then 0x1D else 0x02
    if event.classId ~= self.m_classId or event.argumentCount ~= 2
        or event.arguments[1].type ~= 0x0A or event.arguments[2].type ~= resultType then
        error("[RemoteFunction] response Schema does not match the target")
    end
    local pending = self.m_pendingInvocations[item.arguments[1]]
    if pending == nil or pending.m_done then
        return
    end
    if success then
        local tuple = item.arguments[2]
        pending.m_values = self.m_game:ResolveValue(tuple)
        pending.m_count = tuple.count
    else
        pending.m_error = item.arguments[2]
    end
    pending.m_done = true
end

return RemoteFunction
