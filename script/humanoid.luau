local Instance = require("instance")
local BinaryStream = require("binary_stream")
local Scheduler = require("scheduler")
local CFrame = require("cframe")
local Vector3 = require("vector3")
local Signal = require("signal")
local Runtime = require("roblox_runtime")
local Task = require("task")
local Humanoid = {}
Humanoid.__newindex = Instance.__newindex
Humanoid.__tostring = Instance.__tostring

local equipTimeoutSeconds = 15
local sendOptions = {priority = 2, reliability = 3, channel = 0, joinData = false}
local removeDeprecatedBool = 0x00010000
local r6RightGrip = CFrame.new(0, -1, 0, 1, 0, 0, 0, 0, 1, 0, -1, 0)
local r15RightGrip = CFrame.new(0, -0.2, 0, 1, 0, 0, 0, 0, 1, 0, -1, 0)

local function writeReference(stream, object)
    stream:writeVarUInt(object.wireScope)
    stream:writeUInt32(object.index)
end

local function writeParent(stream, tool, parent, propertyId)
    stream:writeUInt8(0x03)
    writeReference(stream, tool)
    stream:writeUInt16(propertyId)
    stream:writeUInt8(0) -- C2S hasVersion=false
    writeReference(stream, parent)
end

local function localContext(self)
    local owner = self.m_game
    if owner == nil or self.m_destroyed or self.m_generation ~= owner.m_generation
        or self.m_reference == nil or owner:FindByReference(self.m_reference) ~= self then
        error("[Humanoid] tool operations require a Humanoid from the active session", 3)
    end
    local player = owner.Players.LocalPlayer
    local character = self.Parent
    if player == nil or character == nil or player.Character ~= character then
        error("[Humanoid] tool operations require LocalPlayer's current Character", 3)
    end
    local backpack = player:FindFirstChildOfClass("Backpack")
    if backpack == nil or backpack.m_reference == nil then
        error("[Humanoid] LocalPlayer.Backpack has not replicated yet", 3)
    end
    return owner, player, character, backpack
end

local function checkTool(tool, owner, character, backpack)
    if not Instance.is(tool) or tool.ClassName ~= "Tool" or tool.m_game ~= owner
        or tool.m_destroyed or tool.m_generation ~= owner.m_generation
        or tool.m_reference == nil or owner:FindByReference(tool.m_reference) ~= tool then
        error("[Humanoid] EquipTool expects a replicated Tool from the active session", 3)
    end
    local ancestor = tool.Parent
    while ancestor and ancestor ~= backpack and ancestor ~= character
        and ancestor ~= owner.Workspace and ancestor.ClassName ~= "Model" do
        ancestor = ancestor.Parent
    end
    if ancestor ~= backpack and ancestor ~= character and ancestor ~= owner.Workspace then
        error("[Humanoid] Tool must belong to LocalPlayer's Backpack, Character or Workspace", 3)
    end
end

function Humanoid.__index(self, key)
    if key == "RootPart" then
        local character = self.Parent
        if character == nil then
            return nil
        end
        local root = character:FindFirstChild("HumanoidRootPart")
        if root and root:IsA("BasePart") then
            return root
        end
        return nil
    end
    return Humanoid[key] or Instance.__index(self, key)
end

function Humanoid.new(owner)
    local self = setmetatable(Instance.create("Humanoid", owner), Humanoid)
    self.m_toolOperations = {}
    self.m_toolWorkerRunning = false
    self.m_moveToken = 0
    self.MoveToFinished = Signal.new("Humanoid.MoveToFinished")
    self.RigType = {value = 0} -- Humanoid constructor default: R6.
    return self
end

function Humanoid:EquipTool(tool)
    local owner, _, character, backpack = localContext(self)
    checkTool(tool, owner, character, backpack)
    self:_QueueToolOperation({kind = "equip", tool = tool})
end

function Humanoid:UnequipTools()
    localContext(self)
    self:_QueueToolOperation({kind = "unequip"})
end

function Humanoid:_QueueToolOperation(operation)
    if not Scheduler.IsRunning() then
        error("[Humanoid] tool operations require the LocalScript scheduler", 3)
    end
    table.insert(self.m_toolOperations, operation)
    if self.m_toolWorkerRunning then
        return
    end
    self.m_toolWorkerRunning = true
    Scheduler.Spawn(function()
        local ok, message = pcall(self._RunToolOperations, self)
        table.clear(self.m_toolOperations)
        self.m_toolWorkerRunning = false
        if not ok then
            error(message, 0)
        end
    end, nil, "Humanoid tool operations")
