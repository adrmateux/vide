vim9script

# ============================================================================
# Vide - AI Assistants Module
# ============================================================================
# AI assistant functionality for Vide (Vim Integrated Development Environment)
# Provides per-buffer AI control for Copilot and Llama.vim

var llama_pid_file = expand('~/.vim/.llama-server-pids')

# ============================================================================
# AI Selection and Loading
# ============================================================================
def g:Select_and_load_AI()
  if !exists('g:vide_buffer_ai_type')
    g:vide_buffer_ai_type = {}
  endif
  if !exists('g:vide_buffer_ai_state')
    g:vide_buffer_ai_state = {}
  endif

  g:ide_ai = confirm('Select Default AI:', "&no AI\n&copilot\n&llama.vim", 1)

  if g:ide_ai == 1
    echo 'No default AI'
  elseif g:ide_ai == 2
    echo 'Loading Copilot AI as default...'
    Load_AI_plugins('copilot')
  elseif g:ide_ai == 3
    echo 'Loading Llama.vim as default...'
    Load_AI_plugins('llama')
  else
    echo 'ERROR: Undefined AI selected.'
    return
  endif

  if g:ide_ai == 2
    # Keep llama-server stopped until Llama.vim is selected for a buffer.
  elseif g:ide_ai == 3
    Load_AI_plugins('copilot')
  endif

  Setup_unified_AI_control()
enddef

# ============================================================================
# AI Assistants - Plugin Loading
# ============================================================================
def Load_AI_plugins(ai_type: string)
  if ai_type == 'copilot'
    Load_Copilot_plugin()
  elseif ai_type == 'llama'
    Load_Llama_plugin()
  endif
enddef

# GitHub Copilot AI Assistant
def Load_Copilot_plugin()
  if exists('g:copilot_loaded')
    return
  endif

  packadd copilot.vim
  imap <C-i>n <Plug>(copilot-next)
  imap <C-i>p <Plug>(copilot-previous)
  imap <C-i>d <Plug>(copilot-dismiss)
  imap <C-i>s <Plug>(copilot-suggest)
  imap <C-i>w <Plug>(copilot-accept-word)

  g:copilot_loaded = 1
enddef

# Llama.vim AI Assistant
def g:LlamaRestart()
  if !g:KillLlamaServers()
    return
  endif
  Start_llama_server()
enddef

def LlamaServerStartTime(pid: string): string
  var stat_file = '/proc/' .. pid .. '/stat'
  if !filereadable(stat_file)
    return ''
  endif

  var stat_fields = split(substitute(join(readfile(stat_file), ' '), '^.*) ', '', ''), ' ')
  return len(stat_fields) > 19 ? stat_fields[19] : ''
enddef

def IsTrackedLlamaServer(pid: string, start_time: string, port: string): bool
  if pid !~# '^[1-9][0-9]*$' || start_time !~# '^[1-9][0-9]*$'
        || index(['8012', '8013', '8014'], port) < 0
    return false
  endif

  var comm_file = '/proc/' .. pid .. '/comm'
  if !filereadable(comm_file) || get(readfile(comm_file), 0, '') !=# 'llama-server'
    return false
  endif

  var cmdline_file = '/proc/' .. pid .. '/cmdline'
  var cmdline = system('tr "\\000" " " < ' .. shellescape(cmdline_file))
  if cmdline !~# '\(^\|\s\)--port\s\+' .. port .. '\(\s\|$\)'
    return false
  endif

  return LlamaServerStartTime(pid) ==# start_time
enddef

def StartTrackedLlamaServer(session: string, port: string, args: string): number
  echomsg 'Executing: llama-server ' .. args
  var pid_file = tempname()
  var server_cmd = 'printf "%s\n" "$$" > ' .. shellescape(pid_file)
        .. '; exec llama-server ' .. args
  var cmd = 'screen -dmS ' .. shellescape(session) .. ' sh -c ' .. shellescape(server_cmd)
  var output = system(cmd)
  if v:shell_error != 0
    delete(pid_file)
    echohl ErrorMsg
    echomsg 'Failed to launch llama-server: ' .. output
    echohl None
    return 0
  endif

  var pid = ''
  var start_time = ''
  for attempt in range(1, 20)
    if filereadable(pid_file)
      pid = trim(get(readfile(pid_file), 0, ''))
      var candidate_start_time = LlamaServerStartTime(pid)
      if IsTrackedLlamaServer(pid, candidate_start_time, port)
        start_time = candidate_start_time
        break
      endif
    endif
    sleep 100m
  endfor
  delete(pid_file)

  if !IsTrackedLlamaServer(pid, start_time, port)
    echohl ErrorMsg
    echomsg 'Could not verify the launched llama-server PID on port ' .. port
    echohl None
    return 0
  endif

  if writefile([pid .. "\t" .. start_time .. "\t" .. port], llama_pid_file, 'a') != 0
    var kill_output = system('kill -TERM ' .. pid)
    echohl ErrorMsg
    echomsg 'Could not persist llama-server PID ' .. pid .. ' to ' .. llama_pid_file
    if v:shell_error != 0
      echomsg 'Could not stop the untracked llama-server PID ' .. pid .. ': ' .. kill_output
    endif
    echohl None
    return 0
  endif
  return 1
