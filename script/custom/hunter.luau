-- 寻路 + 攻击 状态机示例。
-- 行为：装备武器 -> 锁定最近的敌人（名单匹配）-> 寻路靠近（追移动目标，周期重寻路）-> 近战攻击。
-- 依赖本项目接口：Humanoid:MoveTo(带 options.Until) / Humanoid:TurnTo / Tool:Activate / PathfindingService。
-- 攻击 = 面向目标(TurnTo) + Activate 手中物品，内联处理（本项目不提供 Attack 接口，贴合 Roblox 原生 API）。
--
-- 启用方式：把文件名加进 script/init.luau 顶部的 local_script，例如：
--     local local_script = {"hunter"}
--
-- 状态机：
--   SPAWN ─(角色就绪)→ EQUIP ─(武器在手)→ ACQUIRE
--   ACQUIRE ─有目标→ CHASE / ─无目标→ IDLE
--   CHASE ─进入攻击距离→ ATTACK / ─目标走远→ CHASE(重算) / ─目标没了→ ACQUIRE
--   ATTACK ─出攻击距离→ CHASE / ─武器掉了→ EQUIP / ─目标没了→ ACQUIRE
--   IDLE ─发现目标→ ACQUIRE
--   任意 ─角色消失→（结束本次 run，等 CharacterAdded 重新开始）

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

-------- 可调参数 --------
-- 敌我判定（名单匹配，按玩家 Name）：
--   ENEMIES 非空 → 只攻击名单内的玩家；ENEMIES 为空 → 除自己和 FRIENDS 外都算敌人。
--   FRIENDS 始终不攻击。
local ENEMIES = {}          -- 例：{"Noob123", "BadGuy"}
local FRIENDS = {}          -- 例：{"MyAlt", "Buddy"}
local WEAPON_NAME   = nil   -- 背包里武器 Tool 的名字；nil = 用背包/角色上的第一个 Tool
local WALK_ANIM_ID  = nil   -- 走路动画 AnimationId（如 "rbxassetid://507777826"）；nil = 不播
local ATTACK_RANGE  = 6     -- 进入攻击的水平距离
local RANGE_MARGIN  = 2     -- 迟滞：距离 > ATTACK_RANGE+MARGIN 才从 ATTACK 退回 CHASE
local REPATH_DIST   = 8     -- 目标相对寻路起点移动超过此距离就中断并重算路径
local COOLDOWN      = 0.8   -- 两次挥击的间隔（秒）
local ATTACK_HOLD   = 0.1   -- Activate 与 Deactivate 之间的保持时长（秒）；0 = 同帧收回
local TURN_SPEED    = 720   -- 攻击前摇的平滑转向角速度（度/秒）；nil 或 ≤0 = 瞬间转向
local SEARCH_WAIT   = 0.3   -- 无目标时的轮询间隔（秒）
local EQUIP_TIMEOUT = 10    -- 等待武器装备到手的上限（秒）
local WALK_SPEED    = nil   -- 移动速度；nil = 用 Humanoid.WalkSpeed，再退回 16
------------------------

local function toSet(list)
    local set = {}
    for _, name in ipairs(list) do
        set[name] = true
    end
    return set
end
local ENEMY_SET = toSet(ENEMIES)
local FRIEND_SET = toSet(FRIENDS)

local localPlayer = Players.LocalPlayer
while localPlayer == nil do
    RunService.Heartbeat:Wait()
    localPlayer = Players.LocalPlayer
end

local function horizontalDistance(a, b)
    local dx, dz = a.X - b.X, a.Z - b.Z
    return math.sqrt(dx * dx + dz * dz)
end

local function rootOf(character)
    if character == nil then
        return nil
    end
    local root = character:FindFirstChild("HumanoidRootPart")
    if root and root:IsA("BasePart") then
        return root
    end
    return nil
end

-- 目标有效：有角色、有 HumanoidRootPart，且（若 Health 已复制）血量 > 0。
local function isTargetAlive(player)
    local character = player and player.Character
    local root = rootOf(character)
    if root == nil then
        return false
    end
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    if humanoid then
        local health = humanoid.Health
        if type(health) == "number" and health <= 0 then
            return false
        end
    end
    return true
end

-- 敌我判定（名单匹配，按玩家 Name）。
local function isEnemy(player)
    if player == localPlayer then
        return false
    end
    if FRIEND_SET[player.Name] then
        return false -- 好友永远不打
    end
    if next(ENEMY_SET) ~= nil then
        return ENEMY_SET[player.Name] == true -- 指定了敌人名单：只打名单内的
    end
    return true -- 未指定敌人名单：除自己和好友外都算敌
end

local function pickNearestEnemy(fromPosition)
    local best, bestDistance
    for _, player in ipairs(Players:GetPlayers()) do
        if isEnemy(player) and isTargetAlive(player) then
            local distance = horizontalDistance(fromPosition, rootOf(player.Character).Position)
            if bestDistance == nil or distance < bestDistance then
                best, bestDistance = player, distance
            end
        end
    end
    return best
end

