local M = {}

local function create_floating_window(config, enter)
    if enter == nil then
        enter = false  -- Default to entering the window
    end
    -- Create a buffer
    -- false for no scratch buffer, true for no file
    local buf = vim.api.nvim_create_buf(false, true)

    -- Create the floating window
    local win = vim.api.nvim_open_win(buf, enter, config)

    return { buf = buf, win = win }
end

local state = {
    config = {},
    parsed = {},
    current_slide = 1,
    current_step = 1,
    floats = {},
    presenting = false,
}

vim.api.nvim_set_hl(0, "PPresentWindowBackground", { bg = "#000000" })

function M.setup(config)
    state.config = config or {}
end

--- @class ppresent.Slide
--- @field title string The title of the slide
--- @field body string[] The full body of the slide
--- @field steps string[][] The render states of the slide body
--- @class ppresent.Slides

--- @class ppresent.Slides
--- @field meta table<string, string> The presentation metadata
--- @field slides ppresent.Slide[] The slides of the file

local function is_frontmatter_separator(line)
    return line:match("^%s*%-%-%-%s*$") ~= nil
end

local function parse_frontmatter(lines)
    local meta = {}
    if not is_frontmatter_separator(lines[1] or "") then
        return meta, lines
    end

    local body_start = nil
    for index = 2, #lines do
        if is_frontmatter_separator(lines[index]) then
            body_start = index + 1
            break
        end

        local key, value = lines[index]:match("^%s*([%w_-]+)%s*:%s*(.-)%s*$")
        if key then
            meta[key] = value
        end
    end

    if body_start == nil then
        return {}, lines
    end

    local body = {}
    for index = body_start, #lines do
        table.insert(body, lines[index])
    end

    return meta, body
end

local function copy_lines(lines)
    local copied = {}
    for _, line in ipairs(lines) do
        table.insert(copied, line)
    end
    return copied
end

local function parse_slide_steps(body)
    local steps = {}
    local current = {}

    for _, line in ipairs(body) do
        if line:match("^%s*<!%-%-%s*step%s*%-%->%s*$") then
            table.insert(steps, copy_lines(current))
        elseif line:match("^%s*<!%-%-%s*replace%s*%-%->%s*$") then
            table.insert(steps, copy_lines(current))
            current = {}
        else
            table.insert(current, line)
        end
    end

    table.insert(steps, copy_lines(current))
    return steps
end

--- Takes some lines and parse them into slides
--- @param lines string[] The lines in the buffer
--- @return ppresent.Slides
local function parse_slides(lines)
    local meta, slide_lines = parse_frontmatter(lines)
    local slides = { meta = meta, slides = {} }
    local current_slide = {
        title = "",
        body = {},
        steps = {},
    }
    local separator = "^#%s+"

    local function append_slide(slide)
        slide.steps = parse_slide_steps(slide.body)
        table.insert(slides.slides, slide)
    end

    for _, line in ipairs(slide_lines) do
        if line:find(separator) then
            if #current_slide.title > 0 then
                append_slide(current_slide)
            end
            current_slide = {
                title = line,
                body = {},
                steps = {},
            }
        else
            table.insert(current_slide.body, line)
        end
    end
    append_slide(current_slide)
    return slides
end

--- Creates the window configurations for the presentation
--- @return table configurations Table containing:
---   - background vim.api.keyset.win_config: Background window config.
---   - header vim.api.keyset.win_config: Header window config.
---   - body vim.api.keyset.win_config: Body window config.
local function create_window_configurations()
    local width = vim.o.columns
    local height = vim.o.lines

    local header_height = 1 + 2  -- 1 + border
    local footer_height = 1  -- 1, no border
    local body_height = height - header_height - footer_height - 2 - 1 -- for our own boder

    return {
        background = {
            relative = "editor",
            width = width,
            height = height,
            style = "minimal",
            col = 1,
            row = 0,
            border = { " ", " ", " ", " ", " ", " ", " ", " ", },
            zindex = 1,
        },
        header = {
            relative = "editor",
            width = width,
            height = 1,
            style = "minimal",
            border = "rounded",
            col = 1,
            row = 0,
            zindex = 2,
        },
        body = {
            relative = "editor",
            width = width - 8,
            height = body_height-1,
            style = "minimal",
            col = 2,
            row = 3,
            border = { " ", " ", " ", " ", " ", " ", " ", " ", },
        },
        footer = {
            relative = "editor",
            width = width,
            height = 1,
            style = "minimal",
            border = "rounded",
            -- TODO: Just a border on the top?
            -- border = "rounded",
            col = 1,
            row = height - 1,
            zindex = 2,
        }
    }
end

local present_keymap = function(mode, key, callback)
    vim.keymap.set(mode, key, callback, {
        buffer = state.floats.body.buf,
    })
