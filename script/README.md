# 复制对象与 RemoteEvent

本目录的 `init.luau` 在加载 `distribute.luau` 前创建全局 `game` 和 `workspace`。运行 MillionNetherSoldiers 目录中的程序时，加载的是这里的脚本。

```lua
local workspace = game:GetService("Workspace")
local storage = game:GetService("ReplicatedStorage")
local players = game:GetService("Players")
```

`GetService` 接受以上三个名称和 `"RunService"`，保留 `"DummyWorkspace"` 作为 Workspace 的别名，其他字符串返回 `nil`。也可以通过 `game.Workspace`、`game.ReplicatedStorage`、`game.Players` 访问这三个服务；全局 `workspace` 与 `game.Workspace` 是同一个对象。服务对象在启动时即存在，内容随着服务器复制数据到达而填充。

## 脚本生命周期

在 `init.luau` 顶部配置入口，名称相对 `script/custom/`：

```lua
local local_script = {"main"}
-- local local_script = {"main", "ui", "features/example"}
```

收到初始复制完成标记 Tag 13、当前包解析返回后，每个入口在独立协程中从文件顶层执行，每次会话只启动一次。此时角色或后续流式对象仍可能没有到达，使用下方的等待接口。脚本不再返回 OnInit/OnReplication/onFrame 表，`client.luau` 和 `distribute.luau` 不再硬编码加载 main。

入口及其 `custom/` 依赖使用本会话的 require 缓存；多个入口引用同一模块时共享结果，模块正在等待时其他引用者也会等待。断线清理后，下次加入会重新执行 custom 脚本。script 根目录的引擎/工具模块继续使用 VM 缓存，不应在这些共享模块的顶层注册需要随会话重建的业务监听。

`game:Reset()` 会取消托管协程、等待和 Signal 连接。单个脚本或监听函数报错会打印 `[LocalScript]`，不终止其他脚本。协程采用协作式调度：耗时循环必须主动等待；无限计算循环仍会阻塞主线程。当前没有 task.spawn/task.wait 的完整 Roblox 任务库；等待使用 WaitForChild 或 Signal:Wait。

## WaitForChild 与逻辑帧

```lua
local storage = game:GetService("ReplicatedStorage")
local remote = storage:WaitForChild("ExampleEvent", 10)
if remote == nil then
    return -- 十秒内没有找到直接子对象
end

local RunService = game:GetService("RunService")
local connection = RunService.RenderStepped:Connect(function(dt)
    print(dt)
end)
-- 不再需要时：connection:Disconnect()

local dt = RunService.Heartbeat:Wait()
```

`WaitForChild(name, timeout?)` 按名称查找直接子对象；已存在时立即返回，否则挂起当前托管协程，在后续收包或逻辑帧调度时重新检查。timeout 单位为秒，省略则持续等待，0 表示只查一次。超时或等待对象被销毁时返回 nil；断线则取消整个协程。需等待时只能从自动启动的脚本或 Signal 回调调用，不能在 init 顶层或原生收包回调直接挂起。

`RenderStepped(dt)` 是无渲染环境下的兼容事件，`Heartbeat(dt)` 提供相同逻辑帧的事件。两者都是从 Program 主循环的 `LuaVM::OnFrame()` 驱动，按 RenderStepped、Heartbeat 顺序排入监听协程，不运行渲染器或物理求解器。dt 为单调时钟测得的实际秒数，每个会话第一帧为 0；不保证固定 60 Hz。

```lua
local RunService = game:GetService("RunService")
local connection = RunService:BindToSimulation(function(dtSim)
    -- dtSim 为实际帧间隔（秒），在这里更新位置、速度等状态。
end)

-- 取消绑定：
-- RunService:UnbindFromSimulation(connection)
-- 或 connection:Disconnect()
```

`BindToSimulation` 在脚本生命周期运行期间，由 `init.luau` 的每次 Frame 调用分发一次，频率完全跟随 Frame。dtSim 为实际帧间隔（秒），每个会话第一帧为 0。回调排在 RenderStepped、Heartbeat 前面，并通过现有 Scheduler 按顺序执行。返回连接支持 Connected/Disconnect，断线清理连接和待执行回调。这提供逐帧更新入口；力、约束求解和状态发送仍由调用脚本实现。

Signal 支持 `Connect(callback)`、返回连接的 `Connected`/`Disconnect()` 和 `Wait()`。每次触发为每个监听创建独立协程；上一次监听正在等待时，不阻止下一次触发。Disconnect 停止后续调用并抑制尚未启动的回调，已经进入的回调不强行终止。Signal:Wait 返回下一次事件的全部参数，包括 nil。断线会取消所有这些协程。

## 本地玩家

