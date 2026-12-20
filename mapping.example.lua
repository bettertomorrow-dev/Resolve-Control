return {
    device = nil, -- Exact name reported by list().
    verified = false,
    bindings = {
        -- Fields: kind, channel, number, value.
        -- For jog_left and jog_right, supply every observed direction value.
        jog_left = {},
        jog_right = {},
        play = {},
        split = {},
        nudge_left = {},
        nudge_right = {},
    },
    -- Optional instead of jog_left/jog_right:
    -- absoluteJog = { kind = ..., channel = ..., number = ...,
    --                 modulus = ..., maxDelta = ..., reverse = false },
    shortcuts = {
        jog_left = {{}, "left"},
        jog_right = {{}, "right"},
        play = {{}, "space"},
        split = {{"cmd"}, "\\"},
        nudge_left = {{}, ","},
        nudge_right = {{}, "."},
    },
}
