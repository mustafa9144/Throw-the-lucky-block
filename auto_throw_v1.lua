-- AUTO THROW v1

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local VirtualInput = game:GetService("VirtualInputManager")
local GuiService = game:GetService("GuiService")
local Workspace = game:GetService("Workspace")
local LP = Players.LocalPlayer
local char, hrp, hum

local function bindChar(m)
    char = m
    hrp = m:WaitForChild("HumanoidRootPart")
    hum = m:WaitForChild("Humanoid")
end
if LP.Character then bindChar(LP.Character) end
LP.CharacterAdded:Connect(bindChar)

local ZONE_NAMES = {
    "MEADOW", "JUNGLE", "DESERT", "FROZEN PEAKS", "INFERNO",
    "THE VOID", "CHERRY GROVE", "CRYSTAL CAVERNS", "SKY KINGDOM", "COSMIC RIFT",
}

local CONFIG = {
    AUTO_THROW = true, AUTO_GREEN = true, AUTO_COLLECT = true,
    ZONE_MODE = false, USE_THROW_FILTER = false, AUTO_TELEPORT = false,
    AUTO_RUN_BTN = false, WALK_SPEED = 120, MOVE_TIMEOUT = 90,
    STOP_RADIUS = 12, SAFE_COLLECT_MAX = 6000, ZONE_SCAN_RADIUS = 550,
    ZONE_WAIT_TIME = 3.0, BLOCK_COOLDOWN = 8, GREEN_MIN = 0.34,
    GREEN_MAX = 0.72, MOVE_WAIT = 4, WATCH_TIMEOUT = 6,
    MIN_LINE_DX = 1.5, COOLDOWN_POLL = 0.5, MINE_MAX_TAPS = 80,
    MINE_DELAY = 0.14, BLOCK_SPAWN_WAIT = 20,
    USE_FIRESIGNAL = false, -- true إذا ضغطة الشاشة ما تشتغل
}

local state = {
    enabled = true, collecting = false, blockPending = false,
    throwOrigin = nil, pos = 0, lineFound = false, reason = "ready",
    throws = 0, hits = 0, mines = 0, lastMeters = nil, meterSrc = "none",
    homePos = nil, homeSaved = false, zoneLabel = "THROW",
}
local triedBlocks = {}
local customZones = {}
local zoneCursor = 1

local function playerGui() return LP:FindFirstChild("PlayerGui") end
local function stopWalking()
    if hum and hrp and hrp.Parent then pcall(function() hum:MoveTo(hrp.Position) end) end
end
local function cooling(b)
    local t = triedBlocks[b]
    return t and os.clock() - t < CONFIG.BLOCK_COOLDOWN
end
local function markTried(b) if b then triedBlocks[b] = os.clock() end end

local hudBtn, hudMeter, hudLine
local function findHud()
    local root = playerGui()
    if not root then return nil, nil, nil end
    if hudBtn and hudMeter and hudLine and hudBtn:IsDescendantOf(root)
        and hudMeter:IsDescendantOf(root) and hudLine:IsDescendantOf(root) then
        return hudBtn, hudMeter, hudLine
    end
    local btn, meter, line
    for _, d in ipairs(root:GetDescendants()) do
        if d.Name == "ThrowButton" and d:IsA("GuiButton") then btn = d end
        if d.Name == "Meter" and d:IsA("GuiObject") then meter = d end
        if d.Name == "Line" and d:IsA("GuiObject") and d.Parent and d.Parent.Name == "Meter" then line = d end
    end
    hudBtn, hudMeter, hudLine = btn, meter, line
    return btn, meter, line
end

local function buttonText(btn)
    if not btn then return "" end
    local l = btn:FindFirstChild("TextLabel", true)
    if l and l:IsA("TextLabel") then return (l.Text or ""):upper() end
    local ok, t = pcall(function() return btn.Text end)
    return ok and (t or ""):upper() or ""
