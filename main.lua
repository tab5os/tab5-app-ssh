-- SSH: a terminal for remote hosts. The terminal is tab5os's ui.terminal
-- (xterm-compatible, truecolor, kitty keyboard and graphics protocols,
-- Ghostty's font and palette); the connection is tb.ssh (chacha20-poly1305;
-- Ed25519, ECDSA and RSA host keys and user keys). Any host the device can
-- reach works: LAN, internet (IPv4 or IPv6), and, when Tailscale is on,
-- tailnet names and 100.x / fd7a: addresses. Nothing here depends on Tailscale.
--
-- Data (data:/): hosts.tsv (saved hosts), id_ed25519 (this device's key,
-- whatever its type: made here as Ed25519 or ECDSA on first use or "New key",
-- or imported from the SD card, RSA too; optionally passphrase-protected; the
-- file keeps its old name so existing installs keep their key), known_hosts
-- (OpenSSH format). A key's passphrase is never written anywhere: it's asked
-- for on the first login and kept in memory until the app quits.

local ui = require "tb.ui"
local have_ssh, ssh = pcall(require, "tb.ssh")
if not have_ssh then                -- firmware built without SSH (CONFIG_TB_SSH=n)
  ui.window{ title = "SSH", ui.text{ "This firmware has no SSH support.", grow = 1 } }
  return
end
local fs = require "tb.fs"
local timer = require "tb.timer"
local sys = require "tb.sys"
local kv = require "tb.kv"

local HOSTS, KEY, KNOWN = "data:/hosts.tsv", "data:/id_ed25519", "data:/known_hosts"
local FONT = "app:/fonts/term_20_"

-- ---- saved hosts --------------------------------------------------------------------------------

local hosts = {}            -- { name, host, port, user, auth = "key"|"password" }

local function load_hosts()
  hosts = {}
  for line in (fs.read(HOSTS) or ""):gmatch("[^\n]+") do
    local name, host, port, user, auth = line:match("^([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t?([^\t]*)")
    if host and host ~= "" then
      hosts[#hosts + 1] = { name = name, host = host, port = tonumber(port) or 22, user = user,
                            auth = auth ~= "" and auth or "key" }
    end
  end
end