-- 找武器：优先角色身上已装备的 Tool，其次背包里的 Tool。
local function findWeapon(character, backpack)
    for _, child in ipairs(character:GetChildren()) do
        if child.ClassName == "Tool" and (WEAPON_NAME == nil or child.Name == WEAPON_NAME) then
            return child, true
        end
    end
    for _, child in ipairs(backpack:GetChildren()) do
        if child.ClassName == "Tool" and (WEAPON_NAME == nil or child.Name == WEAPON_NAME) then
            return child, false
        end
    end
    return nil, false
end

-- 返回角色当前已装备的武器 Tool（匹配 WEAPON_NAME，nil 则第一个 Tool），没有则 nil。
local function equippedWeapon(character)
    for _, child in ipairs(character:GetChildren()) do
        if child.ClassName == "Tool" and (WEAPON_NAME == nil or child.Name == WEAPON_NAME) then
            return child
        end
    end
    return nil
end

local function run(character)
    if localPlayer.Character ~= character then
        return
    end
    local humanoid = character:WaitForChild("Humanoid")
    local root = character:WaitForChild("HumanoidRootPart")
    local backpack = localPlayer:WaitForChild("Backpack")
    if localPlayer.Character ~= character then
        return
    end

    local target
    local state = "EQUIP"

    while localPlayer.Character == character do
        if state == "EQUIP" then
            local weapon, equipped = findWeapon(character, backpack)
            if weapon == nil then
                -- 武器还没到，等一会再找。
                RunService.Heartbeat:Wait()
            elseif equipped then
                state = "ACQUIRE"
            else
                humanoid:EquipTool(weapon)
                local deadline = os.clock() + EQUIP_TIMEOUT
                while localPlayer.Character == character
                    and weapon.Parent ~= character and os.clock() < deadline do
                    RunService.Heartbeat:Wait()
                end
                if weapon.Parent == character then
                    state = "ACQUIRE"
                end
            end

        elseif state == "ACQUIRE" then
            target = pickNearestEnemy(root.Position)
            state = if target then "CHASE" else "IDLE"

        elseif state == "CHASE" then
            local targetRoot = rootOf(target and target.Character)
            if targetRoot == nil then
                target, state = nil, "ACQUIRE"
            else
                local anchor = targetRoot.Position
                -- 寻路走向目标当前位置；满足任一条件就中断，交回状态机判断。
                humanoid:MoveTo(anchor, {
                    WalkSpeed = WALK_SPEED,
                    Animation = WALK_ANIM_ID,
                    FallbackDirect = true, -- 被挡算不出路时退回直线，避免卡死/空转
                    Until = function()
                        if localPlayer.Character ~= character then
                            return false
                        end
                        local r = rootOf(target and target.Character)
                        if r == nil then
                            return false -- 目标没了
                        end
                        local me = rootOf(character)
                        if me == nil then
                            return false
                        end
                        if horizontalDistance(me.Position, r.Position) <= ATTACK_RANGE then
                            return false -- 够得着了，去攻击
                        end
                        if horizontalDistance(anchor, r.Position) > REPATH_DIST then
                            return false -- 目标走远，重算路径
                        end
                        return true
                    end,
                })

                local r = rootOf(target and target.Character)
                if not isTargetAlive(target) or r == nil then
                    target, state = nil, "ACQUIRE"
                elseif horizontalDistance(root.Position, r.Position) <= ATTACK_RANGE then
                    state = "ATTACK"
                else
                    state = "CHASE" -- 继续追，重新寻路
                end
            end

        elseif state == "ATTACK" then
            local r = rootOf(target and target.Character)
            local tool = equippedWeapon(character)
            if not isTargetAlive(target) or r == nil then
                target, state = nil, "ACQUIRE"
            elseif tool == nil then
                state = "EQUIP" -- 武器掉了，回去重新装备
            elseif horizontalDistance(root.Position, r.Position) > ATTACK_RANGE + RANGE_MARGIN then
                state = "CHASE"
            else
                -- 内联攻击：平滑"跟枪"转向面向目标 + Activate 手中物品（本项目无 Attack 接口）。
                -- Track=true 让 TurnTo 在转向途中逐帧重新瞄准移动中的目标；转到位再 Activate。
                -- TurnSpeed 为 nil/≤0 时退回瞬间转向。
                humanoid:TurnTo(target, {TurnSpeed = TURN_SPEED, Track = true})
                tool:Activate()
                if ATTACK_HOLD > 0 then
                    task.wait(ATTACK_HOLD)
                end
                if localPlayer.Character == character and tool.Parent == character then
                    tool:Deactivate()
                end
                task.wait(COOLDOWN)
            end

        elseif state == "IDLE" then
            -- 无目标：保持原地，只周期性扫描敌人。
            task.wait(SEARCH_WAIT)
            if pickNearestEnemy(root.Position) then
                state = "ACQUIRE"
            end
        end

        -- 保底让出一帧，确保任何状态组合都不会变成忙循环。
        RunService.Heartbeat:Wait()
    end
end

local connection = localPlayer.CharacterAdded:Connect(run)
if localPlayer.Character then
    run(localPlayer.Character)
end
-- 不再运行时：connection:Disconnect()