end

function Humanoid:_RunToolOperations()
    local player = self.m_game.Players.LocalPlayer
    if self.m_destroyed or player == nil or player.Character ~= self.Parent then
        return
    end
    local owner, _, character, backpack = localContext(self)
    while #self.m_toolOperations > 0 do
        if self.m_destroyed or player.Character ~= character or self.Parent ~= character then
            return
        end
        local operation = table.remove(self.m_toolOperations, 1)
        local tool = operation.tool
        if tool then
            checkTool(tool, owner, character, backpack)
            if tool.Parent == character then
                continue
            end
        end
        self:_UnequipTools(owner, character, backpack)
        if operation.kind == "unequip" then
            continue
        end

        local ancestor = tool.Parent
        while ancestor ~= backpack and ancestor ~= owner.Workspace do
            ancestor = ancestor.Parent
        end
        if ancestor == owner.Workspace then
            -- Native equipTool uses this RPC for a Tool already in Workspace.
            local event = owner.m_schema.classes[self.m_classId].eventsByName.ServerEquipTool
            if event == nil or event.argumentCount ~= 1
                or (event.arguments[1].type ~= 0x1C and event.arguments[1].type ~= 0x45) then
                error("[Humanoid] Schema must provide ServerEquipTool(Instance)")
            end
            if not owner:FireServer(self, event, table.pack(tool)) then
                error("[Humanoid] could not queue ServerEquipTool")
            end
            local equipped = Scheduler.Await(function()
                if self.m_destroyed or tool.m_destroyed or player.Character ~= character
                    or self.Parent ~= character then
                    return true, false
                end
                return tool.Parent == character, true
            end, equipTimeoutSeconds)
            if equipped == false then
                return
            elseif equipped == nil then
                error("[Humanoid] EquipTool timed out waiting for Tool.Parent = Character: " .. tool.Name)
            end
            continue
        end

        local handName = if self.RigType.value == 0 then "Right Arm" else "RightHand"
        local hand = character:FindFirstChild(handName)
        local handle = tool:FindFirstChild("Handle")
        if tool.RequiresHandle and (hand == nil or handle == nil) then
            -- The Tool can arrive before its Handle or the character's limbs.
            local ready = Scheduler.Await(function()
                if self.m_destroyed or tool.m_destroyed or player.Character ~= character then
                    return true, false
                end
                hand = character:FindFirstChild(handName)
                handle = tool:FindFirstChild("Handle")
                return hand ~= nil and handle ~= nil, true
            end, equipTimeoutSeconds)
            if ready == false then
                return
            elseif ready == nil then
                error("[Humanoid] EquipTool timed out waiting for " .. handName .. " and Handle")
            end
            checkTool(tool, owner, character, backpack)
        end

        -- Backpack equip is Parent replication followed by a client-created RightGrip.
        local stream = BinaryStream.new()
        stream:writeUInt8(0x83)
        writeParent(stream, tool, character, owner.m_schema.parentPropertyId)
        local grip
        if hand and handle then
            local c0 = r6RightGrip
            if self.RigType.value ~= 0 then
                local attachment = character:FindFirstChild("RightGripAttachment", true)
                c0 = if attachment then attachment.CFrame else r15RightGrip
            end
            local class = owner.m_schema.classesByName.Weld
            local properties = class.propertiesByName
            if properties.Part0.type ~= 0x1C or properties.Part1.type ~= 0x1C
                or properties.C0.type ~= 0x1B or properties.C1.type ~= 0x1B
                or properties.Name.type ~= 0x31 then
                error("[Humanoid] unsupported Weld Schema")
            end
            grip = owner:_CreateLocalInstance(class.id)
            grip.Name = "RightGrip"
            grip.Part0 = hand
            grip.Part1 = handle
            grip.C0 = c0
            grip.C1 = tool.Grip
            grip.Enabled = true
            grip.EnableSkinning = true

            stream:writeUInt8(0x02) -- NewObject
            writeReference(stream, grip)
            stream:writeUInt16(class.id)
            if bit32.band(GetServerCapabilities().low, removeDeprecatedBool) == 0 then
                stream:writeUInt8(0) -- remoteDeleteOnDisconnect_deprecated(Weld)
            end
            stream:writeUInt8(properties.Part0.id - class.firstPropertyId)
            writeReference(stream, hand)
            stream:writeUInt8(properties.Part1.id - class.firstPropertyId)
            writeReference(stream, handle)
            stream:writeUInt8(0xFF)
            stream:writeUInt8(properties.C0.id - class.firstPropertyId)
            CFrame.Write(stream, c0, true)
            stream:writeUInt8(properties.C1.id - class.firstPropertyId)
            CFrame.Write(stream, tool.Grip, true)
            stream:writeUInt8(properties.Name.id - class.firstPropertyId)
            stream:writeString("RightGrip") -- FixedDictionaryString's literal form.
            stream:writeUInt8(0xFF)
            writeReference(stream, hand) -- Weld.Parent; no shared strings or Model intent.
        end
        stream:writeUInt8(0)
        if not SendPacket(buffer.tostring(stream:getBuffer()), sendOptions) then
            if grip then
                grip:Destroy()
            end
            error("[Humanoid] could not queue EquipTool")
        end
        tool.Parent = character
        if grip then
            grip.Parent = hand
            tool.m_clientGrip = grip
        end
    end
