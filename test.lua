local runFile = dofile
local config = runFile("./mapping.example.lua")
local midi = runFile("./resolve-midi.lua")
local log, keys, callback = {}, {}, nil
local foreground, accessible = "Finder", false
local resolve = "com.blackmagic-design.DaVinciResolve"
local app = {bundleID = function() return foreground end}
local opened
local opens, offline, failOpen = 0, false, false
local function openDevice(kind, name)
    assert(name == "Test MIDI" and callback == nil)
    opens = opens + 1
    opened = kind
    if failOpen then return nil end
    return {
        isOnline = function() assert(kind == "physical"); return not offline end,
        callback = function(_, handler)
            assert(handler == nil or callback == nil)
            callback = handler
        end,
    }
end
local physical, virtual = {}, {"Test MIDI"}

hs = {
    midi = {
        devices = function() return physical end,
        virtualSources = function() return virtual end,
        new = function(name) return openDevice("physical", name) end,
        newVirtualSource = function(name) return openDevice("virtual", name) end,
    },
    application = {frontmostApplication = function() return foreground and app end},
    accessibilityState = function(prompt) assert(prompt == false); return accessible end,
    eventtap = {keyStroke = function(mods, key, delay, target)
        assert(target == app and foreground == resolve and accessible and delay == 0)
        keys[#keys + 1] = table.concat(mods, "+") .. ":" .. key
    end},
    inspect = function(metadata) return metadata.data end,
}

local report = print
print = function(...) log[#log + 1] = {...} end
dofile = function(path)
    if path == "test-config" then return config end
    return runFile(path)
end

local function emit(kind, metadata)
    callback({}, "Test MIDI", kind, "description", metadata)
end

local function cc(value)
    emit("controlChange", {channel = 1, controllerNumber = 9, controllerValue = value})
end

local function note(number, velocity, kind)
    emit(kind or "noteOn", {channel = 1, note = number, velocity = velocity})
end

local function rejects(message, ...)
    local ok, err = pcall(midi.start, ...)
    assert(not ok and tostring(err):find(message, 1, true) and not callback, tostring(err))
end

midi.capture("Test MIDI")
assert(opened == "virtual")
local stopped = callback
emit("systemExclusive", {data = "synthetic hex"})
assert(log[1][2] == "systemExclusive" and log[1][4] == "synthetic hex")
midi.stop()
stopped({}, "Test MIDI", "noteOn", "", {})
assert(#log == 1 and not callback and #keys == 0)
rejects("Set device first", "live", "test-config")

-- These values are synthetic and never loaded by the user entry point.
config.device = "Test MIDI"
config.bindings.jog_left = {{kind = "controlChange", channel = 1, number = 9, value = 7}}
config.bindings.jog_right = {{kind = "controlChange", channel = 1, number = 9, value = 8}}
for index, action in ipairs({"play", "split", "nudge_left", "nudge_right"}) do
    config.bindings[action] = {{kind = "noteOn", channel = 1, number = index, value = 11}}
end

rejects("Verify MIDI", "live", "test-config")
physical = {"Test MIDI", "Test MIDI"}
rejects("Expected one MIDI source", "dry", "test-config")
physical, virtual = {"Test MIDI"}, {"Test MIDI", "Test MIDI"}
rejects("Expected one MIDI source", "dry", "test-config")
physical, virtual = {}, {}
rejects("Expected one MIDI source", "dry", "test-config")
physical, virtual = {"Test MIDI"}, {"Test MIDI"}
midi.start("dry", "test-config")
assert(opened == "physical")
note(1, 11)
note(1, 0)
note(1, 11, "noteOff")
cc(7)
cc(8)
cc(0)
assert(#log == 4 and #keys == 0)
assert(log[2][1] == "play" and log[2][2] == 1)
assert(log[3][1] == "jog_left" and log[4][1] == "jog_right")

config.verified = true
rejects("Accessibility", "live", "test-config")
accessible = true
midi.start("live", "test-config")
note(2, 11)
foreground = nil
note(2, 11)
assert(#keys == 0)
foreground = resolve
note(1, 11)
note(1, 11, "noteOff")
note(1, 11)
note(2, 11)
note(3, 11)
note(4, 11)
cc(7)
cc(8)
accessible = false
note(2, 11)
assert(table.concat(keys, "|") == ":space|:space|cmd:\\|:,|:.|:left|:right")

config.bindings.jog_left = config.bindings.jog_right
rejects("Duplicate MIDI", "dry", "test-config")
config.bindings.jog_left, config.bindings.jog_right = {}, {}
config.absoluteJog = {kind = "controlChange", channel = 1, number = 9, modulus = 128, maxDelta = 3}
midi.start("dry", "test-config")
cc(127)
cc(1)
cc(0)
cc(0)
cc(64)
assert(#log == 6 and log[5][1] == "jog_right" and log[5][2] == 2)
assert(log[6][1] == "jog_left" and log[6][2] == 1)
midi.stop()
local tick, menuItems, alert
hs.timer = {doEvery = function(interval, fn)
    assert(interval == 1 and not tick)
    tick = fn
    return {stop = function() tick = nil end}
end}
hs.menubar = {new = function()
    assert(not menuItems)
    return {
        setTitle = function(_, title) assert(title == "Resolve MIDI") end,
        setMenu = function(_, fn) menuItems = fn end,
    }
end}
hs.alert = {show = function(message) alert = message end}
local function status(expected)
    assert(menuItems()[1].title == expected)
end

midi.installMenu("test-config")
midi.installMenu("test-config")
status("Выключен")
assert(not tick and not callback)
menuItems()[2].fn()
assert(alert:find("Accessibility", 1, true) and not tick and not callback)
accessible = true
config.verified = false
menuItems()[2].fn()
assert(alert:find("Verify MIDI", 1, true) and not tick and not callback)
config.verified = true
physical, virtual = {}, {}
menuItems()[2].fn()
status("Ждёт Traktor")
assert(tick and not callback)

virtual = {"Test MIDI"}
local beforeOpen, beforeKeys = opens, #keys
failOpen = true
tick()
status("Ждёт Traktor")
assert(not callback)
failOpen = false
tick()
status("Подключён")
local oldCallback = callback
midi.enable("test-config")
tick()
assert(opens == beforeOpen + 2 and callback == oldCallback and opened == "virtual")
note(1, 11)
cc(10)
assert(#keys == beforeKeys + 1)

virtual = {}
tick()
status("Ждёт Traktor")
assert(not callback)
oldCallback({}, "Test MIDI", "noteOn", "", {channel = 1, note = 1, velocity = 11})
assert(#keys == beforeKeys + 1)

virtual = {"Test MIDI"}
tick()
tick()
assert(opens == beforeOpen + 3 and callback ~= oldCallback)
cc(11)
assert(#keys == beforeKeys + 1)
cc(12)
note(1, 11)
assert(#keys == beforeKeys + 3)
oldCallback({}, "Test MIDI", "noteOn", "", {channel = 1, note = 1, velocity = 11})
assert(#keys == beforeKeys + 3)

physical = {"Test MIDI"}
tick()
assert(opened == "physical" and opens == beforeOpen + 4)
physical = {"Test MIDI", "Test MIDI"}
tick()
status("Ждёт Traktor")
physical = {"Test MIDI"}
tick()
status("Подключён")
local active = callback
menuItems()[4].fn()
assert(callback and callback ~= active)

local stoppedTick, stoppedCallback = tick, callback
menuItems()[3].fn()
status("Выключен")
stoppedTick()
stoppedCallback({}, "Test MIDI", "noteOn", "", {channel = 1, note = 1, velocity = 11})
assert(not tick and not callback and #keys == beforeKeys + 3)
menuItems()[2].fn()
status("Подключён")
local restarted = opens
stoppedTick()
assert(opens == restarted)
midi.stop()
assert(not callback and not tick)
print, dofile, hs = report, runFile, nil
print("OK: capture, dry, live guards, mapping, menu and reconnect")