end

local foreach_float = function(cb)
    for name, float in pairs(state.floats) do
        cb(name, float)
    end
end

M.start_presentation = function(opts)
    if state.presenting then
        return
    end
    opts = opts or {}
    opts.bufnr = opts.bufnr or 0
    opts.start_hook = opts.start_hook or state.config.start_hook or nil
    opts.end_hook = opts.end_hook or state.config.end_hook or nil
    local filetype = vim.bo[opts.bufnr].filetype
    if not filetype:match("^markdown") then
        return
    end
    local lines = vim.api.nvim_buf_get_lines(opts.bufnr, 0, -1, false)
    state.parsed = parse_slides(lines)
    state.current_slide = 1
    state.current_step = 1
    state.title = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(opts.bufnr), ":t")
    state.author = state.parsed.meta.author
    if state.parsed.meta.title and state.parsed.meta.title ~= "" then
        state.title = state.parsed.meta.title
    end
    -- check if the file is a markdown
    if vim.bo[opts.bufnr].filetype ~= "markdown" then
        return
    end

    local windows = create_window_configurations()

    state.floats.background = create_floating_window(windows.background, false)
    state.floats.header = create_floating_window(windows.header, false)
    state.floats.body = create_floating_window(windows.body, true)
    state.floats.footer = create_floating_window(windows.footer, false)

    foreach_float(function(_, float)
        vim.bo[float.buf].filetype = "markdown"
        vim.bo[float.buf].syntax = "markdown"
        vim.api.nvim_set_option_value(
            "winhighlight",
            "Normal:PPresentWindowBackground,FloatBorder:PPresentWindowBackground",
            { win = float.win }
        )
    end)

    vim.bo[state.floats.header.buf].filetype = "markdown"
    vim.bo[state.floats.body.buf].filetype = "markdown"

    local function set_slide_content(idx)
        local width = vim.o.columns
        local slide = state.parsed.slides[idx]
        local padding = string.rep(" ", (width - #slide.title) / 2)
        local title = padding .. slide.title
        vim.api.nvim_buf_set_lines(state.floats.header.buf, 0, -1, false, { title })
        vim.api.nvim_buf_set_lines(
            state.floats.body.buf,
            0,
            -1,
            false,
            slide.steps[state.current_step] or slide.body
        )
        local presentation_label = state.title
        if state.author and state.author ~= "" then
            presentation_label = string.format("%s | %s", presentation_label, state.author)
        end
        local footer = string.format(
            " %d / %d | %s",
            state.current_slide,
            #state.parsed.slides,
            presentation_label
        )
        vim.api.nvim_buf_set_lines(state.floats.footer.buf, 0, -1, false, { footer })
    end

    present_keymap("n", "n", function ()
        local slide = state.parsed.slides[state.current_slide]
        if state.current_step < #slide.steps then
            state.current_step = state.current_step + 1
        else
            state.current_slide = math.min(state.current_slide + 1, #state.parsed.slides)
            state.current_step = 1
        end
        set_slide_content(state.current_slide)
    end)

    present_keymap("n", "p", function ()
        if state.current_step > 1 then
            state.current_step = state.current_step - 1
        else
            state.current_slide = math.max(state.current_slide - 1, 1)
            state.current_step = #state.parsed.slides[state.current_slide].steps
        end
        set_slide_content(state.current_slide)
    end)

    present_keymap("n", "q", function ()
        vim.api.nvim_win_close(state.floats.body.win, true)
    end)

    if opts.start_hook then
        opts.start_hook(state)
    end

    local restore = {
        cmdheight = {
            original = vim.o.cmdheight,
            present = 0,
        },
    }

    -- Set options for the floating window in presentation mode
    for option, config in pairs(restore) do
        vim.o[option] = config.present
    end

    vim.api.nvim_create_autocmd("BufLeave", {
        buffer = state.floats.body.buf,
        callback = function()
            -- Restore original options when leaving the floating window
            for option, config in pairs(restore) do
                vim.o[option] = config.original
            end

            foreach_float(function(_, float)
                pcall(vim.api.nvim_win_close, float.win, true)
            end)
            if opts.end_hook then
                opts.end_hook(state)
            end
            state.presenting = false
        end,
    })

    vim.api.nvim_create_autocmd("VimResized", {
        group = vim.api.nvim_create_augroup("ppresent-resized", {}),
        callback = function()
            if not vim.api.nvim_win_is_valid(state.floats.body.win) or state.floats.body.win == nil then
                return
            end
            local updated = create_window_configurations()
            foreach_float(function(name, float)
                vim.api.nvim_win_set_config(float.win, updated[name])
            end)
            set_slide_content(state.current_slide)
        end,
    })

    set_slide_content(state.current_slide)
    state.presenting = true
end

return M
