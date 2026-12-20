local root = assert(debug.getinfo(1, "S").source:match("^@(.*/)"))
local midi = {}
local input, subscription
local session, menu
local heldJog, shutdownHookInstalled
local resolveID = "com.blackmagic-design.DaVinciResolve"

local function integer(value, low, high)
    return type(value) == "number" and value % 1 == 0 and value >= low and value <= high
end

local fields = {
    noteOn = {"note", "velocity", 127},
    controlChange = {"controllerNumber", "controllerValue", 127},
    pitchWheelChange = {false, "pitchChange", 16383},
}

local function address(kind, channel, number)
    local field = fields[kind]
    if not field or not integer(channel, 0, 15) then return end
    if field[1] and not integer(number, 0, 127) then return end
    if not field[1] and number ~= nil then return end
    return kind .. ":" .. channel .. ":" .. (number or "-")
end

local function compile(config)
    assert(type(config.device) == "string" and config.device ~= "", "Set device first")
    local commands, absolute = {}, config.absoluteJog
    local touch = config.rightJogTouch
    if touch then
        assert(address("noteOn", touch.channel, touch.note) and
            integer(touch.velocity, 1, 127), "Invalid right jog touch")
    end
    local absoluteAddress
    if absolute then
        absoluteAddress = assert(address(absolute.kind, absolute.channel, absolute.number),
            "Invalid absoluteJog address")
        assert(absolute.kind ~= "noteOn" and
            integer(absolute.modulus, 3, fields[absolute.kind][3] + 1) and
            integer(absolute.maxDelta, 1, math.min(8, (absolute.modulus - 1) / 2)) and
            (absolute.reverse == nil or type(absolute.reverse) == "boolean"), "Invalid absoluteJog settings")
    end
    local actions = {"jog_left", "jog_right", "play", "split", "nudge_left", "nudge_right"}
    for _, action in ipairs({"select_up", "select_down", "select_left", "select_right", "select_at_playhead",
        "right_jog_backward", "right_jog_forward"}) do
        if config.bindings[action] ~= nil then actions[#actions + 1] = action end
    end
    for _, action in ipairs(actions) do
        local shortcut = config.shortcuts[action]
        assert(type(shortcut) == "table" and type(shortcut[1]) == "table" and
            type(shortcut[2]) == "string" and shortcut[2] ~= "", "Missing shortcut: " .. action)
        local bindings = config.bindings[action]
        local usesAbsolute = absolute and (action == "jog_left" or action == "jog_right")
        assert(type(bindings) == "table" and
            (next(bindings) == nil or (not usesAbsolute and #bindings > 0)),
            "Check bindings: " .. action)
        for _, binding in ipairs(bindings) do
            local key = assert(address(binding.kind, binding.channel, binding.number),
                "Invalid MIDI address: " .. action)
            assert(integer(binding.value, binding.kind == "noteOn" and 1 or 0, fields[binding.kind][3]),
                "Invalid MIDI value: " .. action)
            assert(key ~= absoluteAddress, "Binding overlaps absoluteJog")
            commands[key] = commands[key] or {}
            assert(not commands[key][binding.value], "Duplicate MIDI binding: " .. action)
            commands[key][binding.value] = action
        end
    end
    local previous
    return function(kind, metadata)
        if type(metadata) ~= "table" then return end
        if touch and metadata.channel == touch.channel and metadata.note == touch.note then
            if kind == "noteOff" or (kind == "noteOn" and metadata.velocity == 0) then
                return "right_jog_touch_up", 1
            end
            if kind == "noteOn" and metadata.velocity == touch.velocity then
                return "right_jog_touch_down", 1
            end
        end
        local field = fields[kind]
        if not field then return end
        local key = address(kind, metadata.channel, field[1] and metadata[field[1]] or nil)
        local value = metadata[field[2]]
        if not key or not integer(value, 0, field[3]) then return end
        if absoluteAddress and key == absoluteAddress then
            if value >= absolute.modulus then return end
            local last = previous
            previous = value
            if last == nil then return end
            local delta = (value - last) % absolute.modulus
            if delta > absolute.modulus / 2 then delta = delta - absolute.modulus end
            if delta == 0 or math.abs(delta) > absolute.maxDelta then return end
            if absolute.reverse then delta = -delta end
            return delta < 0 and "jog_left" or "jog_right", math.abs(delta)
        end
        local values = commands[key]
        if values and values[value] then return values[value], 1 end
    end
end

function midi.list()
    return {physical = hs.midi.devices(), virtual = hs.midi.virtualSources()}
end

local function releaseJog()
    local held = heldJog
    if not held then return end
    heldJog = nil
    local ok, err = pcall(held.keyUp.post, held.keyUp, held.app)
    held.watcher:stop()
    if held.timer then held.timer:stop() end
    if not ok then print("Resolve MIDI: could not release K", err) end
end

local function disconnect()
    subscription = nil
    releaseJog()
    if input then
        local oldInput = input
        input = nil
        oldInput:callback(nil)
    end
end

function midi.stop()
    local oldSession = session
    session = nil
    if oldSession then oldSession.timer:stop() end
    disconnect()
end

local function countMatches(names, name)
    local count = 0
    for _, candidate in ipairs(names) do
        if candidate == name then count = count + 1 end
    end
    return count
end

local function sourceFor(name)
    local sources = midi.list()
    local physical = countMatches(sources.physical, name)
    local virtual = countMatches(sources.virtual, name)
    if physical > 1 or virtual > 1 then return end
    if physical == 1 then return hs.midi.new end
    if virtual == 1 then return hs.midi.newVirtualSource end
end

local function subscribe(open, name, callback)
    input = assert(open(name), "Cannot open MIDI source")
    local token = {}
    subscription = token
    input:callback(function(_, device, kind, description, metadata)
        if subscription == token then callback(device, kind, description, metadata) end
    end)
end

local function listen(name, callback)
    local open = assert(sourceFor(name), "Expected one MIDI source named " .. tostring(name))
    subscribe(open, name, callback)
end

function midi.capture(name)
    midi.stop()
    listen(name, function(device, kind, description, metadata)
        print(device, kind, description, hs.inspect(metadata, {newline = " ", indent = ""}))
    end)
end

local function checkLive(config)
    assert(config.verified == true, "Verify MIDI mapping and shortcuts before live mode")
    assert(hs.accessibilityState(false), "Hammerspoon needs Accessibility for live mode")
    if config.rightJogTouch and not shutdownHookInstalled then
        local previous = hs.shutdownCallback
        hs.shutdownCallback = function()
            releaseJog()
            if previous then previous() end
        end
        shutdownHookInstalled = true
    end
end

local function holdJog(config, app)
    if heldJog then return end
    local event = hs.eventtap.event
    local keyDown = assert(event.newKeyEvent({}, "k", true))
    local held = {app = app, pid = app:pid(), keyUp = assert(event.newKeyEvent({}, "k", false))}
    local watcher = hs.application.watcher
    held.watcher = watcher.new(function(_, kind, changed)
        if heldJog == held and kind == watcher.deactivated and
            (not changed or changed:pid() == held.pid) then releaseJog() end
    end)
    held.watcher:start()
    -- Direct start has no menu timer to detect loss of the MIDI source.
    if not session then
        local open = sourceFor(config.device)
        held.timer = hs.timer.doEvery(1, function()
            if heldJog == held and (not open or sourceFor(config.device) ~= open or
                (open == hs.midi.new and not input:isOnline())) then disconnect() end
        end)
    end
    heldJog = held
    local ok, err = pcall(keyDown.post, keyDown, app)
    if not ok then
        releaseJog()
        error(err, 0)
    end
end

local function mappedCallback(config, mode, map)
    return function(_, kind, _, metadata)
        local action, count = map(kind, metadata)
        if not action then return end
        if mode == "dry" then
            print(action, count)
            return
        end
        if action == "right_jog_touch_up" then
            releaseJog()
            return
        end
        if action == "right_jog_touch_down" or action == "right_jog_backward" or action == "right_jog_forward" then
            local app = hs.application.frontmostApplication()
            if not app or app:bundleID() ~= resolveID or not hs.accessibilityState(false) or
                (heldJog and app:pid() ~= heldJog.pid) then
                releaseJog()
                return
            end
            if action == "right_jog_touch_down" then
                holdJog(config, app)
            elseif heldJog then
                local shortcut = config.shortcuts[action]
                local ok, err = pcall(hs.eventtap.keyStroke, shortcut[1], shortcut[2], 0, heldJog.app)
                if not ok then
                    releaseJog()
                    error(err, 0)
                end
            end
            return
        end
        local shortcut = config.shortcuts[action]
        for _ = 1, count do
            local app = hs.application.frontmostApplication()
            if not app or app:bundleID() ~= resolveID or not hs.accessibilityState(false) then return end
            hs.eventtap.keyStroke(shortcut[1], shortcut[2], 0, app)
        end
    end
end

function midi.start(mode, configPath)
    midi.stop()
    assert(mode == "dry" or mode == "live", "Choose dry or live")
    local config = dofile(configPath or root .. "mapping.local.lua")
    local map = compile(config)
    if mode == "live" then checkLive(config) end
    listen(config.device, mappedCallback(config, mode, map))
end

local function refresh(current)
    if session ~= current then return end
    local config = current.config
    local open = sourceFor(config.device)
    -- Virtual sources have no CoreMIDI device object for isOnline().
    if input and open == current.open and
        (open == hs.midi.newVirtualSource or input:isOnline()) then return end
    disconnect()
    current.open = nil
    if not open then return end

    -- A new callback also starts the absolute jog with no previous position.
    local ok = pcall(subscribe, open, config.device, mappedCallback(config, "live", compile(config)))
    if ok then
        current.open = open
    else
        disconnect()
    end
end

function midi.enable(configPath)
    if session then return end
    midi.stop()
    local config = dofile(configPath or root .. "mapping.local.lua")
    compile(config)
    checkLive(config)

    local current = {config = config}
    current.timer = hs.timer.doEvery(1, function() refresh(current) end)
    session = current
    refresh(current)
end

function midi.installMenu(configPath)
    if menu then return end
    menu = assert(hs.menubar.new(), "Cannot create Resolve MIDI menu")
    menu:setTitle("Resolve MIDI")
    menu:setMenu(function()
        local status = session and (input and "Подключён" or "Ждёт Traktor") or "Выключен"
        return {
            {title = status, disabled = true},
            {title = "Включить", disabled = session ~= nil, fn = function()
                local ok, err = pcall(midi.enable, configPath)
                if not ok then
                    midi.stop()
                    hs.alert.show("Resolve MIDI\n" .. tostring(err))
                end
            end},
            {title = "Выключить", fn = midi.stop},
            {title = "Переподключить", disabled = session == nil, fn = function()
                if not session then return end
                disconnect()
                refresh(session)
            end},
        }
    end)
end

return midi