end

function Humanoid:_UnequipTools(owner, character, backpack)
    local tools = {}
    for _, child in ipairs(character:GetChildren()) do
        if child.ClassName == "Tool" then
            table.insert(tools, child)
        end
    end
    if #tools == 0 then
        return
    end
    local stream = BinaryStream.new()
    stream:writeUInt8(0x83)
    for _, tool in ipairs(tools) do
        writeParent(stream, tool, backpack, owner.m_schema.parentPropertyId)
        local grip = tool.m_clientGrip
        if grip and not grip.m_destroyed then
            stream:writeUInt8(0x01) -- DeleteInstance, only our locally created joint.
            writeReference(stream, grip)
        end
    end
    stream:writeUInt8(0)
    if not SendPacket(buffer.tostring(stream:getBuffer()), sendOptions) then
        error("[Humanoid] could not queue UnequipTools")
    end
    for _, tool in ipairs(tools) do
        tool.Parent = backpack
        local grip = tool.m_clientGrip
        if grip then
            grip:Destroy()
            tool.m_clientGrip = nil
        end
    end
end

-- 移动/攻击共用的上下文校验：要求本地玩家当前角色的 Humanoid 及其 HumanoidRootPart。
local function characterContext(self)
    local owner = self.m_game
    if owner == nil or self.m_destroyed or self.m_generation ~= owner.m_generation
        or self.m_reference == nil or owner:FindByReference(self.m_reference) ~= self then
        error("[Humanoid] movement requires a Humanoid from the active session", 3)
    end
    local player = owner.Players.LocalPlayer
    local character = self.Parent
    if player == nil or character == nil or player.Character ~= character then
        error("[Humanoid] movement requires LocalPlayer's current Character", 3)
    end
    local root = self.RootPart
    if root == nil then
        error("[Humanoid] HumanoidRootPart has not replicated yet", 3)
    end
    return owner, player, character, root
end

-- 把 Vector3 / BasePart / Model / Player 解析为世界坐标；无法解析时返回 nil。
local function resolvePosition(target, owner)
    if Vector3.is(target) then
        return target
    end
    if not Instance.is(target) then
        return nil
    end
    if target.ClassName == "Player" then
        local character = target.Character
        if character == nil then
            return nil
        end
        target = character
    end
    if target.m_isPart then
        return target.Position
    end
    local root = target:FindFirstChild("HumanoidRootPart")
    if root and root.m_isPart then
        return root.Position
    end
    for _, descendant in ipairs(target:GetDescendants()) do
        if descendant.m_isPart then
            return descendant.Position
        end
    end
    return nil
end

-- 让角色正面（LookVector = -Z）朝向水平方向 dir；无水平分量则保留原朝向。
local function facingCFrame(current, position, dirX, dirZ)
    if dirX * dirX + dirZ * dirZ > 1e-8 then
        local yaw = math.atan2(-dirX, -dirZ)
        return CFrame.fromOrientation(0, yaw, 0):WithPosition(position)
    end
    return current:WithPosition(position)
end

local moveSendInterval = 1 / 30 -- 物理快照发送节流（本地每帧更新 CFrame，按此频率发包）

