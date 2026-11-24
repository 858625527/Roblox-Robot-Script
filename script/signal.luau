local Scheduler = require("scheduler")
local Signal = {}
Signal.__index = Signal

function Signal.new(name)
    return setmetatable({m_connections = {}, m_waiters = {}, m_name = name or "Signal"}, Signal)
end

function Signal:Connect(callback)
    if type(callback) ~= "function" then
        error("Connect expects a function", 2)
    end
    local connection = {Connected = true, m_callback = callback, m_signal = self}
    function connection:Disconnect()
        if not self.Connected then
            return
        end
        self.Connected = false
        Scheduler.ForgetConnection(self)
        local index = table.find(self.m_signal.m_connections, self)
        if index then
            table.remove(self.m_signal.m_connections, index)
        end
        self.m_callback = nil
        self.m_signal = nil
    end
    table.insert(self.m_connections, connection)
    Scheduler.TrackConnection(connection)
    return connection
end

function Signal:Fire(...)
    local arguments = table.pack(...)
    for waiter in pairs(self.m_waiters) do
        if waiter.m_arguments == nil then
            waiter.m_arguments = arguments
        end
    end
    local connections = table.clone(self.m_connections)
    for _, connection in ipairs(connections) do
        if connection.Connected then
            Scheduler.Spawn(connection.m_callback, arguments, self.m_name, function()
                return connection.Connected
            end)
        end
    end
end

function Signal:Wait()
    local waiter = {}
    self.m_waiters[waiter] = true
    return Scheduler.Await(function()
        if waiter.m_arguments then
            return true, table.unpack(waiter.m_arguments, 1, waiter.m_arguments.n)
        end
        return waiter.m_cancelled == true
    end, nil, function()
        self.m_waiters[waiter] = nil
    end)
end

function Signal:DisconnectAll()
    while #self.m_connections > 0 do
        self.m_connections[#self.m_connections]:Disconnect()
    end
    for waiter in pairs(self.m_waiters) do
        waiter.m_cancelled = true
    end
    table.clear(self.m_waiters)
end

return Signal
