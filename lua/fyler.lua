--- Author   : Lavin Raj Mohan <lavinrajmohan@gmail.com>
--- Homepage : |https://github.com/FylerOrg/fyler.nvim|
--- License  : Apache 2.0
--- Tags     : *fyler.nvim* *fyler.txt*

--- TABLE OF CONTENTS ~
---
--- 1. Introduction                                          |fyler.introduction|
--- 2. Requirements                                          |fyler.requirements|
--- 3. Usage                                                        |fyler.usage|
--- 4. Setup                                                        |fyler.setup|
---
---@tag fyler.table-of-contents

--- INTRODUCTION ~
---
--- Fyler.nvim is |oil.nvim| inspired file manager plugin for neovim which can
--- manipulate file system like a neovim buffer and provide a proper file-tree
--- representation of items.
---
---@tag fyler.introduction

--- REQUIREMENTS ~
---
--- - Neovim >= 0.11
---
---@tag fyler.requirements

--- USAGE ~
---
--- Open Fyler using the `:Fyler` command:
---
--- >vim
---   :Fyler                    " Open the finder
---   :Fyler root_path=<path>   " Use a different directory path
---   :Fyler kind=<buffer_kind> " Open specified kind directly
--- <
---
--- Open Fyler from Lua:
---
--- >lua
---   local fyler = require('fyler')
---
---   -- open using defaults
---   fyler.open()
---
---   -- open as a left most split
---   fyler.open({ kind = "split_left_most" })
---
---   -- open with different directory
---   fyler.open({ root_path = "~" })
---
---   -- You can map this to a key
---   vim.keymap.set("n", "<leader>e", fyler.open, { desc = "Fyler.nvim - Open" })
---
---   -- Wrap in a function to pass additional arguments
---   vim.keymap.set(
---       "n",
---       "<leader>e",
---       function() fyler.open({ kind = "split_left_most" }) end,
---       { desc = "Fyler.nvim - Open" }
---   )
--- <
---
---@tag fyler.usage

local Fyler = {}
local H = {}
local did_setup = false

-- A unified module system similar to |snacks.nvim|. It holds a lazy import
-- function with a namespace of `Fyler` so that it won't conflict with other
-- globals.
--
---@param module_name string
---@return table
Fyler.import = function(module_name)
  -- A function to check whether a module was found or not?
  return setmetatable({ is_found = function() return (pcall(require, module_name)) end }, {
    __call = function(_, ...)
      -- Returned table handles callable behaviour.
      return require(module_name)(...)
    end,
    __index = function(_, k)
      -- Returned table handles indexable behaviour.
      return require(module_name)[k]
    end,
  })
end

local util = Fyler.import('fyler.util')

