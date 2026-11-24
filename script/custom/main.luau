--local storage = game:GetService("ReplicatedStorage")
--local storageChildren = storage:GetChildren()
--print("ReplicatedStorage children:", #storageChildren)
--for _, child in ipairs(storageChildren) do
--    print(child.Name, child.ClassName)
--end

local animationId = "rbxassetid://72042024"
local boomboxSoundId = "142376088"

local RunService = game:GetService("RunService")
local Players = game:GetService("Players")
local localPlayer = Players.LocalPlayer
while localPlayer == nil do
    RunService.Heartbeat:Wait()
    localPlayer = Players.LocalPlayer
end

local function onCharacterAdded(character)
    local giveClick = workspace:WaitForChild("BoomboxStand")
        :WaitForChild("Display"):WaitForChild("GiveClick")
    local boomboxSync = game:GetService("ReplicatedStorage"):WaitForChild("EmoteSync")
    local humanoid = character:WaitForChild("Humanoid")
    local animator = humanoid:WaitForChild("Animator")
    local backpack = localPlayer:WaitForChild("Backpack")
    if localPlayer.Character ~= character then
        return
    end

    local lp = game:GetService("Players").LocalPlayer
    local myRoot = lp.Character:FindFirstChild("HumanoidRootPart")
    myRoot.CFrame = CFrame.new(12, 3, -12)
    game:AyncPart(myRoot)


    giveClick:fireclickdetector()
    
    local tool = localPlayer:WaitForChild("Backpack"):WaitForChild("Boombox")
    print(tool.ClassName)

    humanoid:EquipTool(tool)

    boomboxSync:FireServer("play", boomboxSoundId)

    --local animation = Instance.new("Animation")
    --animation.AnimationId = animationId
    --local track = animator:LoadAnimation(animation)
    --track:Play()
    --print("[Animation] queued", animationId)
end

local connection = localPlayer.CharacterAdded:Connect(onCharacterAdded)
if localPlayer.Character then
    onCharacterAdded(localPlayer.Character)
end
-- connection:Disconnect() stops listening for future respawns.
