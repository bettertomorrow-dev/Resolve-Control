local contract = dofile("./mapping-json.lua")
local function key(name) return {mods = {}, key = name} end
local function device(uid, controls)
    return {version = 1, uid = uid, device = "Synthetic", controls = controls}
end
local press = {144, 1, 127}
local rotate = {176, 2, 1}
local config = device(1, {
    {label = "Play", bytes = press, shortcut = key("space")},
    {label = "Other pad", bytes = {144, 5, 127}, shortcut = key("space")},
    {label = "Release", bytes = {128, 1, 10}, shortcut = key("a")},
    {label = "Touch", bytes = {144, 2, 100}, release = {128, 2, 0}, shortcut = key("k")},
    {label = "Forward", bytes = rotate, whileHeld = "Touch", shortcut = key("l")},
    {label = "Backward", bytes = {176, 2, 127}, whileHeld = "Touch", shortcut = key("j")},
    {label = "Wrapped right", bytes = {176, 10}, wrap = {direction = 1, modulus = 128, maxDelta = 4},
        shortcut = key("right")},
    {label = "Wrapped left", bytes = {176, 10}, wrap = {direction = -1, modulus = 128, maxDelta = 4},
        shortcut = key("left")},
})
local match, reset = contract.compile(config)
local compound = device(4, {
    {label = "Conditional", bytes = press, shortcut = key("space"), condition = {held = "Modifier"}},
})
local compiled, reason = pcall(contract.compile, compound)
assert(not compiled and reason:find("Composite gesture conditions are unsupported", 1, true))
compound.version = 2
assert(not pcall(contract.compile, compound))
print("OK: reserved composite condition rejected before matching")
local other = contract.compile(device(2, {{label = "Split", bytes = press, shortcut = key("b")}}))
assert(match(press).label == "Play" and other(press).label == "Split")
assert(match({144, 5, 127}).shortcut.key == "space")
assert(match({144, 1, 0}).label == "Release")
assert(not match(rotate))
local _, phase = match({144, 2, 100})
assert(phase == "down" and not match({144, 2, 100}))
assert(match(rotate).label == "Forward")
assert(match({176, 2, 127}).label == "Backward")
_, phase = match({144, 2, 0})
assert(phase == "up" and not match(rotate))
match({144, 2, 100})
reset()
assert(not match(rotate) and not match({128, 2, 0}))
assert(not match({176, 10, 127}))
local control, _, count = match({176, 10, 1})
assert(control.label == "Wrapped right" and count == 2)
control, _, count = match({176, 10, 127})
assert(control.label == "Wrapped left" and count == 2)
assert(not match({176, 10, 100}))
config.controls[#config.controls + 1] = {label = "Duplicate", bytes = press, shortcut = key("space")}
assert(pcall(contract.compile, config))
config.controls[#config.controls].shortcut = key("b")
assert(not pcall(contract.compile, config))
config.version = 2
assert(not pcall(contract.compile, config))
print("OK: JSON contract, independent devices, conflicts, press/release, relative and wrapped jog, touch and reset")

local v2 = {
    version = 2, deviceType = "midi", uid = 5, device = "Synthetic v2",
    physicalControls = {{id = "wheel", label = "Right jog", type = "Control Change Relative"}},
    gestures = {
        {id = "down", controlID = "wheel", label = "Touch", midi = {bytes = {144, 2, 100}, release = {128, 2, 0}, anyNoteVelocity = true}},
        {id = "turn", controlID = "wheel", label = "Clockwise", midi = {bytes = rotate}, legacyWhileHeld = "down"},
        {id = "free", controlID = "wheel", label = "Counterclockwise", midi = {bytes = {176, 2, 127}}},
    },
    bindings = {down = key("k"), turn = {key = "l", mods = {}, label = "Shuttle"}},
}
local matchV2 = contract.compile(v2)
assert(not matchV2(rotate))
matchV2({144, 2, 80})
assert(matchV2(rotate).shortcut.label == "Shuttle" and not matchV2({176, 2, 127}))
local _, releaseV2 = matchV2({128, 2, 0})
assert(releaseV2 == "up" and not matchV2(rotate))
v2.deviceType = nil
assert(pcall(contract.compile, v2))
v2.deviceType = "gamepad"
local accepted, reason = pcall(contract.compile, v2)
assert(not accepted and reason:find("Unsupported mapping device type", 1, true))
v2.deviceType = "midi"
v2.gestures[2].condition = {held = "down"}
assert(not pcall(contract.compile, v2))
v2.gestures[2].condition = nil
v2.bindings.unknown = key("b")
assert(not pcall(contract.compile, v2))
print("OK: JSON v2 bindings, unassigned gestures, legacy hold and rejected references")

local legacy = dofile("./mapping.example.lua")
legacy.bindings.play = {{kind = "noteOn", channel = 0, number = 1, value = 127}}
legacy.rightJogTouch = {channel = 0, note = 2, velocity = 100}
legacy.bindings.right_jog_forward = {{kind = "controlChange", channel = 0, number = 2, value = 1}}
legacy.shortcuts.right_jog_forward = {{}, "l"}
local migrate = dofile("./migrate-mapping.lua")
local converted = migrate(legacy, 3, "Synthetic migration")
local migrated = contract.compile(converted)
assert(#converted.controls == 3 and migrated(press).shortcut.key == "space")
assert(not migrated(rotate))
migrated({144, 2, 100})
assert(migrated(rotate).shortcut.key == "l")
migrated({128, 2, 0})
assert(not migrated(rotate))
print("OK: synthetic legacy copy conversion")

local preview = dofile("./mapping-preview.lua")
local devices = {"First", "Second"}
local callbacks, timers, messages, files = {}, {}, {}, {}
for index, name in ipairs(devices) do
    local entry = device(index, {{label = name, bytes = press, shortcut = key("space")}})
    entry.device = name
    files["test/device-" .. index .. ".json"] = entry
end
files["test/device-2.json"].controls[1].label = "Older Second"
files["test/device-2.v2.json"] = {
    version = 2, deviceType = "midi", uid = 2, device = "Second",
    physicalControls = {{id = "pad", label = "Pad"}},
    gestures = {{id = "play", controlID = "pad", label = "Second", midi = {bytes = press}}},
    bindings = {play = key("space")},
}
local log = print
print = function(label) messages[#messages + 1] = label end
hs = {
    fs = {},
    json = {read = function(path) return files[path] end},
    timer = {doEvery = function(_, tick)
        timers.tick = tick
        return {stop = function() timers.tick = nil end}
    end},
    midi = {
        devices = function() return devices end,
        virtualSources = function() return {} end,
        new = function(name)
            return {
                callback = function(_, fn) callbacks[name] = fn end,
                isOnline = function() return true end,
            }
        end,
    },
}
-- Directory iterators yield filenames as their first return value.
hs.fs.dir = function()
    return coroutine.wrap(function()
        coroutine.yield("device-1.json")
        coroutine.yield("device-2.v2.json")
        coroutine.yield("device-2.json")
    end)
end
local function play(callback)
    callback(nil, nil, "noteOn", nil, {channel = 0, note = 1, velocity = 127})
end
preview.start("test")
play(callbacks.First)
play(callbacks.Second)
assert(messages[1] == "First" and messages[2] == "Second")
local stale = callbacks.First
devices = {"First", "First", "Second"}
timers.tick()
assert(not callbacks.First and callbacks.Second)
play(stale)
assert(#messages == 2)
devices = {"First", "Second"}
timers.tick()
assert(callbacks.First and callbacks.First ~= stale)
play(callbacks.First)
preview.stop()
assert(#messages == 3 and not callbacks.First and not callbacks.Second and not timers.tick)
print, hs = log, nil
print("OK: dry Hammerspoon preview, two devices, ambiguous names, reconnect and stop")