end
local function cooldownText(t)
    return t:find(":", 1, true) ~= nil or t:find("GET BLOCK", 1, true) ~= nil
        or t:find("GET YOUR BLOCK", 1, true) ~= nil
        or t:find("PUT IT IN", 1, true) ~= nil
end

local function carrying()
    local btn = findHud()
    return btn ~= nil and buttonText(btn):find("PUT IT IN", 1, true) ~= nil
end

local function tapScreen(x, y, fire, btn)
    if not state.enabled then return end
    -- طريقة وحدة بس حتى ما تنحسب الضغطة مرتين
    if CONFIG.USE_FIRESIGNAL and fire and btn and type(firesignal) == "function" then
        pcall(function() firesignal(btn.MouseButton1Click) end)
        return
    end
    local inset = GuiService:GetGuiInset()
    pcall(function()
        VirtualInput:SendMouseButtonEvent(x + inset.X, y + inset.Y, 0, true, game, 0)
        task.wait(0.012)
        VirtualInput:SendMouseButtonEvent(x + inset.X, y + inset.Y, 0, false, game, 0)
    end)
end
local function tapButton(btn, fire)
    if not btn then return false end
    tapScreen(btn.AbsolutePosition.X + btn.AbsoluteSize.X / 2,
        btn.AbsolutePosition.Y + btn.AbsoluteSize.Y / 2, fire, btn)
    return true
end
local function lineRatio(meter, line)
    if not line then return nil end
    local p = line.Parent and line.Parent:IsA("GuiObject") and line.Parent or meter
    if not p or p.AbsoluteSize.X <= 0 then return nil end
    local x = line.AbsolutePosition.X + line.AbsoluteSize.X / 2
    return math.clamp((x - p.AbsolutePosition.X) / p.AbsoluteSize.X, 0, 1)
end

local function readMeters()
    local best, src = nil, "none"
    local function scan(root, tag)
        if not root then return end
        for _, d in ipairs(root:GetDescendants()) do
            if d:IsA("TextLabel") and not d:FindFirstAncestor("AutoThrowV1") then
                local ok, t = pcall(function() return d.Text end)
                if ok and t and not t:find(":", 1, true) then
                    for num in t:gmatch("([%d,%.]+)%s*[mM]%f[^a-zA-Z]") do
                        local v = tonumber((num:gsub(",", "")))
                        if v and v >= 10 and (not best or v > best) then
                            best, src = v, tag .. ":" .. d.Name
                        end
                    end
                end
            end
        end
    end
    scan(playerGui(), "PG")
    scan(Workspace, "WS")
    return best, src
end

local function getBlocksFolder()
    local world = Workspace:FindFirstChild("World")
    return world and world:FindFirstChild("Blocks") or nil
end
local function objectPosition(obj)
    if not obj then return nil end
    local body = obj:FindFirstChild("Body")
    if body and body:IsA("BasePart") then return body.Position end
    if obj:IsA("BasePart") then return obj.Position end
    if obj:IsA("Model") then
        local ok, cf = pcall(function() return obj:GetPivot() end)
        if ok and cf then return cf.Position end
    end
    return nil
end
local function isLuckyBlock(obj)
    return obj and obj.Name:lower():find("luckyblock", 1, true) ~= nil
end

local function isOthers(obj)
    for _, d in ipairs(obj:GetDescendants()) do
        if d:IsA("TextLabel") then
            local t = (d.Text or ""):lower()
            if t:find("'s ", 1, true) and t:find("block", 1, true) then
                return not (t:find(LP.Name:lower(), 1, true) or t:find(LP.DisplayName:lower(), 1, true))
            end
        end
    end
    return false
end