enddef

def g:KillLlamaServers(): number
  if !filereadable(llama_pid_file)
    if getftype(llama_pid_file) ==# ''
      return 1
    endif
    echohl ErrorMsg
    echomsg 'Cannot read llama-server PID file: ' .. llama_pid_file
    echohl None
    return 0
  endif

  var remaining = []
  var ok = 1
  for entry in readfile(llama_pid_file)
    var fields = split(entry, "\t", 1)
    if (len(fields) != 3
          || fields[0] !~# '^[1-9][0-9]*$'
          || fields[1] !~# '^[1-9][0-9]*$'
          || index(['8012', '8013', '8014'], fields[2]) < 0)
      continue
    endif

    var pid = fields[0]
    var start_time = fields[1]
    if !IsTrackedLlamaServer(pid, start_time, fields[2])
      continue
    endif

    var kill_output = system('kill -KILL ' .. pid)
    if v:shell_error != 0
      if IsTrackedLlamaServer(pid, start_time, fields[2])
        ok = 0
        add(remaining, entry)
        echohl ErrorMsg
        echomsg 'Failed to terminate tracked llama-server PID ' .. pid .. ': ' .. kill_output
        echohl None
      endif
      continue
    endif

    var stopped = 0
    for attempt in range(1, 20)
      sleep 100m
      if !IsTrackedLlamaServer(pid, start_time, fields[2])
        stopped = 1
        break
      endif
    endfor
    if !stopped
      ok = 0
      add(remaining, entry)
      echohl ErrorMsg
      echomsg 'Tracked llama-server PID ' .. pid .. ' did not stop'
      echohl None
    endif
  endfor

  if writefile(remaining, llama_pid_file) != 0
    echohl ErrorMsg
    echomsg 'Could not update llama-server PID file: ' .. llama_pid_file
    echohl None
    return 0
  endif
  return ok
enddef

def Load_Llama_plugin()
  if exists('g:llama_loaded')
    return
  endif

  Start_llama_server()
  packadd llama.vim
  source ~/.vim/vide-llama-config.vim
  g:llama_loaded = 1
enddef

def Setup_unified_AI_control()
  augroup vide_ai_control
    autocmd!
    autocmd BufEnter * AI_Buffer_Control()
  augroup END

  command! -nargs=0 AIEnable AI_Enable()
  command! -nargs=0 AIDisable AI_Disable()
  command! -nargs=0 AIChange AI_Change()

  inoremap <C-a>e <C-o>:AIEnable<CR>
  inoremap <C-a>d <C-o>:AIDisable<CR>
enddef

# ============================================================================
# AI Helper Functions
# ============================================================================
def Start_llama_server()
  var check = system('pgrep -a llama-server | grep 8012')
  if empty(check)
    var model_choice = confirm('Select Llama model:',
          "&Qwen2.5-Coder-0.5B\nQ&wen2.5-Coder-3B (default)\n&Custom command",
          1)
    if model_choice == 0
      echomsg 'llama-server startup cancelled.'
      return
    endif

    var llama_args = ''
    if model_choice == 1
      llama_args = '--port 8012 -c 2048 --hf-repo ggml-org/Qwen2.5-Coder-0.5B-Q8_0-GGUF --hf-file qwen2.5-coder-0.5b-q8_0.gguf'
    elseif model_choice == 2
      llama_args = '--port 8012 -c 2048 --fim-qwen-3b-default'
    elseif model_choice == 3
      llama_args = input('Enter llama-server command: llama-server ',
            '--port 8012 -c 8192 --fim-qwen-1.5b-default')
      if empty(llama_args)
        echomsg 'llama-server startup cancelled.'
        return
      endif
    endif

    echomsg 'Starting llama-server.'
    StartTrackedLlamaServer('llamaServer', '8012', llama_args)
  endif

  check = system('pgrep -a llama-server | grep 8013')
  if empty(check)
    echomsg 'Starting Embeddings llama-server.'
    var embeddings_args = '-hf Snowflake/snowflake-arctic-embed-m-v1.5:Q8_0 --embeddings --host 127.0.0.1 --port 8013 -c 2048 -ngl auto'
    StartTrackedLlamaServer('llamaServerEmbeddings', '8013', embeddings_args)
  endif

  check = system('pgrep -a llama-server | grep 8014')
  if empty(check)
    echomsg 'Starting Instruct llama-server.'
    var instruct_args = '-hf Qwen/Qwen2.5-Coder-7B-Instruct-GGUF:Q5_K_M --host 127.0.0.1 --port 8014 -c 8192 -ngl auto --cont-batching'
    StartTrackedLlamaServer('llamaServerInstruct', '8014', instruct_args)
  endif
enddef