local function save_hosts()
  local out = {}
  for _, h in ipairs(hosts) do
    out[#out + 1] = table.concat({ h.name, h.host, tostring(h.port), h.user, h.auth }, "\t")
  end
  fs.write(HOSTS, table.concat(out, "\n") .. "\n")
end

local function label(h)
  local where = h.user .. "@" .. h.host .. (h.port ~= 22 and (":" .. h.port) or "")
  return (h.name ~= "" and h.name ~= h.host) and (h.name .. "  —  " .. where) or where
end

-- ---- this device's key --------------------------------------------------------------------------

local function device_key()
  local pem = fs.read(KEY)
  if pem then return pem end
  local info = sys.app and sys.app() or {}
  pem = ssh.keygen("tab5@" .. (info.name or "ssh"):lower():gsub("%s", ""))
  fs.write(KEY, pem)
  return pem
end

local function public_line() return (ssh.public_key(device_key())) end
local function key_encrypted() return select(2, ssh.public_key(device_key())) == true end
local key_pass          -- the key's passphrase, once the user typed it (memory only)

-- ---- window --------------------------------------------------------------------------------------

local win, term
local session, channel, current

local function set_status(s)
  if s and s ~= "" then print(s) end
  local w = win:find("status")
  if w then w:set_text(s or "") end
end

local shown = "home"
local function show(view)
  shown = view
  for _, id in ipairs({ "home", "edit", "keyview", "prompt", "session" }) do
    local w = win:find(id)
    if w then w:hide(id ~= view) end
  end
  if view == "session" then term:focus()
  elseif view == "home" then win:find("list"):focus() end
end

-- A one-line answer from the user (waits). secret: dots instead of text.
local answer, prompting
local function ask(title, prompt, secret)
  win:find("prompt_title"):set_text(title)
  local f = secret and win:find("prompt_secret") or win:find("prompt_text")
  win:find("prompt_secret"):hide(not secret)
  win:find("prompt_text"):hide(secret)
  f:set_placeholder(prompt)
  f:set_text("")
  local back = (session and term) and "session" or "home"
  show("prompt")
  f:focus()
  answer = false
  prompting = true
  while answer == false do timer.sleep(50) end
  prompting = false
  local a = answer
  answer = false
  show(back)
  return a
end

local function disconnect(msg)
  if channel then pcall(function() term:detach() end) end
  if session then session:close() end
  session, channel, current = nil, nil, nil
  win:set_text("SSH")
  show("home")
  if msg then set_status(msg) end
end

-- ---- connecting -----------------------------------------------------------------------------------

local function verify_host(s)
  local state = ssh.check_host(s, KNOWN)
  if state == "known" then return true end
  local body
  if state == "new" then
    body = ("First connection to %s.\n\n%s key fingerprint:\n%s\n\nTrust this host?"):format(s.host, s.key_type, s.fingerprint)
  else
    body = ("WARNING: the host key of %s has CHANGED.\n\nThis could be a man-in-the-middle attack, or the server was reinstalled.\n\nNew %s fingerprint:\n%s\n\nReplace the stored key?")
      :format(s.host, s.key_type, s.fingerprint)
  end
  local choice = ui.dialog(state == "new" and "Unknown host" or "Host key changed", body,
                           state == "new" and { "Cancel", "Trust" } or { "Cancel", "Replace" })
  if choice ~= 2 then return false end
  ssh.trust_host(s, KNOWN)
  return true
end

local function authenticate(s, h)
  local ok, methods = s:auth_none(h.user)
  if ok then return true end
  if ok == nil then return nil, methods end
  local function has(m) return (methods or ""):find(m, 1, true) end
  if h.auth == "key" and has("publickey") then
    local code
    for attempt = 1, 4 do
      ok, methods, code = s:auth_key(h.user, device_key(), key_pass)
      if code ~= "need_passphrase" and code ~= "bad_passphrase" then break end
      key_pass = nil
      if attempt == 4 then return nil, "Wrong passphrase" end
      set_status(code == "bad_passphrase" and "Wrong passphrase" or "")
      local p = ask(code == "bad_passphrase" and "Wrong passphrase, try again" or "This device's key is protected",
                    "Key passphrase", true)
      if not p then return nil, "cancelled" end
      key_pass = p
      set_status("Unlocking the key…")
    end
    if ok then return true end
    if ok == nil then return nil, methods end
  end
  for _ = 1, 3 do
    if has("password") then
      local pw = ask("Password for " .. h.user .. "@" .. h.host, "Password", true)
      if not pw then return nil, "cancelled" end
      ok, methods = s:auth_password(h.user, pw)
    elseif has("keyboard-interactive") then
      ok, methods = s:auth_kbdint(h.user, function(name, instr, prompts)
        local answers = {}
        for i, p in ipairs(prompts) do
          local a = ask(name ~= "" and name or (h.user .. "@" .. h.host), (instr ~= "" and instr .. " " or "") .. p.text, not p.echo)
          if not a then return nil end
          answers[i] = a
        end
        return answers
      end)
    else
      break
    end
    if ok then return true end
    if ok == nil then return nil, methods end
    set_status("Authentication failed")
  end
  if h.auth == "key" and has("publickey") then
    return nil, "The server didn't accept this device's key. Add it to ~/.ssh/authorized_keys (Key button)."
  end
  return nil, "Authentication failed (server offers: " .. (methods or "?") .. ")"
end

local function connect(h)
  if session then return end
  current = h
  set_status("Connecting to " .. h.host .. "…")
  local s, err = ssh.connect(h.host, h.port, { timeout_ms = 12000, known_hosts = KNOWN })
  if not s then set_status("Can't connect: " .. tostring(err)); return end
  session = s
  if not verify_host(s) then disconnect("Host key not trusted"); return end
  set_status("Logging in as " .. h.user .. "…")
  local ok, err2 = authenticate(s, h)
  if not ok then disconnect(err2); return end
  term:reset()
  show("session")
  -- Open the shell at the terminal's size; resizes follow through the stream.
  local cols, rows = term:size()
  if (cols or 0) == 0 then timer.sleep(100); cols, rows = term:size() end
  local ch, err3 = s:shell{ term = "xterm-256color", cols = cols > 0 and cols or 100, rows = rows > 0 and rows or 28,
                            env = { COLORTERM = "truecolor", LANG = "en_US.UTF-8", TERM_PROGRAM = "tab5term" } }
  if not ch then disconnect("No shell: " .. tostring(err3)); return end
  channel = ch
  ch:on_close(function(status)
    if channel ~= ch then return end
    disconnect(("%s: session ended%s"):format(h.host, status and status >= 0 and (" (exit " .. status .. ")") or ""))
  end)
  term:attach(ch:stream())
  win:set_text(label(h))
end

-- ---- host editor ------------------------------------------------------------------------------------

local editing          -- index being edited, or 0 for new

local function edit(i)
  editing = i
  local h = hosts[i] or { name = "", host = "", port = 22, user = "", auth = "key" }
  win:find("e_name"):set_text(h.name)
  win:find("e_host"):set_text(h.host)
  win:find("e_port"):set_text(tostring(h.port))
  win:find("e_user"):set_text(h.user)
  win:find("e_key"):set_value(h.auth == "key")
  show("edit")
  win:find("e_host"):focus()
end

local function refresh_list()
  local items = {}
  for i, h in ipairs(hosts) do items[i] = label(h) end
  win:find("list"):set_items(items)
end

local function save_edit()
  local host = win:find("e_host"):text():gsub("^%s+", ""):gsub("%s+$", "")
  local user = win:find("e_user"):text():gsub("%s", "")
  -- "user@host:port" in the host field fills the rest.
  local u, rest = host:match("^([^@]+)@(.+)$")
  if u then user, host = u, rest end
  local hp, port = host:match("^(.-):(%d+)$")
  if hp then host = hp else port = win:find("e_port"):text() end
  if host == "" or user == "" then ui.toast("Host and user are required"); return end
  local h = { name = win:find("e_name"):text(), host = host, port = tonumber(port) or 22, user = user,
              auth = win:find("e_key"):value() and "key" or "password" }
  if editing and hosts[editing] then hosts[editing] = h else hosts[#hosts + 1] = h end
  save_hosts()
  refresh_list()
  show("home")
end

-- ---- key view --------------------------------------------------------------------------------------

local KEY_NAMES = { ["ssh-ed25519"] = "Ed25519", ["ssh-rsa"] = "RSA", ["ecdsa-sha2-nistp256"] = "ECDSA P-256",
                    ["ecdsa-sha2-nistp384"] = "ECDSA P-384", ["ecdsa-sha2-nistp521"] = "ECDSA P-521" }

local function show_key()
  local line, enc, ktype = ssh.public_key(device_key())
  line = line or ""
  win:find("pubkey"):set_text(line .. "\n")
  win:find("fp"):set_text((KEY_NAMES[ktype] or ktype or "?") .. "   " .. (ssh.fingerprint(line) or "")
                          .. (enc and "   (passphrase-protected)" or ""))
  show("keyview")
end

-- The files ssh-keygen makes, in the SD card's home/ssh folder.
local IMPORT = { "id_ed25519", "id_ecdsa", "id_rsa", "id_key" }

local function import_key()
  -- A key copied to the SD card as home/ssh/id_ed25519, id_ecdsa, id_rsa or
  -- id_key (OpenSSH format, with or without a passphrase, or unencrypted PEM).
  if not sys.permission("storage:ssh") then return end
  local found = {}
  for _, n in ipairs(IMPORT) do if fs.exists("home:/ssh/" .. n) then found[#found + 1] = n end end
  if #found == 0 then ui.toast("Put the key at /home/ssh/id_ed25519 (or id_ecdsa, id_rsa) on the SD card"); return end
  local name = found[1]
  if #found > 1 then
    local buttons = { "Cancel" }
    for i, n in ipairs(found) do buttons[i + 1] = n end
    local c = ui.dialog("Import which key?", "There are several keys in /home/ssh.", buttons)
    if not c or c < 2 then return end
    name = found[c - 1]
  end
  local pem = fs.read("home:/ssh/" .. name)
  if not pem then ui.toast("Can't read " .. name); return end
  local pub, enc = ssh.public_key(pem)
  if not pub then ui.dialog("Can't use that key", enc); return end
  if ui.confirm("Replace this device's key?", "New key" .. (enc and " (passphrase-protected)" or "") .. ":\n" .. pub) then
    fs.write(KEY, pem)
    key_pass = nil
    show_key()
  end
end

-- Add, change or remove the key's passphrase (empty: none).
local function change_passphrase()
  local pem, old = device_key(), nil
  if key_encrypted() then
    old = key_pass or ask("Change passphrase", "Current passphrase", true)
    if not old then show("keyview"); return end
  end
  local new = ask("Change passphrase", "New passphrase (empty: no passphrase)", true)
  if not new then show("keyview"); return end
  if new ~= "" and ask("Change passphrase", "The new passphrase again", true) ~= new then
    ui.toast("The passphrases differ")
    show("keyview")
    return
  end
  set_status("Re-encrypting the key…")
  local out, err = ssh.set_passphrase(pem, old, new)
  if not out then ui.dialog("Can't change the passphrase", err); show("keyview"); return end
  fs.write(KEY, out)
  key_pass = new ~= "" and new or nil
  ui.toast(new ~= "" and "The key is passphrase-protected" or "The key has no passphrase")
  show_key()
end

local function new_key()
  local c = ui.dialog("New key", "Make a new key? Hosts that trust the current one will need the new public key.",
                      { "Cancel", "Ed25519", "ECDSA P-256" })
  if c ~= 2 and c ~= 3 then return end
  local info = sys.app and sys.app() or {}
  local comment = "tab5@" .. (info.name or "ssh"):lower():gsub("%s", "")
  local pem = c == 2 and ssh.keygen(comment) or ssh.keygen{ type = "ecdsa", bits = 256, comment = comment }
  fs.write(KEY, pem)
  key_pass = nil
  show_key()
end

-- ---- build the window -------------------------------------------------------------------------------

local function key_button(label_, key, mods)
  return ui.button{ label_, hint = "", on_press = function() term:key(key, mods); term:focus() end }
end

-- Edge to edge: the session's terminal fills the window; the other views
-- carry their own inset.
win = ui.window{ title = "SSH", pad = 0, gap = 0,
  ui.column{ id = "home", grow = 1, pad = 12, gap = 10,
    ui.list{ id = "list", grow = 1, empty = "No hosts yet: press New",
             on_activate = function(_, i) connect(hosts[i]) end },
    ui.row{
      ui.button{ ui.icon.plug .. "  Connect", on_press = function()
        local i = win:find("list"):selected()
        if i and hosts[i] then connect(hosts[i]) end
      end },
      ui.button{ ui.icon.plus .. "  New", key = "n", on_press = function() edit(0) end },
      ui.button{ ui.icon.edit, key = "e", on_press = function()
        local i = win:find("list"):selected()
        if i then edit(i) end
      end },
      ui.button{ ui.icon.trash, on_press = function()
        local i = win:find("list"):selected()
        if i and ui.confirm("Delete host", "Forget " .. label(hosts[i]) .. "?") then
          table.remove(hosts, i)
          save_hosts()
          refresh_list()
        end
      end },
      ui.button{ ui.icon.key .. "  Key", key = "k", on_press = show_key },
    },
    ui.text{ id = "status", "", style = "dim" },
  },
  ui.column{ id = "edit", grow = 1, hidden = true, pad = 12, gap = 10,
    ui.text{ "Host", style = "title" },
    ui.divider{},
    ui.field{ id = "e_name", placeholder = "Name (optional)" },
    ui.field{ id = "e_host", placeholder = "Host or IP (user@host:port works too)", on_submit = save_edit },
    ui.row{ ui.field{ id = "e_user", grow = 1, placeholder = "User", on_submit = save_edit },
            ui.field{ id = "e_port", width = 12, placeholder = "Port", text = "22", on_submit = save_edit } },
    ui.toggle{ id = "e_key", "Log in with this device's key (else a password)", value = true },
    ui.divider{},
    ui.row{ ui.button{ ui.icon.save .. "  Save", on_press = save_edit }, ui.button{ ui.icon.close, on_press = function() show("home") end } },
  },
  ui.column{ id = "keyview", grow = 1, hidden = true, pad = 12, gap = 10,
    ui.text{ "This device's public key", style = "title" },
    ui.divider{},
    ui.text{ "~/.ssh/authorized_keys · import from sd:/home/ssh", style = "dim", wrap = true },
    ui.code{ id = "pubkey", readonly = true, numbers = false, grow = 1 },
    ui.text{ id = "fp", "", style = "dim" },
    ui.row{ ui.button{ ui.icon.left, on_press = function() show("home") end },
            ui.button{ ui.icon.download .. "  Import SD", on_press = import_key },
            ui.button{ ui.icon.lock .. "  Passphrase", on_press = change_passphrase },
            ui.button{ ui.icon.key .. "  New key", on_press = new_key } },
  },
  ui.column{ id = "prompt", grow = 1, hidden = true, pad = 12, gap = 10,
    ui.text{ id = "prompt_title", "", style = "title" },
    ui.field{ id = "prompt_secret", password = true, on_submit = function(_, t) answer = t end },
    ui.field{ id = "prompt_text", hidden = true, on_submit = function(_, t) answer = t end },
    ui.row{ ui.button{ ui.icon.ok .. "  OK", on_press = function()
              local f = win:find("prompt_secret")
              answer = (f:text() ~= "" and f or win:find("prompt_text")):text()
            end },
            ui.button{ ui.icon.close, on_press = function() answer = nil end } },
  },
  ui.column{ id = "session", grow = 1, hidden = true, pad = 0, gap = 0,
    ui.terminal{ id = "term", grow = 1,
      font = FONT .. "regular.bin", font_bold = FONT .. "bold.bin",
      font_italic = FONT .. "italic.bin", font_bold_italic = FONT .. "bold_italic.bin",
      font_fallback = { "app:/fonts/cjk_20_1.bin", "app:/fonts/cjk_20_2.bin", "app:/fonts/cjk_20_3.bin",
                        "app:/fonts/sym_20.bin", "app:/fonts/emoji_20.bin" },
      scrollback = 5000,
      on_title = function(_, t) if current then win:set_text(t ~= "" and t or label(current)) end end,
      on_bell = function() sys.toast(ui.icon.bell .. "  Bell") end,
      on_notify = function(_, t, b) sys.toast((t ~= "" and (t .. ": ") or "") .. b) end,
      on_closed = function() if session then disconnect((current and current.host or "") .. ": connection closed") end end,
      on_link = function(_, uri) ui.toast(uri) end },
    ui.row{ id = "keybar", bg = "surface", pad = 4, gap = 4, key_button("Esc", "Esc"), key_button("Tab", "Tab"), key_button("^C", "c", "ctrl"),
            key_button("^D", "d", "ctrl"), key_button("^Z", "z", "ctrl"), key_button(ui.icon.arrow_up, "Up"), key_button(ui.icon.arrow_down, "Down"),
            key_button("F1", "F1"), key_button("F2", "F2"), key_button("F5", "F5"), key_button("F10", "F10"),
            ui.spacer{ grow = 1 },
            ui.button{ ui.icon.sign_out, hint = "", on_press = function()
              if ui.confirm("Disconnect", "Close the session to " .. (current and current.host or "?") .. "?") then disconnect("Disconnected") end
            end } },
  },
}
term = win:find("term")

-- Esc in the prompt cancels it.
win:on_key("Esc", function() if prompting then answer = nil end end)

-- Palette commands: every function key, signals, paste.
for i = 1, 12 do
  win:command{ id = "f" .. i, title = "SSH: send F" .. i, fn = function() term:key("F" .. i) end }
end
win:command{ id = "ctrl_backslash", title = "SSH: send Ctrl+\\", fn = function() term:key("\\", "ctrl") end }
win:command{ id = "disconnect", title = "SSH: disconnect", fn = function() disconnect("Disconnected") end }
win:command{ id = "key", title = "SSH: show this device's public key", fn = show_key }
-- The key bar is for touch: a keyboard has these keys. Hide it from the palette.
local keybar = win:find("keybar")
local keybar_off = kv.get("keybar_off", false)
keybar:hide(keybar_off)
win:command{ id = "keybar", title = "SSH: show / hide the touch key bar", fn = function()
  keybar_off = not keybar_off
  keybar:hide(keybar_off)
  kv.set("keybar_off", keybar_off)
end }

load_hosts()
refresh_list()
show("home")
-- Without its fonts the terminal falls back to the system's Latin-only mono
-- face: icons, box art and emoji turn into boxes. Say so instead.
local missing = {}
for _, f in ipairs({ FONT .. "regular.bin", "app:/fonts/emoji_20.bin", "app:/fonts/cjk_20_1.bin", "app:/fonts/sym_20.bin" }) do
  if not fs.exists(f) then missing[#missing + 1] = f:match("[^/]+$") end
end
if #missing > 0 then
  set_status(ui.icon.warning .. "  Missing terminal fonts (" .. table.concat(missing, ", ") .. "): reinstall SSH")
elseif #hosts == 0 then set_status("No hosts · press N to add one") end

-- ---- self-check -------------------------------------------------------------------------------------

function on_command(cmd, arg)
  if cmd == "selfcheck" then
    local sc = require("tb.selfcheck").new()
    sc:try("keygen", function()
      local pem, pub = ssh.keygen("selfcheck")
      assert(pem:find("BEGIN OPENSSH PRIVATE KEY", 1, true), "pem")
      assert(ssh.public_key(pem) == pub, "public key round trip")
      assert(ssh.fingerprint(pub):match("^SHA256:"), "fingerprint")
    end)
    sc:try("encrypted key", function()
      local pem, pub = ssh.keygen("selfcheck", "pw")
      local line, enc = ssh.public_key(pem)
      assert(enc and pub:sub(1, #line) == line, "encrypted public key")
      local _, _, code = ssh.set_passphrase(pem, "nope", nil)
      assert(code == "bad_passphrase", "wrong passphrase refused")
      local plain = assert(ssh.set_passphrase(pem, "pw", nil))
      assert(ssh.public_key(plain) == pub, "decrypted round trip")
    end)
    sc:try("ECDSA key", function()
      local pem, pub = ssh.keygen{ type = "ecdsa", bits = 256, comment = "selfcheck", passphrase = "pw" }
      local line, enc, ktype = ssh.public_key(pem)
      assert(enc and ktype == "ecdsa-sha2-nistp256" and pub:sub(1, #line) == line, "ECDSA public key")
      local plain = assert(ssh.set_passphrase(pem, "pw", nil))
      assert(ssh.public_key(plain) == pub, "ECDSA decrypted round trip")
    end)
    sc:try("terminal", function()
      -- The terminal has a size only while it's laid out: show it for the check.
      local prev = shown
      show("session")
      local c, r
      for _ = 1, 40 do
        c, r = term:size()
        if (c or 0) > 0 then break end
        timer.sleep(50)
      end
      term:write("\27[1;32mselfcheck\27[0m\r\n")
      show(prev)
      assert((c or 0) > 0 and (r or 0) > 0, "terminal size")
    end)
    sc:try("connect refused", function()
      local s, err = ssh.connect("127.0.0.1", 1, { timeout_ms = 2000 })
      assert(not s and err, "expected an error")
    end)
    sc:done()
  elseif cmd == "connect" and arg then
    -- tb.apps.open-style "user@host[:port]"
    local u, h, p = arg:match("^([^@]+)@([^:]+):?(%d*)$")
    if u then connect({ name = "", host = h, port = tonumber(p) or 22, user = u, auth = "key" }) end
  end
end