local function pickBlock(origin, cap)
    if not hrp then return nil, nil, nil end
    local folder = getBlocksFolder()
    if not folder then return nil, nil, nil end
    local ref = (CONFIG.USE_THROW_FILTER and origin) or hrp.Position
    ref = ref or hrp.Position
    local limit = cap or CONFIG.SAFE_COLLECT_MAX
    local best, bestPos, bestDist = nil, nil, math.huge

    for _, obj in ipairs(folder:GetChildren()) do
        if (obj:IsA("Model") or obj:IsA("BasePart")) and isLuckyBlock(obj) and not cooling(obj) and not isOthers(obj)
            and (limit ~= math.huge or obj:FindFirstChild("Beacon")) then
            local p = objectPosition(obj)
            if p and (p - ref).Magnitude <= limit then
                local d = (p - hrp.Position).Magnitude
                if d < bestDist then best, bestPos, bestDist = obj, p, d end
            end
        end
    end
    return best, bestPos, bestDist
end

local function getZones()
    local list = {}
    for _, z in ipairs(customZones) do table.insert(list, z) end
    -- مرور واحد على الـWorkspace بدل 10
    local found = {}
    for _, d in ipairs(Workspace:GetDescendants()) do
        if d:IsA("TextLabel") or d:IsA("TextButton") then
            local text = (d.Text or ""):upper()
            for _, name in ipairs(ZONE_NAMES) do
                if not found[name] and text:find(name, 1, true) then
                    local cur = d.Parent
                    while cur and cur ~= Workspace do
                        if cur:IsA("Model") or cur:IsA("BasePart") then
                            local p = objectPosition(cur)
                            if p then found[name] = p; break end
                        end
                        cur = cur.Parent
                    end
                end
            end
        end
    end
    for _, name in ipairs(ZONE_NAMES) do
        if found[name] then table.insert(list, { name = name, pos = found[name] }) end
    end
    return list
end

local function moveToPos(targetPos, radius)
    if not hrp or not hum or not targetPos then return false end
    local deadline = os.clock() + CONFIG.MOVE_TIMEOUT
    local lastMove, lastPos, stuck = 0, hrp.Position, 0
    while state.enabled and CONFIG.AUTO_COLLECT and hrp.Parent and hum.Parent and os.clock() < deadline do
        hum.WalkSpeed = CONFIG.WALK_SPEED
        local d = (hrp.Position - targetPos).Magnitude
        if d <= (radius or CONFIG.STOP_RADIUS) then stopWalking(); return true end
        if os.clock() - lastMove >= 0.15 then
            pcall(function() hum:MoveTo(targetPos) end)
            lastMove = os.clock()
        end
        if (hrp.Position - lastPos).Magnitude < 1.5 then
            stuck += 0.05
            if stuck >= 1.2 then
                local dir = Vector3.new(targetPos.X - hrp.Position.X, 0, targetPos.Z - hrp.Position.Z)
                if dir.Magnitude > 0.1 then
                    pcall(function() hrp.AssemblyLinearVelocity = dir.Unit * CONFIG.WALK_SPEED + Vector3.new(0, 18, 0) end)
                end
                stuck = 0
            end
        else
            stuck = 0; lastPos = hrp.Position
        end
        task.wait(0.05)
    end
    stopWalking()
    return false
end

local function moveToBlock(target)
    if not hrp or not hum then return false end
    local deadline = os.clock() + CONFIG.MOVE_TIMEOUT
    local lastMove, lastPos, stuck = 0, hrp.Position, 0
    while state.enabled and CONFIG.AUTO_COLLECT and target and target.Parent and os.clock() < deadline do
        if carrying() then break end
        local p = objectPosition(target)
        if not p then break end
        hum.WalkSpeed = CONFIG.WALK_SPEED
        local d = (hrp.Position - p).Magnitude
        if d <= CONFIG.STOP_RADIUS then stopWalking(); return true end
        state.reason = string.format("following %.0f studs", d)
        if os.clock() - lastMove >= 0.15 then
            pcall(function() hum:MoveTo(p) end)
            lastMove = os.clock()
        end
        if (hrp.Position - lastPos).Magnitude < 1.5 then
            stuck += 0.05
            if stuck >= 1.2 then
                local dir = Vector3.new(p.X - hrp.Position.X, 0, p.Z - hrp.Position.Z)
                if dir.Magnitude > 0.1 then
                    pcall(function() hrp.AssemblyLinearVelocity = dir.Unit * CONFIG.WALK_SPEED + Vector3.new(0, 18, 0) end)
                end
                stuck = 0
            end
        else
            stuck = 0; lastPos = hrp.Position
        end
        task.wait(0.05)
    end
    stopWalking()
    return false