`Players:GetPlayers()` 返回 Players 服务下所有直接 Player 子对象的数组，包括已同步的本地玩家。每次调用创建新数组，没有玩家时返回空数组。

```lua
local Players = game:GetService("Players")
local players = Players:GetPlayers()
local localPlayer = Players.LocalPlayer
if localPlayer then
    print(localPlayer.Name)
    print("index:", localPlayer.index, "wireScope:", localPlayer.wireScope)
end
```

`LocalPlayer` 是只读属性，按 join-game 的当前账号 `UserId` 匹配 Players 下已经同步的 Player。匹配支持网络 Int64 的 `{low, high}` 表示，并兼容小写 `userId` 以及仅下发 `User.robloxUserId` 的情况。它返回原有 Instance，`LocalPlayer.Character` 仍通过服务器同步的引用解析到角色 Model。

所有 Instance 都可以读取 `index`、`wireScope` 两个只读数字属性，值来自服务器同步的网络引用；二者一起标识当前会话内的实例。未绑定网络引用或已销毁的对象返回 `nil`。Player、Character Model 和身体部件各有自己的引用。

Player、UserId 或父对象尚未同步时，`LocalPlayer` 为 `nil`；后续再次读取时会重新查找。删除玩家、移出 Players 或断线后也会返回 `nil`。`custom/main.luau` 在本地玩家尚未到达时使用 `RunService.Heartbeat:Wait()`，随后通过 CharacterAdded 处理首次生成及之后的角色重生。

## CharacterAdded

每个 Player 都提供 `CharacterAdded` Signal，支持 Connect/Disconnect 和 Wait。事件参数是新的 Character Model：

```lua
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local localPlayer = Players.LocalPlayer
while localPlayer == nil do
    RunService.Heartbeat:Wait()
    localPlayer = Players.LocalPlayer
end

local function onCharacterAdded(character)
    local humanoid = character:WaitForChild("Humanoid")
    if humanoid == nil or localPlayer.Character ~= character then
        return
    end
    print("Character added:", character.Name)
end

local connection = localPlayer.CharacterAdded:Connect(onCharacterAdded)
if localPlayer.Character then
    onCharacterAdded(localPlayer.Character)
end
-- 不再监听时：connection:Disconnect()
-- 或者只等待下一次生成：local character = localPlayer.CharacterAdded:Wait()
```

事件由 Player.Character 的同步引用驱动，不靠模型名称或 Workspace 新增对象推测。引用先到、Model 后到时，等 Model 可解析后触发；重复同步同一个角色不会再次触发。角色引用清空或目标模型被删除后，本地 Character 返回 nil；之后同步的新角色会再次触发。回调在独立协程中执行，可继续 WaitForChild。

与 Roblox 的使用方式一样，Connect 不补发连接前已经发生的事件，所以示例先连接，再主动处理当前 Character。CharacterAdded 不保证 Humanoid、Animator、身体部件或外观全部到齐，也不要求 Model 已经挂入 Workspace。Player 销毁或会话断开时会清理监听及未解析的引用关联。

## 查找与属性

```lua
local children = workspace:GetChildren()
local descendants = storage:GetDescendants()
local part = workspace:FindFirstChild("Part", true) -- true 表示递归查找
if part and part:IsA("BasePart") then
    local position = part.Position
    local orientation = part.Orientation
    local size = part.Size
end
```

`Instance` 提供 `Name`、`ClassName`、`Parent`；具有对应 Schema 属性的部件还提供 `CFrame`、`Position`、`Orientation`、`Size`、`CanCollide`、`CanQuery`。同名对象分别保存，查找返回第一个匹配项；`GetChildren`、`GetDescendants` 返回数组副本。`FindFirstChildOfClass(className)` 只查直接子对象，按 ClassName 精确匹配。

- `Position`、`Size` 是本项目的 Vector3，提供 `X/Y/Z`、`Magnitude`、`Dot`、`Cross`、加减和标量乘法。
- 类的 Schema 提供 `CFrame` 且未单独定义对应属性时，`Position`、`Orientation` 从 `CFrame` 派生；派生的 `Orientation` 单位是度，采用 Roblox 的 YXZ 顺序。Schema 明确定义的同名属性保留原类型，例如 UI 的 `Position` 是 UDim2，`ParticleEmitter.Orientation` 是枚举，不会进入 Vector3 读写逻辑。
- `CFrame.Position` 为 Vector3，`CFrame.Rotation` 为按行排列的 9 个矩阵元素。Vector3 和 CFrame 的值不可原地修改。
- `CanCollide`、`CanQuery` 使用 0735 的 `true` 构造默认值，随后由服务器下发的属性覆盖。`Size` 的默认值随具体类变化，当前未收到该属性时为 `nil`。
- Schema 中的小写 `size` 映射为 `Size`，`CoordinateFrame` 映射为 `CFrame`。对象引用属性可以在被引用对象稍后到达后解析为 Instance。
- `IsA` 支持精确类名、`Instance` 和通过 Schema 部件属性识别的 `BasePart`，不提供完整的 Roblox 类继承表。

