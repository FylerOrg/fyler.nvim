local helper = require('tests.helper')
local n = helper.new_child_neovim()
local T = helper.new_set({ hooks = { pre_case = n.setup, post_once = n.stop } })

local eq = helper.expect.equality

local is_finder_active = function()
  return n.lua_get([[(function()
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == 'fyler_finder' then return true end
    end
    return false
  end)()]])
end

local win_count = function() return n.lua_get('#vim.api.nvim_list_wins()') end

local finder_win = function()
  return n.lua_get([[(function()
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == 'fyler_finder' then return win end
    end
    return -1
  end)()]])
end

local buf_name_in_win = function(win)
  return n.lua_get('vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(...))', { win })
end

local winfixbuf_in_win = function(win)
  return n.lua_get('vim.api.nvim_get_option_value("winfixbuf", { win = ... })', { win })
end

local messages_contain_e1513 = function() return n.lua_get([[vim.fn.execute('messages')]]):find('E1513') ~= nil end

-- Opens `a_file` in a new window (`b_file` shown) and returns trigger/other win ids.
local setup_two_windows = function(tmpdir)
  local a_file = helper.joinpath(tmpdir, 'a-file')
  local b_file = helper.joinpath(tmpdir, 'b-file')
  n.fwd_lua('vim.cmd.edit')(a_file)
  n.fwd_lua('vim.cmd.vsplit')(b_file)
  local trigger_win = n.lua_get('vim.api.nvim_get_current_win()')
  local wins = n.lua_get('vim.api.nvim_list_wins()')
  local other_win = wins[1] == trigger_win and wins[2] or wins[1]
  return a_file, b_file, trigger_win, other_win
end

T['Default explorer'] = helper.new_set()

T['Default explorer']['is opened on directory edit'] = function()
  local tmpdir = helper.get_tmpdir('data', { 'a-file' })
  n.fwd_lua('require("fyler").setup')({})
  n.cmd('edit ' .. tmpdir)
  vim.uv.sleep(100)
  eq(is_finder_active(), true)
end

T['Default explorer']['is opened only for the current buffer'] = function()
  local tmpdir = helper.get_tmpdir('data', { 'a-file' })
  n.fwd_lua('require("fyler").setup')({})
  n.lua(('vim.cmd("edit %s"); vim.cmd("enew")'):format(tmpdir))
  vim.uv.sleep(100)
  eq(is_finder_active(), false)
  n.cmd('bprev')
  -- NOTE: On 0.13+ the builtin `dir` browser reclaims the buffer
  -- synchronously (filetype=directory) and fyler's FileType takeover runs
  -- on the next schedule tick; poll for it instead of a fixed sleep
  -- (parent-side sleep does not pump the child's event loop).
  local waited = 0
  while not is_finder_active() and waited < 2000 do
    vim.uv.sleep(20)
    waited = waited + 20
  end
  eq(is_finder_active(), true)
end

-- Regression for issue-372: hijacking a directory must not close (or move
-- focus away from) the window the directory was edited in.
T['Default explorer']['hijack keeps the triggering window'] = function()
  local tmpdir = helper.get_tmpdir('data', { 'a-file', 'b-file' })
  n.fwd_lua('require("fyler").setup')({})
  local a_file, b_file, trigger_win, other_win = setup_two_windows(tmpdir)

  n.fwd_lua('vim.cmd.edit')(tmpdir)
  vim.uv.sleep(100)

  eq(win_count(), 2)
  eq(finder_win(), trigger_win)
  eq(buf_name_in_win(other_win), a_file)
  eq(messages_contain_e1513(), false)

  n.type_keys('q')
  vim.uv.sleep(100)
  eq(win_count(), 2)
  eq(buf_name_in_win(trigger_win), b_file)
end

T['Default explorer']['hijack does not steal a winfixbuf window'] = function()
  local tmpdir = helper.get_tmpdir('data', { 'a-file', 'b-file' })
  n.fwd_lua('require("fyler").setup')({})
  local a_file, _, trigger_win, other_win = setup_two_windows(tmpdir)

  n.lua('vim.api.nvim_set_current_win(...)', { other_win })
  n.cmd('setlocal winfixbuf')
  n.lua('vim.api.nvim_set_current_win(...)', { trigger_win })

  n.fwd_lua('vim.cmd.edit')(tmpdir)
  vim.uv.sleep(100)

  eq(win_count(), 2)
  eq(finder_win(), trigger_win)
  eq(buf_name_in_win(other_win), a_file)
  eq(winfixbuf_in_win(other_win), true)
  eq(messages_contain_e1513(), false)
end

T['Default explorer']['floating hijack preserves origin window and can select a file'] = function()
  local tmpdir = helper.get_tmpdir('data', { 'a-file', 'b-file' })
  n.fwd_lua('require("fyler").setup')({ kind = 'floating' })
  local a_file, b_file, trigger_win, other_win = setup_two_windows(tmpdir)

  n.lua('vim.api.nvim_set_current_win(...)', { other_win })
  n.cmd('setlocal winfixbuf')
  n.lua('vim.api.nvim_set_current_win(...)', { trigger_win })

  n.fwd_lua('vim.cmd.edit')(tmpdir)
  vim.uv.sleep(100)

  eq(win_count(), 3)
  eq(buf_name_in_win(trigger_win), b_file)
  eq(buf_name_in_win(other_win), a_file)
  eq(finder_win() ~= trigger_win and finder_win() ~= other_win, true)

  n.lua([[
    (function()
      local win = require('fyler.finder').instance_get_or_nil().win_id
      local buf = vim.api.nvim_win_get_buf(win)
      vim.api.nvim_set_current_win(win)
      for i, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
        if line:find('a-file', 1, true) then vim.api.nvim_win_set_cursor(win, { i, 0 }); break end
      end
    end)()
  ]])
  n.type_keys('<CR>')
  vim.uv.sleep(100)

  eq(is_finder_active(), false)
  eq(win_count(), 2)
  eq(buf_name_in_win(trigger_win), a_file)
  eq(buf_name_in_win(other_win), a_file)
  eq(winfixbuf_in_win(other_win), true)
  eq(messages_contain_e1513(), false)
end

T['Default explorer']['is not opened during diff-mode'] = function()
  local tmpdir = helper.get_tmpdir('data', { 'a-file' })
  n.fwd_lua('require("fyler").setup')({})
  n.wo.diff = true
  n.cmd('edit ' .. tmpdir)
  eq(is_finder_active(), false)
end

return T