end

local function firePrompts(block)
    for _, d in ipairs(block:GetDescendants()) do
        if d:IsA("ProximityPrompt") and d.Enabled and type(fireproximityprompt) == "function" then
            pcall(function() fireproximityprompt(d) end)
        elseif d:IsA("ClickDetector") and type(fireclickdetector) == "function" then
            pcall(function() fireclickdetector(d) end)
        end
    end
end
local function findMineButton()
    local root = playerGui()
    if not root then return nil end
    for _, d in ipairs(root:GetDescendants()) do
        if d:IsA("GuiButton") and d.Visible then
            local t = buttonText(d)
            if t:find("MINE", 1, true) or t:find("TAP TO MINE", 1, true) then return d end
        end
    end
    return nil
end

local function tapTouchOrMouse(x, y)
    local inset = GuiService:GetGuiInset()
    local ax, ay = x + inset.X, y + inset.Y
    -- Touch (أفضل للتطبيقات/التابلت في روبلوكس)
    pcall(function()
        VirtualInput:SendTouchEvent(1, Enum.UserInputState.Begin.Value, ax, ay)
        task.wait(0.03)
        VirtualInput:SendTouchEvent(1, Enum.UserInputState.End.Value, ax, ay)
    end)
    -- Mouse fallback
    pcall(function()
        VirtualInput:SendMouseButtonEvent(ax, ay, 0, true, game, 0)
        task.wait(0.02)
        VirtualInput:SendMouseButtonEvent(ax, ay, 0, false, game, 0)
    end)
end

local function mineBlock(block)
    stopWalking()
    state.reason = "mining (Tap to Mine)..."
    local cam = Workspace.CurrentCamera
    local lastHpCheck = os.clock()

    for i = 1, CONFIG.MINE_MAX_TAPS do
        if not state.enabled or not block or not block.Parent or carrying() then break end
        local p = objectPosition(block)
        if not p then break end

        -- إذا ابتعدت البلوكة أو اللاعب، قرّب شوي
        if hrp and (hrp.Position - p).Magnitude > CONFIG.STOP_RADIUS + 10 then
            moveToBlock(block)
        end

        if cam then
            pcall(function() cam.CFrame = CFrame.lookAt(cam.CFrame.Position, p) end)
        end

        firePrompts(block)
        local btn = findMineButton()
        if btn then tapButton(btn, true) end

        local vp = cam and cam.ViewportSize or Vector2.new(1280, 720)
        local x, y = vp.X * 0.5, vp.Y * 0.5
        if cam then
            local sp, on = cam:WorldToViewportPoint(p)
            if on and sp.Z > 0 then
                x = math.clamp(sp.X, vp.X * 0.25, vp.X * 0.75)
                y = math.clamp(sp.Y, vp.Y * 0.25, vp.Y * 0.75)
            end
        end

        tapTouchOrMouse(x, y)
        state.mines += 1
        task.wait(0.08)
    end
    markTried(block)
end


local function waitReady()
    while state.enabled do
        local btn = findHud()
        if btn and btn.Visible then
            if not state.needReturn and not state.collecting and not carrying()
                and not cooldownText(buttonText(btn)) then return btn end
            state.reason = "waiting cooldown: " .. buttonText(btn)
        else
            state.reason = "waiting ThrowButton..."
        end
        task.wait(CONFIG.COOLDOWN_POLL)
    end
    return nil