构造数学值时使用模块，不额外添加全局变量：

```lua
local Vector3 = require("vector3")
local CFrame = require("cframe")
local position = Vector3.new(1, 2, 3)
local transform = CFrame.fromOrientation(0, math.rad(90), 0):WithPosition(position)
```

`CFrame.fromOrientation` 接收弧度。修改对象属性或 `Parent` 只改变本地状态，不自动发送属性或移动包。

## ClickDetector

对象已复制到本地时，可以直接调用：

```lua
workspace.BoomboxStand.Display.GiveClick:fireclickdetector()
```

入口脚本中可用 `WaitForChild` 等待对象：

```lua
local giveClick = workspace:WaitForChild("BoomboxStand")
    :WaitForChild("Display"):WaitForChild("GiveClick")
giveClick:fireclickdetector()
```

`fireclickdetector()` 是本项目为无渲染客户端提供的扩展方法，目标必须是当前会话复制的 ClickDetector。它从本次 `0x97` Schema 查找 `ClickDetector.MouseActionReplicated(Instance, Int32)`，以当前 `Players.LocalPlayer` 和动作 `0` 编码 `0x83 / 0x07`，不固定 eventId 或对象 index。Schema 不提供这个签名时直接报错。

点击样本中的 `0x058A` 对应上述事件，四条事件的动作字节 `02/00/04/02` 经 ZigZag 解码是 `1/0/2/1`，分别表示进入悬停、左键点击、离开悬停、进入悬停。此接口只发送动作 `0`。依据为 `0.735-full/v8datamodel/ClickDetector.c` 的 `fireMouseClick` 和 `mouseActionReplicate`。

返回值表示发包是否入队，不代表物品已发放；物品复制到 Backpack 后可用下面的 EquipTool 装备。此接口未实现鼠标命中测试、客户端距离判断或本地 MouseClick/悬停信号。

## Humanoid 装备与收起

```lua
local player = game:GetService("Players").LocalPlayer
local character = player.Character or player.CharacterAdded:Wait()
local humanoid = character:WaitForChild("Humanoid")
local backpack = player:WaitForChild("Backpack")
local tool = backpack:WaitForChild("物品名称")

humanoid:EquipTool(tool)
-- 需要收起时调用：humanoid:UnequipTools()
```

两个方法都不返回值、不阻塞调用脚本，装备和收起请求按调用顺序处理。目标 Humanoid 必须属于本地玩家当前角色，Tool 必须已经复制到当前会话；不支持用本地 Instance.new 创建的 Tool 直接同步给服务器。

- `EquipTool(tool)`：从当前 Schema 查找 `Humanoid.ServerEquipTool(Instance)`，发送 `0x83 / 0x07`，参数是 Tool 引用。0735 服务端明确接受发送者自己 Backpack 中的 Tool，并调用服务端 `Humanoid::equipTool`，收起旧物品、设置新物品 Parent 和创建 RightGrip。角色内已装备的同一 Tool 不重复请求。也接受 Workspace 中满足原生所属模型检查的 Tool，最终是否装备由服务端决定。
- `UnequipTools()`：遍历当前 Character 的直接 Tool 子对象，以一个 `0x83` 包中的多条 `0x03 ChangeProperty` 将它们的 Parent 改为本地玩家的 Backpack。Parent 属性 ID 来自当前 Schema。发包入队后更新本地 Parent；服务端 Tool 状态机移除握持关节，随后同步删除。没有装备物品时不发包。

此实现的装备路径使用服务端请求，因此无需客户端生成 Weld 的 scope/index 或发送 `0x02 NewObject`，也不主动删除服务端创建的 RightGrip。你提供的正常客户端装备抓包走的是另一条客户端创建关节的路径，两者的 C2S 字节不会相同。普通 `tool.Parent = ...` 依然只改变本地对象树。

内部协程等待装备后的 `Tool.Parent = Character` 复制到本地，再处理下一次装备或收起，避免连续调用 `EquipTool`、`UnequipTools` 时漏掉尚在同步的 Tool。等待上限是 `humanoid.luau` 顶部的 `equipTimeoutSeconds`（15 秒）；超时报告错误并清空该 Humanoid 后续排队请求，不重试。角色更换、对象销毁或会话重置会结束旧角色的待处理操作。装备状态由服务端复制确认，接口返回本身不代表装备成功。