-- 把动画参数解析为可播放的 AnimationTrack。spec 可为：
--   AnimationId 字符串 / Animation 实例 / 已加载的 AnimationTrack。
-- 返回 (track, owns)：owns 为 true 表示由本函数创建、结束时应 Destroy。
-- 无 Animator 或参数非法时返回 (nil, false)，动画是可选项，不影响移动/转向本身。
local function resolveAnimationTrack(humanoid, spec)
    if spec == nil then
        return nil, false
    end
    if Instance.is(spec) and spec.ClassName == "AnimationTrack" then
        return spec, false -- 用户自管的轨道，不归我们销毁
    end
    local animator = humanoid:FindFirstChildOfClass("Animator")
    if animator == nil then
        return nil, false
    end
    local animation
    if type(spec) == "string" then
        if spec == "" then
            return nil, false
        end
        animation = Instance.new("Animation")
        animation.AnimationId = spec
    elseif Instance.is(spec) and spec.ClassName == "Animation" then
        animation = spec
    else
        return nil, false
    end
    local ok, track = pcall(animator.LoadAnimation, animator, animation)
    if ok and track then
        return track, true
    end
    return nil, false
end

local function startAnimation(track)
    if track == nil then
        return
    end
    pcall(function()
        track.Looped = true
        track:Play()
    end)
end

local function stopAnimation(track, owns)
    if track == nil then
        return
    end
    pcall(function()
        if owns then
            track:Destroy() -- Destroy 内部会先 Stop
        else
            track:Stop()
        end
    end)
end

-- 沿寻路航点把本地角色移动到目标；挂起直到到达或失败，返回是否到达，并触发 MoveToFinished。
-- 注意：与 Roblox 不同，本方法内置寻路且会挂起当前协程（走到才返回）。
function Humanoid:MoveTo(target, options)
    if not Scheduler.CanYield() then
        error("[Humanoid] MoveTo must run inside a LocalScript or Signal callback", 2)
    end
    local owner, player, character, root = characterContext(self)
    options = options or {}
    if type(options) ~= "table" then
        error("[Humanoid] MoveTo options must be a table", 2)
    end
    local goal = resolvePosition(target, owner)
    if goal == nil then
        error("[Humanoid] MoveTo target must be a Vector3, BasePart, Model or Player", 2)
    end

    local walkSpeed = options.WalkSpeed
    if type(walkSpeed) ~= "number" then
        walkSpeed = if type(self.WalkSpeed) == "number" then self.WalkSpeed else 16
    end
    if walkSpeed <= 0 then
        walkSpeed = 16
    end
    local reachDistance = if type(options.ReachedDistance) == "number" then options.ReachedDistance else 2

    -- 取得航点：直线模式或寻路模式。
    local waypoints
    if options.Direct then
        waypoints = {{Position = root.Position}, {Position = goal}}
    else
        local service = owner:GetService("PathfindingService")
        local path = service:CreatePath(options.AgentParams or options)
        path:ComputeAsync(root.Position, goal)
        if path.Status == "NoPath" then
            if options.FallbackDirect then
                waypoints = {{Position = root.Position}, {Position = goal}}
            else
                self.MoveToFinished:Fire(false)
                return false
            end
        else
            waypoints = path:GetWaypoints()
        end
    end
    if #waypoints < 2 then
        self.MoveToFinished:Fire(true)
        return true
    end

    -- 取消此前尚在进行的 MoveTo。
    self.m_moveToken += 1
    local token = self.m_moveToken

    local waypointIndex = 2
    local reached = false
    local finished = false
    local sendAccumulator = 0

    -- 可选走路动画：移动期间循环播放，返回前停止。
    local animTrack, ownsAnim = resolveAnimationTrack(self, options.Animation)
    startAnimation(animTrack)

    local connection
    local function stop()
        if connection then
            connection:Disconnect()
            connection = nil
        end
    end

    connection = Runtime.RunService:BindToSimulation(function(dt)
        if finished or dt <= 0 then
            return
        end
        if self.m_moveToken ~= token or self.m_destroyed
            or player.Character ~= character or self.Parent ~= character then
            finished = true
            return
        end
        local activeRoot = self.RootPart
        if activeRoot == nil then
            finished = true
            return
        end
        local position = activeRoot.Position
        local waypoint = waypoints[waypointIndex].Position
        local isLast = waypointIndex >= #waypoints
        local offset = waypoint - position
        local distance = offset.Magnitude
        local step = math.min(walkSpeed * dt, distance)
        local velocity = Vector3.new()
        local newPosition = position
        if distance > 1e-4 then
            local movement = offset * (step / distance)
            newPosition = position + movement
            activeRoot.CFrame = facingCFrame(activeRoot.CFrame, newPosition, movement.X, movement.Z)
            if step < distance then
                velocity = movement * (1 / dt)
            end
        end
        -- 到达判定：最后一个航点用 reachDistance，中间航点放宽到本帧步长。
        local arriveTolerance = if isLast then reachDistance else math.max(reachDistance, walkSpeed * dt + 0.1)
        if distance <= arriveTolerance then
            if isLast then
                activeRoot.CFrame = activeRoot.CFrame:WithPosition(waypoint)
                velocity = Vector3.new()
                reached = true
                finished = true
            else
                waypointIndex += 1
            end
        end
        activeRoot.AssemblyLinearVelocity = velocity
        activeRoot.AssemblyAngularVelocity = Vector3.new()
        sendAccumulator += dt
        if finished or sendAccumulator >= moveSendInterval then
            sendAccumulator = 0
            owner:AyncPart(activeRoot)
        end
    end)

    -- 超时上限：按路径总长估算，留出三倍余量。
    local timeout = options.Timeout
    if type(timeout) ~= "number" then
        local length = 0
        for index = 2, #waypoints do
            length += (waypoints[index].Position - waypoints[index - 1].Position).Magnitude
        end
        timeout = length / walkSpeed * 3 + 5
    end

    Scheduler.Await(function()
        return finished
    end, timeout, stop)
    stop()

    if not finished then
        -- 超时：就地停下并广播零速度快照。
        self.m_moveToken += 1
        reached = false
        if not self.m_destroyed and player.Character == character and self.Parent == character then
            local activeRoot = self.RootPart
            if activeRoot then
                activeRoot.AssemblyLinearVelocity = Vector3.new()
                activeRoot.AssemblyAngularVelocity = Vector3.new()
                pcall(owner.AyncPart, owner, activeRoot)
            end
        end
    end
    stopAnimation(animTrack, ownsAnim)
    self.MoveToFinished:Fire(reached)
    return reached