end

local function throwCycle()
    local btn = waitReady()
    if not btn or not state.enabled then return false end
    local _, meter, line = findHud()
    state.lineFound = line ~= nil
    if hrp then
        if not state.homeSaved then state.homePos = hrp.Position; state.homeSaved = true end
        state.throwOrigin = hrp.Position
    end
    tapButton(btn, true)
    state.throws += 1
    state.reason = "thrown, waiting Line"
    if not CONFIG.AUTO_GREEN then
        state.blockPending = CONFIG.AUTO_COLLECT
        return true
    end

    local startX = line and line.AbsolutePosition.X or 0
    local moved, moveDeadline = false, os.clock() + CONFIG.MOVE_WAIT
    while state.enabled and os.clock() < moveDeadline do
        btn, meter, line = findHud()
        state.lineFound = line ~= nil
        if line then
            if startX == 0 then startX = line.AbsolutePosition.X end
            if math.abs(line.AbsolutePosition.X - startX) >= CONFIG.MIN_LINE_DX then moved = true; break end
        end
        RunService.Heartbeat:Wait()
    end
    if not moved or not line then
        state.reason = "Line slow/static, retrying"
        task.wait(0.35)
        return false
    end

    local deadline = os.clock() + CONFIG.WATCH_TIMEOUT
    while state.enabled and os.clock() < deadline do
        btn, meter, line = findHud()
        if not line or not line.Parent then break end
        local r = lineRatio(meter, line)
        if r then
            state.pos = r
            if r >= CONFIG.GREEN_MIN and r <= CONFIG.GREEN_MAX then
                tapButton(btn, true)
                state.hits += 1
                if CONFIG.AUTO_COLLECT then
                    state.blockPending = true
                    state.reason = string.format("HIT %.2f - waiting block", r)
                else
                    state.reason = string.format("HIT %.2f", r)
                end
                return true
            end
        end
        RunService.Heartbeat:Wait()
    end
    state.reason = "no green hit this pass"
    return false
end