依据：`0.735-full/humanoid/Humanoid.part001.c` 的 `onServiceProvider` 将 ServerEquipTool 信号绑定到 `equipTool`；`Humanoid.part002.c::processRemoteEvent` 检查 Tool 所属玩家及 Backpack；`network/StrictNetworkFilter.c::filterParent` 允许自身 Character 与 Backpack 间的 Tool 转移；`v8datamodel/Tool.c::upTo_Equipped/downFrom_Equipped` 管理 RightGrip。

## RemoteEvent

以下代码应在目标实例已经复制到本地后执行。不要在 `init.luau` 刚创建 `game` 时假定服务已有子对象。

```lua
local storage = game:GetService("ReplicatedStorage")
local remote = storage:FindFirstChild("实际的事件名称", true)
if remote and remote:IsA("RemoteEvent") then
    local connection = remote.OnClientEvent:Connect(function(...)
        local arguments = table.pack(...)
        -- 处理服务器传来的 arguments[1] ... arguments[arguments.n]
    end)

    local queued = remote:FireServer("hello", 123, true, nil)
    -- queued 只表示 SendPacket 是否接受发送，不代表服务器已处理事件。

    -- 不再需要监听时调用：
    -- connection:Disconnect()
end
```

`FireServer` 从当前 `0x97` Schema 查找目标类的 `OnRemoteServerEvent`，使用目标对象的 `wireScope/index`，编码为 `0x83 / 0x07`。事件参数签名必须是单个 Tuple。发送支持 `nil`、boolean、number（Double）、string、Vector3、CFrame、当前会话的 Instance、连续数组和字符串键字典；支持嵌套，拒绝循环表、稀疏表、混合键和未实现的参数类型。顶层参数中的中间及末尾 `nil` 会保留。

接收到 `0x83 / 0x07` 的 `OnClientEvent` 后，按照 Schema 解码 Tuple 并将已注册的回调排入独立协程，在当前包解析返回后调度。对象引用会转换为本地 Instance；尚不存在的对象引用返回 `nil`。回调可调用 WaitForChild 或 Signal:Wait，异常会报告但不影响其他监听；`remote.OnClientEvent:Wait()` 可直接等待下一次事件。

实例删除或断线时会断开监听。旧会话的 RemoteEvent、已销毁实例和旧实例参数不能用于发包。重新连接后需要重新查找并注册监听。

## Animation 与 AnimationTrack

`init.luau` 提供全局 `Instance.new(className, parent?)` 和当前已实现的 `Enum.AnimationPriority`。公开构造函数的第二个参数是 Parent；内部复制对象使用 `Instance.create(className, owner)`，不会混淆父对象与会话。局部创建的对象不会自动同步给服务器。

```lua
local humanoid = character:FindFirstChildOfClass("Humanoid")
local animator = humanoid:FindFirstChildOfClass("Animator")

local animation = Instance.new("Animation")
animation.AnimationId = "rbxassetid://507766388"

local track = animator:LoadAnimation(animation)
track:Play() -- 等同 Play(0.1, 1, 1)：fadeTime, weight, speed

-- 按需调用：
-- track.Looped = true
-- track.Priority = Enum.AnimationPriority.Action
-- track:AdjustWeight(0.5, 0.1)
-- track:AdjustSpeed(0.5)
-- track:Stop(0.1)
-- track:Destroy()
```

Animator 必须是当前会话从服务器复制的对象。`LoadAnimation` 检查 Animation 对象和非空 AnimationId，每次调用返回独立的 AnimationTrack，名称继承 Animation.Name，Animation 属性引用原对象；LoadAnimation 本身不发送播放事件。AnimationTrack 没有服务器 runtimeid，网络事件的目标仍是 Animator。

`Play` 经当前 Schema 的 `OnCombinedUpdate` 发送 `0x83 / 0x07`，ContentId 自动编码，调用者不再处理参数表、事件 ID 或掩码。默认 Play 仅设置播放位 `0x01`；接收端的 onPlay 同时使用 fadeTime、weight、speed。显式覆盖 Priority/Looped 后，Play 会附带 `0x10`/`0x40`。Stop、AdjustWeight、AdjustSpeed 分别使用 `0x01`、`0x02`、`0x04`，参数遵循固定签名而非 Tuple。

`Play` 等方法没有返回值；发送失败抛错，不把失败的发送记作播放成功。可读取 `Animation`、`IsPlaying`、`Speed`、`WeightTarget`，设置 `Looped`、`Priority`；`Animator:GetPlayingAnimationTracks()` 返回本地仍处于播放状态的轨道。销毁 Animator 或退出会话会使其轨道失效。

