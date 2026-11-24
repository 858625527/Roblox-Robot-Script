local Vector3 = require("vector3")
local Instance = require("instance")

-- 无渲染客户端没有引擎导航网格，这里在 XZ 平面用栅格 A* 做避障寻路。
-- 障碍来自 Workspace 中已复制、CanCollide 且在智能体"身体高度带"内的 BasePart，
-- 用它们的轴对齐包围盒（忽略旋转）栅格化为阻挡格。规划在起点高度的一个水平层上进行，
-- 垂直方向只在最后一段过渡到目标高度。这些都是启发式近似，不是精确的物理可通行性判定。
local Pathfinding = {}
Pathfinding.__index = Pathfinding

local Path = {}
Path.__index = Path

-- 默认参数；CreatePath 的 params 只读取下列键，其余键忽略。
local defaults = {
    AgentRadius = 2,        -- 智能体半径（studs），障碍包围盒按此外扩
    AgentHeight = 5,        -- 智能体高度（studs），决定阻挡判定的身体高度带
    AgentCanJump = false,   -- 预留；当前实现只产生 Walk 航点，不生成 Jump
    CellSize = 2,           -- 栅格边长（studs），越小越精细也越慢
    MaxDistance = 256,      -- 从起点-终点包围盒向外扩展的规划边界（studs）
    StepHeight = 1.5,       -- 低于此高度的障碍/台阶视为可直接走过（含地面）
    MaxCells = 220,         -- 单轴栅格节点上限，防止超大范围爆内存/卡主线程
    MaxExpansions = 60000,  -- A* 扩展节点上限，超出按 NoPath 处理
}

local SQRT2 = math.sqrt(2)

local function mergeParams(params)
    local p = {}
    for key, value in pairs(defaults) do
        p[key] = value
    end
    if params ~= nil then
        if type(params) ~= "table" then
            error("[Pathfinding] params must be a table", 3)
        end
        for key, value in pairs(params) do
            if defaults[key] ~= nil then
                if key == "AgentCanJump" then
                    p[key] = value and true or false
                elseif type(value) ~= "number" or value ~= value then
                    error("[Pathfinding] " .. key .. " must be a number", 3)
                else
                    p[key] = value
                end
            end
        end
    end
    p.CellSize = math.max(0.5, p.CellSize)
    p.AgentRadius = math.max(0, p.AgentRadius)
    p.AgentHeight = math.max(0.5, p.AgentHeight)
    p.MaxDistance = math.max(p.CellSize, p.MaxDistance)
    p.MaxCells = math.max(2, math.floor(p.MaxCells))
    p.StepHeight = math.clamp(p.StepHeight, 0, p.AgentHeight - 0.1)
    return p
end

function Pathfinding.new(owner)
    return setmetatable({m_game = owner}, Pathfinding)
end

function Pathfinding:CreatePath(params)
    return setmetatable({
        m_game = self.m_game,
        m_params = mergeParams(params),
        m_waypoints = {},
        Status = "NoPath",
    }, Path)
end

-- 便捷接口：一步完成 CreatePath + ComputeAsync，返回航点数组与状态。
function Pathfinding:FindPath(startPosition, finishPosition, params)
    local path = self:CreatePath(params)
    path:ComputeAsync(startPosition, finishPosition)
    return path:GetWaypoints(), path.Status
end

-- 计算一个轴上的规划边界：返回下界与节点数，并在超过 MaxCells 时以中点为中心收缩。
local function axisBounds(a, b, cell, margin, maxCells)
    local lo = math.min(a, b) - margin
    local hi = math.max(a, b) + margin
    local cells = math.floor((hi - lo) / cell) + 1
    if cells > maxCells then
        local center = (a + b) / 2
        local half = (maxCells - 1) * cell / 2
        lo = center - half
        cells = maxCells
    end
    return lo, cells
end

