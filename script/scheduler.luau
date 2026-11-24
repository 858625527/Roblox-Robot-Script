local Scheduler = {}
local active = false
local epoch = 0
local tasks = {}
local ready = {}
local connections = {}
local emptyArguments = table.pack()

local function clearWait(record)
    local wait = record.m_wait
    record.m_wait = nil
    if wait and wait.m_cleanup then
        wait.m_cleanup()
    end
end

local function closeTask(record)
    clearWait(record)
    tasks[record.m_thread] = nil
    if coroutine.status(record.m_thread) == "suspended" then
        coroutine.close(record.m_thread)
    end
end

function Scheduler.Reset()
    active = false
    epoch += 1
    for connection in pairs(table.clone(connections)) do
        connection:Disconnect()
    end
    for _, record in pairs(table.clone(tasks)) do
        closeTask(record)
    end
    ready = {}
end

function Scheduler.Start()
    active = true
end

function Scheduler.IsRunning()
    return active
end

function Scheduler.CanYield()
    local record = tasks[coroutine.running()]
    return active and record ~= nil and record.m_epoch == epoch
end

function Scheduler.GetEpoch()
    return epoch
end

function Scheduler.TrackConnection(connection)
    connections[connection] = true
end

function Scheduler.ForgetConnection(connection)
    connections[connection] = nil
end

function Scheduler.Spawn(callback, arguments, name, guard)
    if not active then
        return nil
    end
    local thread = coroutine.create(callback)
    local record = {
        m_thread = thread,
        m_arguments = arguments or emptyArguments,
        m_name = name or "callback",
        m_guard = guard,
        m_epoch = epoch,
    }
    tasks[thread] = record
    table.insert(ready, record)
    return thread
end

function Scheduler.Await(check, timeout, cleanup)
    local record = tasks[coroutine.running()]
    if not Scheduler.CanYield() then
        if cleanup then
            cleanup()
        end
        error("yielding requires a LocalScript or Signal callback coroutine", 2)
    end
    if timeout ~= nil and (type(timeout) ~= "number" or timeout ~= timeout or timeout < 0) then
        if cleanup then
            cleanup()
        end
        error("timeout must be a nonnegative number", 2)
    end
    record.m_wait = {
        m_check = check,
        m_deadline = timeout and (os.clock() + timeout),
        m_cleanup = cleanup,
    }
    local result = table.pack(coroutine.yield())
    if not result[1] then
        error(result[2], 2)
    end
    return table.unpack(result, 2, result.n)
end

function Scheduler.Step()
    if not active then
        return
    end
    local currentEpoch = epoch
    local now = os.clock()
    for _, record in pairs(table.clone(tasks)) do
        local wait = record.m_wait
        if wait then
            local result = table.pack(pcall(wait.m_check))
            if not result[1] then
                clearWait(record)
                record.m_arguments = table.pack(false, result[2])
                table.insert(ready, record)
            elseif result[2] then
                clearWait(record)
                record.m_arguments = table.pack(true, table.unpack(result, 3, result.n))
                table.insert(ready, record)
            elseif wait.m_deadline and now >= wait.m_deadline then
                clearWait(record)
                record.m_arguments = table.pack(true, nil)
                table.insert(ready, record)
            end
        end
    end

    -- Snapshot the queue: a yielding callback cannot resume repeatedly in one tick.
    local batch = ready
    ready = {}
    for _, record in ipairs(batch) do
        if epoch ~= currentEpoch or not active then
            break
        end
        if tasks[record.m_thread] == record then
            local guard = record.m_guard
            record.m_guard = nil
            if guard == nil or guard() then
                local arguments = record.m_arguments
                record.m_arguments = nil
                local ok, message = coroutine.resume(record.m_thread, table.unpack(arguments, 1, arguments.n))
                if not ok then
                    print("[LocalScript] " .. record.m_name .. ": " .. tostring(message))
                    closeTask(record)
                elseif coroutine.status(record.m_thread) == "dead" then
                    closeTask(record)
                elseif record.m_wait == nil then
                    print("[LocalScript] " .. record.m_name .. ": use WaitForChild or Signal:Wait to yield")
                    closeTask(record)
                end
            else
                closeTask(record)
            end
        end
    end
end

return Scheduler