本实现覆盖已有 OnCombinedUpdate 网络路径和上述 API。尚未下载、解码 AnimationClip，也没有骨骼求值、关键帧/Marker 回调、时长驱动的自然结束或淡出完成通知。Length 保持未加载值 0；未覆盖时，本地 Priority/Looped 使用 0735 的未加载返回值 Action/false，默认 Play 不发送对应覆盖位。远端客户端可以使用自己的动画资产元数据。TimePosition 写入明确报未实现；IsPlaying 只表示本地 Play/Stop 状态，不能据此判定服务器接受或动画自然结束。

依据：`0.735-full/animation/Animator.c` 的 `Animator::loadAnimation`、`Animator::onCombinedUpdate`、`Animator::replicateAnimationUpdate`，以及 `animation/AnimationTrack.c` 的 `play/localPlay`、`getPriority/getLoopedCallback`、`stop`、`adjustWeight/adjustSpeed`。0735 的另一条 replication-slot 路径未接入。

`custom/main.luau` 是从顶层执行的入口脚本，等待本地 Character/Humanoid/Animator 后使用上述接口播放动画，ID 在文件顶部配置。原有 `animator:FireServer` 已移除。

## 显式事件

`game:FireServer(instance, event, args)` 是通用事件入口。`event` 必须是当前 Schema 中目标类的事件对象，不接受事件名称字符串、裸 eventId 或旧会话的事件对象。`args` 按 Schema 参数顺序排列；含末尾 `nil` 时使用 `table.pack(...)` 保留数量。

动画通常使用上面的 LoadAnimation/Play；需要直接操作协议事件时，也可以使用通用入口：

```lua
local class = game.m_schema.classes[animator.m_classId]
local event = class.eventsByName.OnCombinedUpdate
local args = table.pack(
    "http://www.roblox.com/asset/?id=913376220", -- ContentId
    true,  -- playState
    0.1,   -- fadeTime
    1,     -- weight
    1,     -- speed
    0,     -- timePosition
    1000,  -- priority: Core
    true,  -- looping
    0x5F)  -- valuesUpdated
local queued = game:FireServer(animator, event, args)
```

固定签名事件直接依次写入各参数，不额外写参数个数或类型字节。ContentId 接收 URI 字符串，自动匹配当前 Schema 的最长前缀；可精确表示的规范十进制后缀使用 ZigZag64 编码，其他后缀使用字符串格式，不丢失精度或前导零。枚举接受数字，或与 Schema 匹配的 `{enumIndex = ..., value = ...}`。

通用编码器目前支持 String、BinaryString、Void、Enum、Bool、Int32、Float、Double、Vector3、精确 CFrame、Instance 引用、Tuple、ValueArray、ValueTable、ValueMap 和 ContentId。Tuple/集合中的元素沿用上面的 Variant 编码范围。未实现的 Schema 类型会抛出异常，整个调用不会发送部分数据。

RemoteEvent 的 Schema 签名是一个 Tuple，所以通过通用入口调用时要显式传入这一层参数；原有的 `remote:FireServer(...)` 自动完成包装：

```lua
local event = game.m_schema.classes[remote.m_classId].eventsByName.OnRemoteServerEvent
game:FireServer(remote, event, table.pack(table.pack("hello", 123, true, nil)))
-- 等价于 remote:FireServer("hello", 123, true, nil)。
```

返回 `true` 只表示发送已入队，不表示服务器接受事件或动画已播放。

## 寻路（PathfindingService）

无渲染客户端没有引擎导航网格，这里提供一个基于栅格 A\* 的独立寻路接口，经服务获取：

```lua
local PathfindingService = game:GetService("PathfindingService")

-- Roblox 风格：
local path = PathfindingService:CreatePath({
    AgentRadius = 2,        -- 智能体半径（studs），障碍包围盒按此外扩
    AgentHeight = 5,        -- 智能体高度（studs），决定阻挡判定的身体高度带
    CellSize = 2,           -- 栅格边长（studs），越小越精细也越慢
    MaxDistance = 256,      -- 从起点-终点包围盒向外扩展的规划边界（studs）
    StepHeight = 1.5,       -- 低于此高度的障碍/台阶视为可直接走过（含地面）
})
path:ComputeAsync(startPosition, finishPosition) -- 两个 Vector3
print(path.Status)                               -- "Success" | "ClosestNoPath" | "NoPath"
for _, waypoint in ipairs(path:GetWaypoints()) do
    print(waypoint.Position, waypoint.Action)    -- Position 为 Vector3，Action 恒为 "Walk"
end

-- 便捷用法：一步拿到航点与状态。
local waypoints, status = PathfindingService:FindPath(startPosition, finishPosition, params)
```

