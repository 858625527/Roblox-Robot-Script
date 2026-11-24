local Scheduler = require("scheduler")
local Lifecycle = {}
Lifecycle.__index = Lifecycle

function Lifecycle.new(scripts, loader)
    local self = setmetatable({}, Lifecycle)
    self.m_scripts = scripts
    self.m_loader = loader
    self.m_generation = -1
    self.m_started = false
    return self
end

function Lifecycle:Update(owner)
    if self.m_generation ~= owner.m_generation then
        self.m_generation = owner.m_generation
        self.m_started = false
    end
    if self.m_started or not owner.m_initialDataReceived then
        return
    end
    self.m_started = true
    Scheduler.Start()
    local scope = {cache = {}, loading = {}}
    local loader = self.m_loader
    for _, name in ipairs(self.m_scripts) do
        Scheduler.Spawn(loader, table.pack(name, scope), tostring(name))
    end
end

return Lifecycle