-- 收集落在规划区域与身体高度带内的障碍 AABB（世界 XZ 矩形）。
local function collectObstacles(game, params, planY, regionMinX, regionMaxX, regionMinZ, regionMaxZ)
    local obstacles = {}
    local workspace = game and game.Workspace
    if workspace == nil then
        return obstacles
    end
    -- 排除本地角色自身的部件，避免把自己当障碍。
    local excluded = {}
    local localPlayer = game.Players and game.Players.LocalPlayer
    local character = localPlayer and localPlayer.Character
    if character then
        excluded[character] = true
        for _, descendant in ipairs(character:GetDescendants()) do
            excluded[descendant] = true
        end
    end
    local bandBottom = planY - params.AgentHeight / 2 + params.StepHeight
    local bandTop = planY + params.AgentHeight / 2
    for _, object in ipairs(workspace:GetDescendants()) do
        if object.m_isPart and not excluded[object] and object.CanCollide ~= false then
            local size = object.Size
            local position = object.Position
            if Vector3.is(size) and Vector3.is(position) then
                local minY = position.Y - size.Y / 2
                local maxY = position.Y + size.Y / 2
                -- 顶面在脚下台阶高度以内的（地面/矮台阶）不阻挡。
                if maxY > bandBottom and minY < bandTop then
                    local minX = position.X - size.X / 2
                    local maxX = position.X + size.X / 2
                    local minZ = position.Z - size.Z / 2
                    local maxZ = position.Z + size.Z / 2
                    if maxX >= regionMinX and minX <= regionMaxX
                        and maxZ >= regionMinZ and minZ <= regionMaxZ then
                        obstacles[#obstacles + 1] = {minX, maxX, minZ, maxZ}
                    end
                end
            end
        end
    end
    return obstacles
end

local function nodeWorldX(loX, cell, gx)
    return loX + gx * cell
end

local function heapPush(heap, id, f)
    local size = #heap + 1
    heap[size] = {id = id, f = f}
    local index = size
    while index > 1 do
        local parent = math.floor(index / 2)
        if heap[parent].f <= heap[index].f then
            break
        end
        heap[parent], heap[index] = heap[index], heap[parent]
        index = parent
    end
end

local function heapPop(heap)
    local size = #heap
    if size == 0 then
        return nil
    end
    local top = heap[1]
    heap[1] = heap[size]
    heap[size] = nil
    size -= 1
    local index = 1
    while true do
        local left = index * 2
        local right = left + 1
        local smallest = index
        if left <= size and heap[left].f < heap[smallest].f then
            smallest = left
        end
        if right <= size and heap[right].f < heap[smallest].f then
            smallest = right
        end
        if smallest == index then
            break
        end
        heap[index], heap[smallest] = heap[smallest], heap[index]
        index = smallest
    end
    return top
end

function Path:ComputeAsync(startPosition, finishPosition)
    if not Vector3.is(startPosition) or not Vector3.is(finishPosition) then
        error("[Pathfinding] ComputeAsync expects two Vector3 positions", 2)
    end
    local params = self.m_params
    local cell = params.CellSize
    local planY = startPosition.Y

    -- 规划区域：起点-终点包围盒向外扩 MaxDistance，并各轴限制到 MaxCells。
    local loX, cellsX = axisBounds(startPosition.X, finishPosition.X, cell, params.MaxDistance, params.MaxCells)
    local loZ, cellsZ = axisBounds(startPosition.Z, finishPosition.Z, cell, params.MaxDistance, params.MaxCells)
    local hiX = loX + (cellsX - 1) * cell
    local hiZ = loZ + (cellsZ - 1) * cell

    local function toNode(x, z)
        local gx = math.floor((x - loX) / cell + 0.5)
        local gz = math.floor((z - loZ) / cell + 0.5)
        return math.clamp(gx, 0, cellsX - 1), math.clamp(gz, 0, cellsZ - 1)
    end

    -- 起点或终点落在规划范围之外（两点相距超过栅格可表示的跨度）时直接判为无路，
    -- 避免返回被截断的错误路径；此时调用方应改用更大的 MaxDistance 或直线模式。
    if startPosition.X < loX - cell or startPosition.X > hiX + cell
        or startPosition.Z < loZ - cell or startPosition.Z > hiZ + cell
        or finishPosition.X < loX - cell or finishPosition.X > hiX + cell
        or finishPosition.Z < loZ - cell or finishPosition.Z > hiZ + cell then
        self.Status = "NoPath"
        self.m_waypoints = {}
        return self.Status
    end

    -- 收集障碍并栅格化为阻挡格（节点被任一外扩障碍矩形覆盖即阻挡）。
    local obstacles = collectObstacles(self.m_game, params, planY,
        loX - cell, hiX + cell, loZ - cell, hiZ + cell)
    local blocked = {}
    local function index(gx, gz)
        return gx * cellsZ + gz
    end
    local radius = params.AgentRadius
    for _, rect in ipairs(obstacles) do
        local gxMin = math.max(0, math.ceil((rect[1] - radius - loX) / cell))
        local gxMax = math.min(cellsX - 1, math.floor((rect[2] + radius - loX) / cell))
        local gzMin = math.max(0, math.ceil((rect[3] - radius - loZ) / cell))
        local gzMax = math.min(cellsZ - 1, math.floor((rect[4] + radius - loZ) / cell))
        for gx = gxMin, gxMax do
            local base = gx * cellsZ
            for gz = gzMin, gzMax do
                blocked[base + gz] = true
            end
        end
    end
    local function isBlocked(gx, gz)
        if gx < 0 or gx >= cellsX or gz < 0 or gz >= cellsZ then
            return true
        end
        return blocked[gx * cellsZ + gz] == true
    end

    -- 起点所在节点强制可通行（智能体就站在那里）。
    local startX, startZ = toNode(startPosition.X, startPosition.Z)
    blocked[index(startX, startZ)] = nil

    -- 目标节点：若被阻挡，在附近找最近的可通行节点，并标记为 ClosestNoPath。
    local goalX, goalZ = toNode(finishPosition.X, finishPosition.Z)
    local targetBlocked = isBlocked(goalX, goalZ)
    if targetBlocked then
        local found = false
        local bestDistance = math.huge
        local searchRadius = math.max(2, math.ceil(radius / cell) + 4)
        for dgx = -searchRadius, searchRadius do
            for dgz = -searchRadius, searchRadius do
                local gx = goalX + dgx
                local gz = goalZ + dgz
                if not isBlocked(gx, gz) then
                    local distance = dgx * dgx + dgz * dgz
                    if distance < bestDistance then
                        bestDistance = distance
                        goalX, goalZ = gx, gz
                        found = true
                    end
                end
            end
        end
        if not found then
            self.Status = "NoPath"
            self.m_waypoints = {}
            return self.Status
        end
    end

    -- A*（8 邻接，八分距离启发，禁止穿过阻挡角的对角移动）。
    local goalId = index(goalX, goalZ)
    local startId = index(startX, startZ)
    local function heuristic(gx, gz)
        local dx = math.abs(gx - goalX)
        local dz = math.abs(gz - goalZ)
        return (dx + dz) + (SQRT2 - 2) * math.min(dx, dz)
    end
    local gScore = {[startId] = 0}
    local cameFrom = {}
    local nodeGx = {[startId] = startX}
    local nodeGz = {[startId] = startZ}
    local closed = {}
    local heap = {}
    heapPush(heap, startId, heuristic(startX, startZ))
    local neighbors = {
        {1, 0, 1}, {-1, 0, 1}, {0, 1, 1}, {0, -1, 1},
        {1, 1, SQRT2}, {1, -1, SQRT2}, {-1, 1, SQRT2}, {-1, -1, SQRT2},
    }
    local expansions = 0
    local reached = false
    while true do
        local current = heapPop(heap)
        if current == nil then
            break
        end
        local id = current.id
        if not closed[id] then
            closed[id] = true
            if id == goalId then
                reached = true
                break
            end
            expansions += 1
            if expansions > params.MaxExpansions then
                break
            end
            local gx = nodeGx[id]
            local gz = nodeGz[id]
            local baseScore = gScore[id]
            for _, step in ipairs(neighbors) do
                local dx = step[1]
                local dz = step[2]
                local nx = gx + dx
                local nz = gz + dz
                if not isBlocked(nx, nz) then
                    -- 对角移动需两个相邻正交格均可通行，避免擦角穿墙。
                    if dx == 0 or dz == 0 or (not isBlocked(gx + dx, gz) and not isBlocked(gx, gz + dz)) then
                        local nid = index(nx, nz)
                        if not closed[nid] then
                            local tentative = baseScore + step[3]
                            if gScore[nid] == nil or tentative < gScore[nid] then
                                gScore[nid] = tentative
                                cameFrom[nid] = id
                                nodeGx[nid] = nx
                                nodeGz[nid] = nz
                                heapPush(heap, nid, tentative + heuristic(nx, nz))
                            end
                        end
                    end
                end
            end
        end
    end

    if not reached then
        self.Status = "NoPath"
        self.m_waypoints = {}
        return self.Status
    end

    -- 回溯节点路径。
    local nodes = {}
    local cursor = goalId
    while cursor ~= nil do
        table.insert(nodes, 1, {nodeGx[cursor], nodeGz[cursor]})
        cursor = cameFrom[cursor]
    end

    -- 视线平滑：尽量用直线连接，去掉可直达的中间节点。
    local function lineClear(ax, az, bx, bz)
        local dx = bx - ax
        local dz = bz - az
        local steps = math.max(math.abs(dx), math.abs(dz))
        if steps == 0 then
            return not isBlocked(ax, az)
        end
        for i = 0, steps do
            local gx = math.floor(ax + dx * i / steps + 0.5)
            local gz = math.floor(az + dz * i / steps + 0.5)
            if isBlocked(gx, gz) then
                return false
            end
        end
        return true
    end
    local smoothed = {nodes[1]}
    local anchor = 1
    while anchor < #nodes do
        local furthest = anchor + 1
        for candidate = #nodes, anchor + 2, -1 do
            local a = nodes[anchor]
            local b = nodes[candidate]
            if lineClear(a[1], a[2], b[1], b[2]) then
                furthest = candidate
                break
            end
        end
        table.insert(smoothed, nodes[furthest])
        anchor = furthest
    end

    -- 节点转世界坐标；端点替换为精确的起点/终点，提升贴合度。
    local waypoints = {}
    for i, node in ipairs(smoothed) do
        waypoints[i] = {
            Position = Vector3.new(nodeWorldX(loX, cell, node[1]), planY, nodeWorldX(loZ, cell, node[2])),
            Action = "Walk",
        }
    end
    waypoints[1] = {Position = startPosition, Action = "Walk"}
    if not targetBlocked then
        waypoints[#waypoints] = {Position = finishPosition, Action = "Walk"}
    end
    if #waypoints < 2 then
        local endPosition = finishPosition
        if targetBlocked then
            endPosition = waypoints[1].Position
        end
        waypoints = {
            {Position = startPosition, Action = "Walk"},
            {Position = endPosition, Action = "Walk"},
        }
    end

    self.m_waypoints = waypoints
    self.Status = if targetBlocked then "ClosestNoPath" else "Success"
    return self.Status
end

function Path:GetWaypoints()
    local copy = {}
    for index, waypoint in ipairs(self.m_waypoints) do
        copy[index] = {Position = waypoint.Position, Action = waypoint.Action}
    end
    return copy
end

return Pathfinding
