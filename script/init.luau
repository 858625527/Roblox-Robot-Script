local local_script = {"AFK"}
local loadLocalScript

-- All modules are loaded from the script container beside the executable.
do
    local fs = getAssetsLoader("script")
    local shared = {cache = {}, loading = {}}
    local waitingFor = setmetatable({}, {__mode = "k"})
    local rootEnvironment = getfenv(0)
    local requireFrom

    local function normalize(name, directory)
        assert(type(name) == "string" and #name > 0, "require expects a module path")
        name = string.gsub(name, "\\", "/")
        assert(string.sub(name, 1, 1) ~= "/" and not string.find(name, ":", 1, true),
            "require expects a path within script")
        if string.sub(name, 1, 2) == "./" or string.sub(name, 1, 3) == "../" then
            name = directory .. name
        end
        local parts = {}
        for part in string.gmatch(name, "[^/]+") do
            if part == ".." then
                assert(#parts > 0, "require path leaves script")
                table.remove(parts)
            elseif part ~= "." then
                table.insert(parts, part)
            end
        end
        assert(#parts > 0, "require expects a module name")
        return table.concat(parts, "/")
    end

    requireFrom = function(name, directory, scope)
        local path = normalize(name, directory)
        local candidates
        if string.match(path, "%.luau$") or string.match(path, "%.lua$") then
            candidates = {path}
        else
            candidates = {path .. ".luau", path .. ".lua", path .. "/init.luau", path .. "/init.lua"}
        end
        local selected
        for _, candidate in ipairs(candidates) do
            if fs:Exists(candidate) then
                selected = candidate
                break
            end
        end
        if not selected then
            error("module not found in script: " .. path .. " (searched " .. table.concat(candidates, ", ") .. ")", 2)
        end
        -- Windows paths are case insensitive; explicit extensions and directory
        -- entry points share the cache when they resolve to the same file.
        local key = string.lower(selected)
        -- Session scripts and their custom/ dependencies restart after reconnect.
        -- Engine modules keep one shared copy so Instance/Signal types remain stable.
        local context = if scope and string.sub(key, 1, 7) == "custom/" then scope else shared
        local cache = context.cache
        local loading = context.loading
        if cache[key] ~= nil then
            return cache[key]
        end
        local pending = loading[key]
        if pending and pending.thread and coroutine.status(pending.thread) == "dead" then
            loading[key] = nil
            pending = nil
        end
        if pending then
            local thread = coroutine.running()
            local dependency = pending.thread
            while dependency do
                if dependency == thread then
                    error("circular require: script/" .. selected, 2)
                end
                dependency = waitingFor[dependency]
            end
            local Scheduler = requireFrom("scheduler", "")
            waitingFor[thread] = pending.thread
            Scheduler.Await(function()
                return pending.result ~= nil or coroutine.status(pending.thread) == "dead"
            end, nil, function()
                waitingFor[thread] = nil
            end)
            if pending.result == nil then
                error("module loading was cancelled: script/" .. selected, 2)
            elseif not pending.result[1] then
                error(pending.result[2], 2)
            end
            return pending.result[2]
        end
        local record = {thread = coroutine.running()}
        loading[key] = record
        local ok, result = pcall(function()
            local source = fs:getFile(selected)
            if string.sub(source, 1, 3) == "\239\187\191" then
                source = string.sub(source, 4)
            end
            local chunk, message = loadstring(source, "@script/" .. selected)
            if not chunk then
                error(message, 0)
            end
            local moduleDirectory = string.match(selected, "^(.*)/")
            if moduleDirectory then
                moduleDirectory = moduleDirectory .. "/"
            else
                moduleDirectory = ""
            end
            local moduleScope = if context == shared then nil else scope
            local environment = setmetatable({
                require = function(child)
                    return requireFrom(child, moduleDirectory, moduleScope)
                end,
            }, {__index = rootEnvironment})
            setfenv(chunk, environment)
            return chunk()
        end)
        loading[key] = nil
        if not ok then
            record.result = table.pack(false, result)
            error("require script/" .. selected .. ": " .. tostring(result), 2)
        end
        if result == nil then
            result = true
        end
        cache[key] = result
        record.result = table.pack(true, result)
        return result
    end

    function require(name)
        return requireFrom(name, "")
    end

    loadLocalScript = function(name, scope)
        local path = normalize(name, "")
        return requireFrom("custom/" .. path, "", scope)
    end
end

do
    local Runtime = require("roblox_runtime")
    UserSettings = Runtime.UserSettings
    getthreadidentity = Runtime.getthreadidentity
    getidentity = Runtime.getidentity
    typeof = Runtime.typeof
end

Instance = table.freeze({new = require("instance").new})
CFrame = require("cframe")
Vector3 = require("vector3")
Enum = require("enum")
task = require("task")
game = require("game").new()
workspace = game:GetService("Workspace")
Distribute = require("distribute")
local DataPing = require("data_ping")
local Runtime = require("roblox_runtime")
local Scheduler = require("scheduler")
local lifecycle = require("script_lifecycle").new(local_script, loadLocalScript)

function Handle(data)
    Distribute.onPacket(data)
    lifecycle:Update(game)
    Scheduler.Step()
end
function Frame()
    DataPing.Update()
    lifecycle:Update(game)
    Runtime.Step()
    Scheduler.Step()
end
function Connect()
    Distribute.Connect()
end
SetFrameCallback(Frame)
SetPacketCallback(Handle)
SetConnectionCallback(Connect)