end

-- 面向目标并挥动已装备的武器 Tool（Activate -> 保持 -> Deactivate）。
-- 返回是否发出了一次攻击；未装备 Tool 时返回 false，便于在循环中调用。
function Humanoid:Attack(target, options)
    if not Scheduler.CanYield() then
        error("[Humanoid] Attack must run inside a LocalScript or Signal callback", 2)
    end
    local owner, player, character, root = characterContext(self)
    options = options or {}
    if type(options) ~= "table" then
        error("[Humanoid] Attack options must be a table", 2)
    end

    -- 选择武器：显式指定或角色当前已装备的第一个 Tool。
    local tool = options.Tool
    if tool ~= nil then
        if not Instance.is(tool) or tool.ClassName ~= "Tool" or tool.Parent ~= character then
            error("[Humanoid] Attack Tool must be a Tool currently equipped on the Character", 2)
        end
    else
        for _, child in ipairs(character:GetChildren()) do
            if child.ClassName == "Tool" then
                tool = child
                break
            end
        end
    end
    if tool == nil then
        return false
    end

    -- 面向目标（可用 options.Face = false 关闭）。
    if options.Face ~= false and target ~= nil then
        local goal = resolvePosition(target, owner)
        if goal then
            local position = root.Position
            local dirX = goal.X - position.X
            local dirZ = goal.Z - position.Z
            if dirX * dirX + dirZ * dirZ > 1e-6 then
                root.CFrame = facingCFrame(root.CFrame, position, dirX, dirZ)
                root.AssemblyLinearVelocity = Vector3.new()
                root.AssemblyAngularVelocity = Vector3.new()
                owner:AyncPart(root)
            end
        end
    end

    tool:Activate()
    local hold = if type(options.HoldSeconds) == "number" then options.HoldSeconds else 0.1
    if hold > 0 then
        Task.wait(hold)
        if self.m_destroyed or player.Character ~= character or tool.Parent ~= character then
            return true
        end
    end
    tool:Deactivate()
    return true
end

-- 把角度规整到 (-pi, pi]，用于取最短转向方向。
local function wrapAngle(angle)
    return (angle + math.pi) % (2 * math.pi) - math.pi
end

