local Runtime = require("roblox_runtime")
local Task = {}

function Task.wait(duration)
    if duration == nil then
        duration = 0
    elseif type(duration) ~= "number" or duration ~= duration then
        error("task.wait expects a number", 2)
    end

    local started = os.clock()
    local elapsed
    repeat
        Runtime.RunService.Heartbeat:Wait()
        elapsed = os.clock() - started
    until elapsed >= duration
    return elapsed
end

return table.freeze(Task)