H.setup_autocmds = function()
  local config = Fyler.import('fyler.config').DATA
  local finder = Fyler.import('fyler.finder')

  local gr = vim.api.nvim_create_augroup('FylerFinder', {})
  local au = function(event, pattern, callback, desc)
    vim.api.nvim_create_autocmd(event, { group = gr, pattern = pattern, callback = callback, desc = desc })
  end

  -- Ensure highlight groups follow the current theme.
  au('ColorScheme', '*', H.setup_highlights, 'Ensure colors')

  -- Window-relative decoration alignment needs fresh geometry after resizing.
  au('WinResized', '*', function()
    local instance = finder.instance_get_or_nil()
    if instance then Fyler.import('fyler.decorations').relayout(instance) end
  end, 'Realign finder decorations')

  -- Tracking prior window which could have many use-cases but currently
  -- using it for find and goto a suitable window.
  au('WinEnter', '*', function()
    if vim.bo.filetype == 'fyler_finder' then return end

    local win_config = vim.api.nvim_win_get_config(vim.api.nvim_get_current_win())
    if win_config and (#win_config.relative > 0 or win_config.external) then return end

    util.window_set_prior(vim.api.nvim_get_current_tabpage(), vim.api.nvim_get_current_win())
  end, 'Track prior window')

  -- Preventing user from opening any file into split and floating style
  -- window and redirect to a suitable window.
  au('BufEnter', '*', function()
    if vim.bo.filetype == 'fyler_finder' then return end

    local prior_buf_id = vim.fn.bufnr('#')
    if prior_buf_id < 1 then return end

    if not (vim.bo[prior_buf_id].filetype == 'fyler_finder') then return end

    local current_tab_id = vim.api.nvim_get_current_tabpage()
    local current_win_id = vim.api.nvim_get_current_win()

    local instance = finder.instance_get_or_nil(current_tab_id)
    if not instance then return end

    if not (instance.win_id == current_win_id) then return end

    if instance.opts.kind == 'replace' then return end

    local buf_id = vim.api.nvim_get_current_buf()
    local bufname = vim.api.nvim_buf_get_name(0)
    vim.api.nvim_win_set_buf(instance.win_id, instance.buf_id)
    vim.schedule(function()
      finder.window_goto_suitable(instance, bufname)
      vim.api.nvim_set_current_buf(buf_id)
    end)
  end, 'Redirect file open to suitable window')

  if config.use_as_default_explorer then
    -- NOTE: Builtin directory browsing moved from netrw's `FileExplorer`
    -- augroup (<= 0.12) to the `nvim.dir` augroup (>= 0.13, where netrw is
    -- an opt-in pack). Clearing both makes fyler the directory browser on
    -- either version; every call is a no-op when the group does not exist.
    -- The immediate clear covers post-startup setup (e.g. tests), the
    -- one-shot VimEnter clear covers setup that runs before the builtin
    -- plugins load.
    vim.cmd('silent! autocmd! FileExplorer *')
    vim.cmd('autocmd VimEnter * ++once silent! autocmd! FileExplorer *')
    local disable_dir = function() pcall(vim.api.nvim_del_augroup_by_name, 'nvim.dir') end
    disable_dir()
    vim.api.nvim_create_autocmd('VimEnter', {
      pattern = '*',
      callback = disable_dir,
      desc = 'Disable builtin directory browser',
    })

    -- NOTE: On 0.13+ the builtin `dir` browser still claims a directory
    -- buffer synchronously in its BufEnter handler (setting
    -- `filetype=directory`) before any scheduled callback can run. The
    -- documented replacement hook is `FileType directory`: take over
    -- there instead. On older versions nothing sets that filetype, so
    -- this stays inert and the BufEnter hijack below does the work.
    vim.api.nvim_create_autocmd('FileType', {
      group = gr,
      pattern = 'directory',
      callback = function(ev)
        if vim.wo.diff then return end

        local buf_name = vim.api.nvim_buf_get_name(ev.buf)
        if vim.fn.isdirectory(buf_name) == 0 then return end

        vim.schedule(function()
          if not util.buffer_is_valid(ev.buf) then return end

          local origin_win_id = vim.api.nvim_get_current_win()
          local wins = vim.fn.win_findbuf(ev.buf)
          if #wins == 0 then return end

          for _, win_id in ipairs(wins) do
            local is_origin = win_id == origin_win_id
            if is_origin then vim.api.nvim_set_current_win(win_id) end
            local alt_buf_id = vim.fn.bufnr('#')
            if
              not (
                util.buffer_is_valid(alt_buf_id)
                and alt_buf_id ~= ev.buf
                and vim.bo[alt_buf_id].filetype ~= 'fyler_finder'
                and vim.bo[alt_buf_id].filetype ~= 'directory'
                and vim.fn.isdirectory(vim.api.nvim_buf_get_name(alt_buf_id)) == 0
              )
            then
              alt_buf_id = vim.api.nvim_create_buf(false, true)
              vim.bo[alt_buf_id].bufhidden = 'wipe'
            end
            vim.api.nvim_win_set_buf(win_id, alt_buf_id)
          end

          pcall(vim.api.nvim_buf_delete, ev.buf, { force = true })
          if util.window_is_valid(origin_win_id) then vim.api.nvim_set_current_win(origin_win_id) end
          Fyler.open({ root_path = buf_name })
        end)
      end,
      desc = 'Track directory filetype',
    })

    -- TODO: supports all schemes
    -- Hijack directory buffers similar to |netrw|.
    au('BufEnter', '*', function(ev)
      -- Open explorer only on intentional directory edit (not in a script)
      if vim.api.nvim_get_current_buf() ~= ev.buf or vim.wo.diff then return end

      -- NOTE: Leave buffers claimed by netrw (`filetype=netrw`) alone. On
      -- 0.13+ core filetype detection also tags directory buffers
      -- (`filetype=directory`) even with the builtin browser disabled,
      -- and that filetype is sticky: re-entering such a buffer (e.g.
      -- `:bprev`) fires no new FileType event for the hook above to take
      -- over in. Handle it from here instead, unless a live builtin
      -- listing owns the buffer (`nvim_dir` state / `nowrite` buftype).
      local filetype = vim.bo.filetype
      if filetype == 'netrw' then return end
      if filetype == 'directory' and (vim.b[ev.buf].nvim_dir ~= nil or vim.bo[ev.buf].buftype == 'nowrite') then
        return
      end

      local buf_name = vim.api.nvim_buf_get_name(0)
      if vim.fn.isdirectory(buf_name) == 0 then return end

      -- Delay opening to not act if the buffer was opened temporarily in a script
      vim.schedule(function()
        if vim.api.nvim_get_current_buf() ~= ev.buf or vim.wo.diff then return end

        local origin_win_id = vim.api.nvim_get_current_win()
        local dir_buf_id = ev.buf

        -- NOTE: `nvim_buf_delete` closes windows displaying the buffer, so
        -- first switch every such window to its alternate buffer (or a
        -- scratch), mirroring `Finder:close()` for the `replace` kind.
        -- Deleting afterwards cannot close (or move focus away from) the
        -- window the directory was edited in.
        for _, win_id in ipairs(vim.fn.win_findbuf(dir_buf_id)) do
          local alt_buf_id = vim.api.nvim_win_call(win_id, function() return vim.fn.bufnr('#') end)
          if
            not (
              util.buffer_is_valid(alt_buf_id)
              and alt_buf_id ~= dir_buf_id
              and vim.bo[alt_buf_id].filetype ~= 'fyler_finder'
              and vim.fn.isdirectory(vim.api.nvim_buf_get_name(alt_buf_id)) == 0
            )
          then
            alt_buf_id = vim.api.nvim_create_buf(false, true)
            vim.bo[alt_buf_id].bufhidden = 'wipe'
          end
          vim.api.nvim_win_set_buf(win_id, alt_buf_id)
        end

        pcall(vim.api.nvim_buf_delete, dir_buf_id, { force = true })
        if util.window_is_valid(origin_win_id) then vim.api.nvim_set_current_win(origin_win_id) end
        Fyler.open({ root_path = buf_name })
      end)
    end, 'Track directory edit')
  end

  -- Follow current file inside the tree if possible.
  if config.follow_current_file then
    au('BufEnter', '*', function()
      if vim.bo.filetype == 'fyler_finder' then return end

      local buf_name = vim.api.nvim_buf_get_name(0)
      if not buf_name or buf_name == '' then return end

      local instance = finder.instance_get_or_nil()
      if not instance then return end

      instance:follow({ target_path = buf_name })
    end, 'Follow current file')
  end
end

H.setup_highlights = function()
  local getbg = function(group) return util.highlight_get_color(group, 'bg') end
  local getfg = function(group) return util.highlight_get_color(group, 'fg') end

  -- stylua: ignore
  local palette = {
    bg   = getbg('Normal'),
    blue = getfg('Directory'),
    fg   = getfg('Normal'),
    grey = getfg('NonText'),
  }

  -- stylua: ignore
  local highlights = {
    FylerDirectoryIcon = { fg = palette.blue },
    FylerDirectoryName = { fg = palette.blue },
    FylerFloat         = { bg = palette.bg, fg = palette.fg },
    FylerFloatBorder   = { bg = palette.bg, fg = palette.fg },
    FylerFloatTitle    = { bg = palette.bg, fg = palette.fg },
    FylerIndentGuide   = { fg = palette.grey },
    FylerNormal        = { fg = palette.fg },
    FylerWinpickMarker = { bg = palette.blue, fg = palette.bg }
  }

  local hooks = Fyler.import('fyler.config').DATA.hooks
  if hooks.on_highlight then hooks.on_highlight(highlights, palette) end

  for name, value in pairs(highlights) do
    value.default = true
    vim.api.nvim_set_hl(0, name, value)
  end

  Fyler.import('fyler.extensions').run_hook('highlights_post')
end

---@param user_config fyler.UserConfig|nil
Fyler.setup = function(user_config)
  -- A safety check to prevent NVIM < 0.11, although it could work for some lower
  -- versions as well but better safe then sorry.
  if vim.fn.has('nvim-0.11') == 0 then
    vim.notify('Fyler.nvim requires at least NVIM 0.11', vim.log.levels.ERROR, { title = 'Fyler.nvim' })
    return
  end

  -- Prevent user from re-setup.
  if did_setup then
    vim.notify('Fyler.nvim can be setup once', vim.log.levels.WARN, { title = 'Fyler.nvim' })
    return
  end

  _G.Fyler = Fyler

  Fyler.import('fyler.config').setup(user_config)
  Fyler.import('fyler.extensions').setup(Fyler.import('fyler.config').DATA.extensions)

  H.setup_autocmds()
  H.setup_highlights()

  -- Public APIs --------------------
  local finder = Fyler.import('fyler.finder')

  Fyler.close = function()
    local inst = finder.instance_get_or_nil()
    if inst then inst:close() end
  end

  Fyler.getcwd = function()
    local inst = finder.instance_get_or_nil()
    if inst then return inst.state.pseudo_root_path end
  end

  ---@param opts fyler.FinderOpts|nil
  Fyler.open = function(opts) finder.instance_get(nil, opts):open() end

  ---@param opts fyler.FinderOpts|nil
  Fyler.toggle = function(opts) finder.instance_get(nil, opts):toggle() end

  did_setup = true
end

return Fyler