local function buildUI()
    local root = playerGui()
    if not root then return end
    for _, g in ipairs(root:GetChildren()) do
        if g:IsA("ScreenGui") and (g.Name:find("ThrowGreen", 1, true) or g.Name:find("AutoThrow", 1, true)) then g:Destroy() end
    end
    local UIS = game:GetService("UserInputService")
    local TweenService = game:GetService("TweenService")
    local rgb, white = Color3.fromRGB, Color3.new(1, 1, 1)
    local ACCENT, CARD, OFF = rgb(124, 92, 255), rgb(30, 32, 44), rgb(70, 74, 90)

    local function make(class, props, parent, radius)
        local o = Instance.new(class)
        for k, v in pairs(props) do o[k] = v end
        o.Parent = parent
        if radius then Instance.new("UICorner", o).CornerRadius = UDim.new(0, radius) end
        return o
    end
    local function button(parent, text, color, size, order)
        return make("TextButton", { Text = text, BackgroundColor3 = color, Size = size, LayoutOrder = order or 0,
            TextColor3 = white, Font = Enum.Font.GothamBold, TextSize = 12, BorderSizePixel = 0 }, parent, 9)
    end

    -- سحب باللمس أو الماوس
    local function draggable(handle, target)
        local start, origin, dragged
        handle.InputBegan:Connect(function(i)
            if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then
                start, origin, dragged = i.Position, target.Position, false
                i.Changed:Connect(function()
                    if i.UserInputState == Enum.UserInputState.End then start = nil end
                end)
            end
        end)
        local conn = UIS.InputChanged:Connect(function(i)
            if start and (i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseMovement) then
                local d = i.Position - start
                if d.Magnitude > 8 then dragged = true end
                target.Position = UDim2.new(origin.X.Scale, origin.X.Offset + d.X, origin.Y.Scale, origin.Y.Offset + d.Y)
            end
        end)
        handle.Destroying:Connect(function() conn:Disconnect() end)
        return function() return dragged end
    end

    local gui = make("ScreenGui", { Name = "AutoThrowV1", ResetOnSpawn = false, DisplayOrder = 50 }, root)

    local open = button(gui, "AT", ACCENT, UDim2.fromOffset(48, 48))
    open.Position = UDim2.new(1, -64, 0.5, -24)
    open.TextSize = 15
    open.Visible = false

    local frame = make("Frame", { Size = UDim2.fromOffset(270, 394), Position = UDim2.new(1, -282, 0.5, -187),
        BackgroundColor3 = rgb(16, 17, 24), BorderSizePixel = 0, Active = true, ClipsDescendants = true }, gui, 14)
    make("UIStroke", { Color = ACCENT, Thickness = 1.5, Transparency = 0.35 }, frame)
    local scale = make("UIScale", { Scale = 1 }, frame)
    local userScale = 1

    -- مقبض التكبير والتصغير بالزاوية
    local grip = make("TextButton", { Size = UDim2.fromOffset(28, 24), Position = UDim2.new(1, -30, 1, -26),
        BackgroundColor3 = ACCENT, Text = "◢", TextColor3 = white, Font = Enum.Font.GothamBold, TextSize = 14,
        AutoButtonColor = false, BorderSizePixel = 0 }, frame, 7)
    local from, base
    grip.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then
            from, base = i.Position, userScale
            i.Changed:Connect(function()
                if i.UserInputState == Enum.UserInputState.End then from = nil end
            end)
        end
    end)
    local resizeConn = UIS.InputChanged:Connect(function(i)
        if from and (i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseMovement) then
            local d = i.Position - from
            userScale = math.clamp(base + (d.X / 270 + d.Y / 394) / 2, 0.55, 1.6)
            scale.Scale = userScale
        end
    end)
    grip.Destroying:Connect(function() resizeConn:Disconnect() end)

    local header = make("Frame", { Size = UDim2.new(1, 0, 0, 40), BackgroundTransparency = 1, Active = true }, frame)
    make("TextLabel", { Size = UDim2.new(1, -54, 1, 0), Position = UDim2.fromOffset(14, 0), BackgroundTransparency = 1,
        Text = "AUTO THROW v1", TextColor3 = white, Font = Enum.Font.GothamBlack, TextSize = 14,
        TextXAlignment = Enum.TextXAlignment.Left }, header)
    local close = button(header, "—", CARD, UDim2.fromOffset(32, 28))
    close.Position = UDim2.new(1, -40, 0, 6)
    draggable(header, frame)
    local wasDragged = draggable(open, open)

    local function setOpen(v)
        if v then
            frame.Visible, open.Visible = true, false
            scale.Scale = userScale * 0.8
            TweenService:Create(scale, TweenInfo.new(0.2, Enum.EasingStyle.Back), { Scale = userScale }):Play()
        else
            frame.Visible, open.Visible = false, true
        end
    end
    close.Activated:Connect(function() setOpen(false) end)
    open.Activated:Connect(function() if not wasDragged() then setOpen(true) end end)

    local body = make("Frame", { Size = UDim2.new(1, -20, 1, -68), Position = UDim2.fromOffset(10, 42),
        BackgroundTransparency = 1 }, frame)
    make("UIListLayout", { Padding = UDim.new(0, 5), SortOrder = Enum.SortOrder.LayoutOrder }, body)

    local green, red = rgb(46, 190, 115), rgb(220, 70, 85)
    local master = button(body, "", green, UDim2.new(1, 0, 0, 36), 1)
    local function paint()
        master.Text = state.enabled and "● RUNNING  (tap to stop)" or "■ STOPPED  (tap to start)"
        master.BackgroundColor3 = state.enabled and green or red
    end
    paint()
    master.Activated:Connect(function()
        state.enabled = not state.enabled
        if not state.enabled then
            state.collecting, state.blockPending = false, false
            stopWalking()
        end
        state.reason = state.enabled and "resumed" or "stopped by user"
        paint()
    end)

    local function toggle(order, label, key)
        local row = button(body, "", CARD, UDim2.new(1, 0, 0, 32), order)
        make("TextLabel", { Size = UDim2.new(1, -60, 1, 0), Position = UDim2.fromOffset(12, 0), BackgroundTransparency = 1,
            Text = label, TextColor3 = white, Font = Enum.Font.GothamMedium, TextSize = 12,
            TextXAlignment = Enum.TextXAlignment.Left }, row)
        local track = make("Frame", { Size = UDim2.fromOffset(38, 20), Position = UDim2.new(1, -48, 0.5, -10),
            BackgroundColor3 = CONFIG[key] and ACCENT or OFF, BorderSizePixel = 0 }, row, 10)
        local knob = make("Frame", { Size = UDim2.fromOffset(16, 16), BackgroundColor3 = white, BorderSizePixel = 0,
            Position = UDim2.fromOffset(CONFIG[key] and 20 or 2, 2) }, track, 8)
        row.Activated:Connect(function()
            CONFIG[key] = not CONFIG[key]
            if key == "AUTO_COLLECT" and not CONFIG.AUTO_COLLECT then
                state.blockPending, state.collecting = false, false
                stopWalking()
            end
            TweenService:Create(track, TweenInfo.new(0.15), { BackgroundColor3 = CONFIG[key] and ACCENT or OFF }):Play()
            TweenService:Create(knob, TweenInfo.new(0.15), { Position = UDim2.fromOffset(CONFIG[key] and 20 or 2, 2) }):Play()
        end)
    end
    toggle(2, "Auto Throw", "AUTO_THROW")
    toggle(3, "Green Timing", "AUTO_GREEN")
    toggle(4, "Auto Collect", "AUTO_COLLECT")
    toggle(5, "Zones Patrol", "ZONE_MODE")

    local row = make("Frame", { Size = UDim2.new(1, 0, 0, 28), BackgroundTransparency = 1, LayoutOrder = 6 }, body)
    local save = button(row, "+ Save Zone", rgb(55, 115, 205), UDim2.new(0.5, -3, 1, 0))
    local clear = button(row, "Clear Zones", rgb(115, 65, 80), UDim2.new(0.5, -3, 1, 0))
    clear.Position = UDim2.new(0.5, 3, 0, 0)
    save.Activated:Connect(function()
        if hrp then
            table.insert(customZones, { name = "CUSTOM_" .. (#customZones + 1), pos = hrp.Position })
            state.reason = "saved custom zone"
        end
    end)
    clear.Activated:Connect(function()
        table.clear(customZones); table.clear(triedBlocks)
        zoneCursor = 1
        state.reason = "cleared zones & cache"
    end)

    local plot = button(body, "Save Plot", ACCENT, UDim2.new(1, 0, 0, 28), 7)
    plot.Activated:Connect(function()
        if hrp then state.plotPos = hrp.Position; plot.Text = "✓ Plot Saved" end
    end)

    local log = make("TextLabel", { Size = UDim2.new(1, 0, 0, 70), LayoutOrder = 8, BackgroundColor3 = CARD,
        BorderSizePixel = 0, TextColor3 = rgb(190, 200, 225), Font = Enum.Font.Code, TextSize = 10, TextWrapped = true,
        TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top }, body, 9)
    make("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingTop = UDim.new(0, 6), PaddingRight = UDim.new(0, 8) }, log)
    task.spawn(function()
        while gui.Parent do
            local dist = state.lastMeters and string.format("%.0fm", state.lastMeters) or "n/a"
            log.Text = string.format("T:%d  H:%d  M:%d  | %s\npos:%.2f | dist:%s\n%s",
                state.throws, state.hits, state.mines, state.zoneLabel, state.pos, dist, state.reason)
            task.wait(0.2)
        end
    end)
end

buildUI()

task.spawn(function()
    while true do
        if state.enabled then
            local m, src = readMeters()
            if m then state.lastMeters, state.meterSrc = m, src end
        end
        task.wait(3) -- أقل تقطيع
    end
end)

task.spawn(function()
    while true do
        if not state.enabled then
            stopWalking()
            task.wait(0.25)
        elseif state.collecting or (state.blockPending and CONFIG.AUTO_COLLECT) then
            task.wait(0.15)
        elseif CONFIG.AUTO_THROW then
            throwCycle()
            task.wait(0.25)
        else
            task.wait(0.25)
        end
    end
end)

task.spawn(function()
    while true do
        if not state.enabled or not CONFIG.AUTO_COLLECT then
            state.blockPending = false
            state.collecting = false
            task.wait(0.25)
            continue
        end

        if carrying() then
            state.collecting = true
            state.blockPending = false
            state.needReturn = true
            if state.plotPos then
                state.reason = "carrying -> plot"
                moveToPos(state.plotPos, 4)
            else
                stopWalking()
                state.reason = "stand in plot, press Save Plot"
            end
            task.wait(0.5)
            state.collecting = carrying() or state.needReturn
        elseif state.needReturn then
            state.collecting = true
            state.reason = "back to throw line"
            if not state.homePos or moveToPos(state.homePos, 4) then
                state.needReturn = false
                state.collecting = false
                state.reason = "at throw line"
            end
        elseif state.blockPending or pickBlock(nil, math.huge) then
            state.collecting = true
            state.zoneLabel = "THROW"
            local origin = state.throwOrigin
            local deadline = os.clock() + CONFIG.BLOCK_SPAWN_WAIT
            local block, blockPos, distance

            repeat
                if not state.enabled or not CONFIG.AUTO_COLLECT then break end
                block, blockPos, distance = pickBlock(origin, math.huge)
                if block then break end
                state.reason = "waiting for dropped block..."
                task.wait(0.3)
            until os.clock() >= deadline

            if block and blockPos and state.enabled and CONFIG.AUTO_COLLECT then
                state.reason = string.format("target found %.0f studs", distance or 0)
                local reached = moveToBlock(block)
                if reached and block.Parent and state.enabled then
                    state.reason = "at block - mining"
                    mineBlock(block)
                elseif not block.Parent then
                    state.reason = "target disappeared"
                else
                    state.reason = "could not reach block"
                    markTried(block)
                end
            elseif state.enabled and CONFIG.AUTO_COLLECT then
                state.reason = "no block found near throw"
            end

            stopWalking()
            state.blockPending = false
            state.collecting = false
        elseif CONFIG.ZONE_MODE then
            local zones = getZones()
            if #zones > 0 then
                state.collecting = true
                local z = zones[((zoneCursor - 1) % #zones) + 1]
                state.zoneLabel = z.name
                state.reason = "patrol -> " .. z.name
                if CONFIG.AUTO_RUN_BTN then
                    local root = playerGui()
                    if root then
                        for _, d in ipairs(root:GetDescendants()) do
                            if d:IsA("GuiButton") and d.Visible and buttonText(d):find("RUN", 1, true) then
                                tapButton(d, true); break
                            end
                        end
                    end
                end
                moveToPos(z.pos)
                local tEnd = os.clock() + CONFIG.ZONE_WAIT_TIME
                while state.enabled and CONFIG.AUTO_COLLECT and not state.blockPending and os.clock() < tEnd do
                    local blk = pickBlock(z.pos, CONFIG.ZONE_SCAN_RADIUS)
                    if blk then
                        if moveToBlock(blk) and blk.Parent and state.enabled then mineBlock(blk) end
                        break
                    end
                    task.wait(0.35)
                end
                zoneCursor += 1
                stopWalking()
                state.collecting = false
            end
        end
        task.wait(0.35)
    end
end)