-- 让本地角色水平转向目标。target 可为：
--   数字           —— 绝对朝向角（度，等于 Orientation.Y）；
--   Vector3/部件/Model/Player —— 朝向该点。
-- 默认瞬间转向并发一帧快照；options.TurnSpeed（度/秒）> 0 时按该角速度平滑转向并挂起到完成。
-- 返回是否完成转向：目标与自身重合（无法定方向）返回 false，平滑模式超时/被打断返回 false。
function Humanoid:TurnTo(target, options)
    local owner, player, character, root = characterContext(self)
    options = options or {}
    if type(options) ~= "table" then
        error("[Humanoid] TurnTo options must be a table", 2)
    end

    -- 目标朝向角（弧度，与 CFrame.fromOrientation(0, yaw, 0) 同一约定）。
    local targetYaw
    if type(target) == "number" then
        if target ~= target then
            error("[Humanoid] TurnTo heading must be a valid number", 2)
        end
        targetYaw = math.rad(target)
    else
        local goal = resolvePosition(target, owner)
        if goal == nil then
            error("[Humanoid] TurnTo target must be a number, Vector3, BasePart, Model or Player", 2)
        end
        local position = root.Position
        local dirX = goal.X - position.X
        local dirZ = goal.Z - position.Z
        if dirX * dirX + dirZ * dirZ <= 1e-8 then
            return false -- 目标与自身水平重合，无法确定朝向
        end
        targetYaw = math.atan2(-dirX, -dirZ)
    end

    local turnSpeed = options.TurnSpeed

    -- 瞬间转向：取消进行中的移动/转向循环，直接设朝向并发快照。
    if type(turnSpeed) ~= "number" or turnSpeed <= 0 then
        self.m_moveToken += 1
        root.CFrame = CFrame.fromOrientation(0, targetYaw, 0):WithPosition(root.Position)
        root.AssemblyLinearVelocity = Vector3.new()
        root.AssemblyAngularVelocity = Vector3.new()
        owner:AyncPart(root)
        return true
    end

    -- 平滑转向：按角速度逐帧逼近目标朝向，挂起当前协程直到完成。
    if not Scheduler.CanYield() then
        error("[Humanoid] TurnTo with TurnSpeed must run inside a LocalScript or Signal callback", 2)
    end
    local tolerance = if type(options.Tolerance) == "number" then options.Tolerance else 1
    local toleranceRad = math.rad(math.max(0, tolerance))
    local rate = math.rad(turnSpeed)

    self.m_moveToken += 1
    local token = self.m_moveToken
    local reached = false
    local finished = false
    local sendAccumulator = 0

    -- 可选转身动画：转向期间循环播放，返回前停止（仅平滑模式）。
    local animTrack, ownsAnim = resolveAnimationTrack(self, options.Animation)
    startAnimation(animTrack)

    local connection
    local function stop()
        if connection then
            connection:Disconnect()
            connection = nil
        end
    end

    connection = Runtime.RunService:BindToSimulation(function(dt)
        if finished or dt <= 0 then
            return
        end
        if self.m_moveToken ~= token or self.m_destroyed
            or player.Character ~= character or self.Parent ~= character then
            finished = true
            return
        end
        local activeRoot = self.RootPart
        if activeRoot == nil then
            finished = true
            return
        end
        local _, currentYaw = activeRoot.CFrame:ToOrientation()
        local diff = wrapAngle(targetYaw - currentYaw)
        local newYaw
        if math.abs(diff) <= toleranceRad then
            newYaw = targetYaw
            reached = true
            finished = true
        else
            local stepAngle = math.min(rate * dt, math.abs(diff))
            newYaw = currentYaw + (if diff >= 0 then stepAngle else -stepAngle)
        end
        activeRoot.CFrame = CFrame.fromOrientation(0, newYaw, 0):WithPosition(activeRoot.Position)
        activeRoot.AssemblyLinearVelocity = Vector3.new()
        activeRoot.AssemblyAngularVelocity = Vector3.new()
        sendAccumulator += dt
        if finished or sendAccumulator >= moveSendInterval then
            sendAccumulator = 0
            owner:AyncPart(activeRoot)
        end
    end)

    local timeout = options.Timeout
    if type(timeout) ~= "number" then
        local _, startYaw = root.CFrame:ToOrientation()
        timeout = math.abs(wrapAngle(targetYaw - startYaw)) / rate * 3 + 5
    end
    Scheduler.Await(function()
        return finished
    end, timeout, stop)
    stop()
    if not finished then
        self.m_moveToken += 1
        reached = false
    end
    stopAnimation(animTrack, ownsAnim)
    return reached
end

function Humanoid:Destroy()
    self.m_moveToken += 1
    table.clear(self.m_toolOperations)
    self.MoveToFinished:DisconnectAll()
    Instance.Destroy(self)
end

return Humanoid