寻路只在水平面（XZ）进行，规划高度取起点的 Y；垂直方向仅在最后一段过渡到目标高度。障碍来自
Workspace 中已复制、`CanCollide ~= false`、`Size` 已到达、且顶/底落在"身体高度带"
`[脚底 + StepHeight, 头顶]` 内的 `BasePart`，用其轴对齐包围盒（忽略旋转）按 `AgentRadius`
外扩后栅格化为阻挡格。本地玩家自身角色的部件被排除。A\* 为 8 邻接、八分距离启发、禁止擦角穿墙，
并对结果做视线平滑去掉可直达的中间点。

- `CreatePath(params?)`：`params` 只读取 `AgentRadius`、`AgentHeight`、`AgentCanJump`、
  `CellSize`、`MaxDistance`、`StepHeight`、`MaxCells`、`MaxExpansions`，其余键忽略；缺省见
  `pathfinding.luau` 顶部。`AgentCanJump` 为预留参数，当前实现只产生 Walk 航点。
- `ComputeAsync(start, finish)`：同步计算（不挂起协程），结果写入 `path.Status` 与内部航点。
  目标格被阻挡时在附近取最近可通行点，状态为 `ClosestNoPath`；起点或终点超出规划范围
  （两点相距超过 `MaxCells × CellSize`）、目标周围无可通行点、或 A\* 在 `MaxExpansions`
  内未达目标时为 `NoPath`。首尾航点替换为精确的起点/终点。
- `GetWaypoints()`：返回航点数组副本，每项为 `{Position = Vector3, Action = "Walk"}`。
- `FindPath(start, finish, params?)`：等价于 `CreatePath` + `ComputeAsync` + `GetWaypoints`，
  返回 `(waypoints, status)`。

这是启发式近似，不是精确物理可通行性判定：忽略部件旋转、台阶爬升与跳跃，规划层固定在起点高度。
服务对象是普通 Lua 表而非 Instance（`typeof` 返回 `"table"`），仅用于调用上述方法。

## Humanoid 寻路移动（MoveTo）

`Humanoid:MoveTo(target, options?)` 先用上面的寻路取得航点，再逐帧沿航点移动本地玩家当前角色的
`HumanoidRootPart` 并发送物理包，挂起当前协程直到到达或失败。与 Roblox 不同，本方法内置寻路且会挂起。

```lua
local humanoid = character:WaitForChild("Humanoid")
local reached = humanoid:MoveTo(Vector3.new(10, 3, -20))
-- target 也可是 BasePart / Model / Player（取其 HumanoidRootPart 或首个部件的位置）。
if reached then
    print("到达")
end
```

`options`（均可选）：

- `WalkSpeed`：移动速度，缺省读取 `Humanoid.WalkSpeed`，再退回 16。
- `ReachedDistance`：到达最终航点的判定距离，缺省 2。
- `Timeout`：超时秒数，缺省按路径总长 ÷ 速度估算并留三倍余量。
- `Direct = true`：跳过寻路，直线走向目标。
- `FallbackDirect = true`：寻路返回 `NoPath` 时退回直线移动（否则直接失败返回 `false`）。
- `AgentParams`：传给 `CreatePath` 的寻路参数表；省略时直接复用 `options`（未知键被忽略）。
- `Animation`：可选走路动画。可传 AnimationId 字符串、Animation 实例，或已 `LoadAnimation` 的
  AnimationTrack；移动期间循环播放，返回时停止（由字符串/Animation 内部创建的轨道会一并 Destroy，
  传入的现成轨道只停不销毁）。本客户端不会随移动自动播放动画（见下方说明），需要走路动画时用此项，
  或自行 `Play`/`Stop`。角色的 Animator 尚未复制或参数非法时静默跳过，不影响移动。
- `Until`：外部中断谓词 `function(): boolean`，每帧调用一次；返回假（或内部报错）即**提前停下并返回
  `false`**。用于追逐会移动的目标：到达攻击距离、目标走远（需重算路径）、目标消失时返回 `false`，
  由上层循环重新调用 `MoveTo` 形成周期重寻路。配合 `FallbackDirect = true` 可避免被挡算不出路时空转。

必须在自动启动的脚本或 Signal 回调中调用（内部需要挂起）。移动每帧设置 `RootPart.CFrame` 并面向
前进方向，按约 30 Hz 节流发送 `game:AyncPart` 快照，到达终点时将速度清零并补发最终快照。再次调用
`MoveTo` 会取消上一次尚在进行的移动；返回前触发 `Humanoid.MoveToFinished(reached)` 信号。角色更换、
对象销毁、会话重置或超时都会结束移动并返回 `false`。到达判定、发包成功不代表服务端接受了该位置。

关于动画：`MoveTo` 只驱动根部件位置，不经过 Humanoid 状态机，也没有 Roblox 默认的 Animate 脚本，
所以不会自动播放走路动画——本客户端的动画是独立的手动接口（`Animator:LoadAnimation` + `Play`/`Stop`）。
用 `options.Animation` 即可在移动期间自动播放并在结束时停止；它经 `OnCombinedUpdate` 复制，其他玩家可见。