def Get_buffer_AI_type(bufnr: number): number
  if !exists('g:vide_buffer_ai_type')
    g:vide_buffer_ai_type = {}
  endif

  var buffer_key = string(bufnr)
  if has_key(g:vide_buffer_ai_type, buffer_key)
    return g:vide_buffer_ai_type[buffer_key]
  else
    if exists('g:ide_ai')
      g:vide_buffer_ai_type[buffer_key] = g:ide_ai
      return g:ide_ai
    else
      g:vide_buffer_ai_type[buffer_key] = 1
      return 1
    endif
  endif
enddef

def Get_buffer_AI_state(bufnr: number): number
  if !exists('g:vide_buffer_ai_state')
    g:vide_buffer_ai_state = {}
  endif

  return get(g:vide_buffer_ai_state, string(bufnr), 0)
enddef

def Set_buffer_AI_type(bufnr: number, ai_type: number)
  if !exists('g:vide_buffer_ai_type')
    g:vide_buffer_ai_type = {}
  endif
  g:vide_buffer_ai_type[string(bufnr)] = ai_type
enddef

def Set_buffer_AI_state(bufnr: number, state: number)
  if !exists('g:vide_buffer_ai_state')
    g:vide_buffer_ai_state = {}
  endif
  g:vide_buffer_ai_state[string(bufnr)] = state
enddef

# ============================================================================
# Unified AI Buffer Control
# ============================================================================
def AI_Buffer_Control()
  var bufnr = bufnr('%')
  var ai_type = Get_buffer_AI_type(bufnr)
  var ai_state = Get_buffer_AI_state(bufnr)

  if ai_type == 2 && ai_state == 1
    silent! execute 'Copilot enable'
  else
    silent! execute 'Copilot disable'
  endif

  if ai_type == 3 && ai_state == 1
    silent! execute 'LlamaEnable'
  else
    silent! execute 'LlamaDisable'
  endif
enddef

def AI_Enable()
  var bufnr = bufnr('%')
  var ai_type = Get_buffer_AI_type(bufnr)

  if ai_type == 1
    echo 'No AI selected for this buffer. Use :AIChange to select one.'
    return
  endif

  Set_buffer_AI_state(bufnr, 1)
  AI_Buffer_Control()

  if ai_type == 2
    echo 'Copilot enabled in buffer ' .. bufnr
  elseif ai_type == 3
    echo 'Llama.vim enabled in buffer ' .. bufnr
  endif
enddef

def AI_Disable()
  var bufnr = bufnr('%')
  var ai_type = Get_buffer_AI_type(bufnr)

  Set_buffer_AI_state(bufnr, 0)
  AI_Buffer_Control()

  if ai_type == 1
    echo 'No AI to disable'
  elseif ai_type == 2
    echo 'Copilot disabled in buffer ' .. bufnr
  elseif ai_type == 3
    echo 'Llama.vim disabled in buffer ' .. bufnr
  endif
enddef

def AI_Change()
  var bufnr = bufnr('%')
  var current_ai = Get_buffer_AI_type(bufnr)
  var choice = confirm('Select AI for this buffer:', "&no AI\n&copilot\n&llama.vim", current_ai)

  if choice == 0
    echo 'AI change cancelled.'
    return
  endif

  if choice == current_ai
    echo 'Already using this AI in this buffer.'
    return
  endif

  if choice == 2
    Load_AI_plugins('copilot')
  elseif choice == 3
    Load_AI_plugins('llama')
  endif

  Set_buffer_AI_type(bufnr, choice)

  if choice != 1
    var enable = confirm('Enable AI in this buffer?', "&Yes\n&No", 1)
    if enable == 1
      Set_buffer_AI_state(bufnr, 1)
    else
      Set_buffer_AI_state(bufnr, 0)
    endif
  else
    Set_buffer_AI_state(bufnr, 0)
  endif

  AI_Buffer_Control()

  if choice == 1
    echo 'No AI selected for buffer ' .. bufnr
  elseif choice == 2
    echo 'Switched to Copilot in buffer ' .. bufnr .. ' ('
          .. (Get_buffer_AI_state(bufnr) ? 'enabled' : 'disabled') .. ')'
  elseif choice == 3
    echo 'Switched to Llama.vim in buffer ' .. bufnr .. ' ('
          .. (Get_buffer_AI_state(bufnr) ? 'enabled' : 'disabled') .. ')'
  endif
enddef

# ============================================================================
# Status Line AI Display
# ============================================================================
def g:StatusAI(): string
  if !exists('g:vide_buffer_ai_type')
    return '[ai:?]'
  endif

  var bufnr = bufnr('%')
  var ai_type = Get_buffer_AI_type(bufnr)
  var ai_state = Get_buffer_AI_state(bufnr)

  if ai_type == 1
    return '[ai:none]'
  elseif ai_type == 2
    return '[ai:copilot:' .. ai_state .. ']'
  elseif ai_type == 3
    return '[ai:llama:' .. ai_state .. ']'
  else
    return '[ai:?]'
  endif
enddef
