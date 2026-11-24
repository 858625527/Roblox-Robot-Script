local Runtime = require("roblox_runtime")
local DynLua = {}

function DynLua.Execute(bytecode, firstInput, challenge)
    local info = GetJoinGameInfo()
    if type(info) ~= "table" or type(info.GameId) ~= "string" or info.GameId == "" then
        error("[DynLua] join-game GameId is missing")
    end

    local dataModel = {JobId = info.GameId}
    function dataModel:GetService(name)
        if name == "RunService" then
            return Runtime.RunService
        end
        error("[DynLua] unsupported service " .. tostring(name))
    end
    table.freeze(dataModel)

    -- A separate environment keeps challenge globals (xv/yv) local to this run.
    -- Load with this environment so GETIMPORT is resolved against it too.
    local environment = {
        assert = assert,
        error = error,
        getmetatable = getmetatable,
        setmetatable = setmetatable,
        ipairs = ipairs,
        pairs = pairs,
        next = next,
        select = select,
        pcall = pcall,
        xpcall = xpcall,
        tonumber = tonumber,
        tostring = tostring,
        type = type,
        typeof = Runtime.typeof,
        unpack = unpack,
        rawget = rawget,
        rawset = rawset,
        rawequal = rawequal,
        newproxy = newproxy,
        bit32 = table.freeze(table.clone(bit32)),
        math = table.freeze(table.clone(math)),
        string = table.freeze(table.clone(string)),
        table = table.freeze(table.clone(table)),
        buffer = table.freeze(table.clone(buffer)),
        os = table.freeze(table.clone(os)), -- Stock Luau has no os.exit.
        Random = Random,
        game = dataModel,
        UserSettings = Runtime.UserSettings,
        getthreadidentity = Runtime.getthreadidentity,
        getidentity = Runtime.getidentity,
    }
    local callback, message = Luau.loadRobloxBytecode(bytecode, "=challenge", environment)
    if callback == nil then
        error("[DynLua] bytecode load failed: " .. tostring(message))
    end

    -- sub_5FAE628 zero-extends both uint32 inputs before converting to double.
    -- The second wire input is passed first; do not truncate their sum to uint32.
    local result = callback(challenge, firstInput)
    if type(result) ~= "number" then
        error("[DynLua] challenge did not return a number")
    end

    -- Android uses CVTTSD2SI r64 and sends its low 32 bits. The invalid
    -- conversion result is INT64_MIN, whose low 32 bits are zero.
    if result ~= result or result < -9223372036854775808 or result >= 9223372036854775808 then
        return 0
    end
    local integer = math.modf(result)
    return integer % 4294967296
end

return DynLua