## 攻击（无独立接口）

本项目**不提供**"攻击"接口——Roblox 原生也没有 Attack API。攻击行为由调用方**内联**完成：先用
`Humanoid:TurnTo(target)` 面向目标，再对手中已装备的 Tool 调 `Tool:Activate()`（需要时配合
`Tool:Deactivate()` 收回）。`Tool:Activate()`/`Tool:Deactivate()` 见「Humanoid 装备与收起」一节。

```lua
local humanoid = character:WaitForChild("Humanoid")
local tool = humanoid.Parent:FindFirstChildOfClass("Tool") -- 已装备在角色上的 Tool
if tool then
    humanoid:TurnTo(targetPlayer)   -- 面向目标
    tool:Activate()                 -- 使用手中物品
    task.wait(0.1)                  -- 需要保持时
    tool:Deactivate()
end
```

`custom/hunter.luau` 的 ATTACK 状态即是一个完整示例（含武器掉落后回到 EQUIP、攻击冷却等）。
发出激活事件不代表服务端判定命中或造成伤害。

## Humanoid 转向（TurnTo）

项目没有现成的转向接口，转向本身靠设置 `HumanoidRootPart.CFrame` 的旋转再 `game:AyncPart` 发包
（与复制别人 CFrame 的做法一致）。`Humanoid:TurnTo(target, options?)` 把这套封装为公开方法，
作用于本地玩家当前角色，只改水平朝向（yaw）。

```lua
local humanoid = character:WaitForChild("Humanoid")

humanoid:TurnTo(targetPlayer)                 -- 瞬间朝向某个玩家/部件/Model/点
humanoid:TurnTo(Vector3.new(0, 0, -50))       -- 瞬间朝向一个世界坐标点
humanoid:TurnTo(90)                           -- 瞬间转到绝对朝向角 90°（= Orientation.Y）
humanoid:TurnTo(target, {TurnSpeed = 360})    -- 以 360°/秒平滑转向，挂起到转到为止
```

`target`：

- 数字 —— 绝对朝向角，单位度，等于 `Orientation.Y`；
- `Vector3` / `BasePart` / `Model` / `Player` —— 朝向该点（取其 `HumanoidRootPart` 或首个部件）。

`options`（均可选）：

- `TurnSpeed`：角速度（度/秒）。省略或 ≤ 0 时为**瞬间转向**（不挂起）；> 0 时为**平滑转向**，
  每帧按该速度沿最短方向逼近目标朝向，必须在自动启动的脚本或 Signal 回调中调用（内部会挂起）。
- `Tolerance`：平滑模式下的到位判定角（度），缺省 1。
- `Timeout`：平滑模式超时秒数，缺省按需转过的角度 ÷ 角速度估算并留三倍余量。
- `Track`：**跟枪**，**仅平滑模式生效**。为 `true` 且 `target` 是实例（Player/部件/Model）时，转向
  途中每帧用目标**当前位置**重新瞄准（对准移动目标）；目标消失则停下返回 `false`。`target` 为数字或
  `Vector3`（固定朝向/定点）时此项无意义。缺省 `false`（转向调用时刻锁定的固定朝向角）。
- `Animation`：可选转身动画，**仅平滑模式生效**。取值同 `MoveTo` 的 `Animation`（AnimationId 字符串 /
  Animation 实例 / 已加载的 AnimationTrack）；转向期间循环播放，返回时停止。瞬间转向不播放动画。

返回是否完成转向：目标与自身水平重合（无法确定方向）返回 `false`；平滑模式超时或被打断返回 `false`。
`TurnTo` 与 `MoveTo` 共用同一个内部令牌，调用其一会取消另一方正在进行的循环，避免同时争抢根部件。
瞬间转向会把线/角速度清零并发一帧快照；发包成功不代表服务端接受该朝向。

## 寻路 + 攻击状态机示例

`custom/hunter.luau` 是一个把上述接口串起来的简单状态机示例：装备武器 → 锁定最近的敌人 →
寻路靠近（追移动目标，周期重算路径）→ 近战攻击。启用方式是把文件名加进 `init.luau` 顶部的
`local_script`，例如 `local local_script = {"hunter"}`。

敌我判定按**名单匹配**（玩家 `Name`）：文件顶部的 `ENEMIES` 非空时只打名单内的玩家；`ENEMIES`
为空时除自己和 `FRIENDS` 外都算敌人，`FRIENDS` 始终不打。无目标时**保持原地**只周期扫描（暂不做
巡逻与低血撤退）。

状态与转移：

```
SPAWN ─(角色就绪)→ EQUIP ─(武器在手)→ ACQUIRE
ACQUIRE ─有目标→ CHASE  / ─无目标→ IDLE
CHASE  ─进入攻击距离→ ATTACK / ─目标走远→ CHASE(重算) / ─目标没了→ ACQUIRE
ATTACK ─出攻击距离(带迟滞)→ CHASE / ─武器掉了→ EQUIP / ─目标没了→ ACQUIRE
IDLE   ─发现目标→ ACQUIRE
任意   ─角色消失→ 结束本次 run，等 CharacterAdded 重新开始
```

关键设计：整个状态机是**单协程循环**（靠 `MoveTo`/`TurnTo`/`task.wait` 自身挂起推进）；追逐移动目标
靠 `MoveTo` 的 `Until` 谓词在"到达攻击距离 / 目标走远 / 目标消失"时中断，再由 `CHASE` 重新寻路；
进出攻击用 `ATTACK_RANGE` 与 `RANGE_MARGIN` 做迟滞避免临界抖动；循环末尾有一帧 `Heartbeat:Wait`
兜底，保证任何状态组合都不会变成忙循环。文件顶部的参数（攻击距离、冷却、重寻路阈值、武器名、
走路动画 ID 等）可按具体游戏调整。ATTACK 状态是**内联**的"`TurnTo` 面向目标 + `Tool:Activate()`"
（本项目不提供 Attack 接口）：前摇用 `TurnTo` 的平滑模式（`TURN_SPEED` 度/秒，挂起到转到为止再
`Activate`；设 `nil`/≤0 则瞬间转向），武器掉落会回到 EQUIP 重新装备。

## 数据入口与边界

- `0x97`：保存当前 Schema。
- `0x81`：绑定顶层服务的服务器引用。
- `0x83 / 0x02`、旧 JoinData/StreamData 和 `0x16` 实例批次：创建对象、应用属性与父子关系；父对象晚到时自动挂接。
- `0x83 / 0x03`、`0x13`：更新属性或父对象。
- `0x83 / 0x01`、`0x1B`：删除对象。
- `0x83 / 0x07`：分发 RemoteEvent。
- `0xA1`：按当前 Schema 的 ISR 属性位图读取状态，用 `wireScope/index` 定位已有对象；普通 `ReplicationPV` 支持 LOD 0–3，更新 `CFrame`、`Position`、`Orientation`、`AssemblyLinearVelocity` 和 `AssemblyAngularVelocity`。其他已支持的普通属性复用现有值解码器。

当前仍不是完整的 Roblox 复制实现。未知 Item 或值类型会抛出异常并中止当前包的剩余解析；不会猜测长度后继续扫描。尚未覆盖 PMC、Stats、磁盘缓存 fingerprint 等分支。启用 InstanceIntentReplication 且遇到 Folder 时，由于缺少两个 TagRule 引擎开关的状态，会明确报错。复杂参数类型也未全部转换为 Roblox 风格对象。

`0xA1` 接收入口为 `client.HandleState`，普通物理值由 `physics_codec.Decode` 解码。每个属性分别记录包时间戳，迟到的旧状态不会覆盖新状态。对象尚未创建或已经删除时，若协商了对象载荷长度，则跳过该对象的状态；不会仅凭物理包创建对象。`DeltaTimestampId` 是状态年龄，不能当作差量编码基线；当前只消费此字段，未实现客户端插值和本地时钟映射。

本次下行样本连续更新 `wireScope=1/index=0x41A7`，`classId=0x016F`；3 位属性位图的值为 `4`，对应样本 Schema 中的 `ReplicationPV`。其载荷长 19 字节：1 字节 PV 标志、7 字节位置、6 字节旋转、5 字节线速度；角速度由标志省略为零。随后的 `83 23 <uint32 LE 时间戳> 00` 是 ISR 时间戳通知，不含位置。

`Animator.FacsReplicationData`（值类型 `0x3A`）由 `facs_codec.Decode` 处理，支持原始控制值及固定 Huffman 压缩。属性保存为 `{trackerMode, headOrientation, lod, controls}`：头部角度单位为度，控制值归一化到 0–1；FACS 自身的 LOD 标志决定读取 50 或 6 个控制值。`0xA1` 和 `0x83` 共享此值解码器，未加入面部动画求解或渲染。

尚未实现旧 `0x85` 物理同步、adaptive/server-authority PV、ISR 动态属性及其他动画状态类型；遇到未支持的 ISR 值会报错并停止当前包，完整解码前不提交该包的对象更新。没有物理求解、插值或焊接/关节联动，因此更新根部件不会自动推导其余肢体的世界坐标。属性、对象及 RemoteEvent 是否齐全仍取决于服务器实际复制范围和这些解析边界。

此次接口改动仅做静态核对，未编译、运行客户端或执行测试。
