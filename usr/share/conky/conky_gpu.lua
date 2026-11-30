-- GPU readings for the conky widgets (amdgpu, straight from sysfs, no extra tools).
-- Two uses:
--   local gpu = dofile(dir .. '/conky_gpu.lua')   -- in a config: what the GPU has
--     gpu.card     '/sys/class/drm/cardN/device', or nil when there is no usable GPU
--     gpu.pci      PCI slot (0000:03:00.0), gpu.hwmon its hwmon dir, gpu.hwmon_index N
--     gpu.has.x    which readings exist: fan, power, power_cap, sclk, mclk, edge,
--                  junction, mem (temperatures by hwmon label), gtt
--   lua_load = dir .. '/conky_gpu.lua'             -- in conky.text:
--     ${lua gpu <field>}              busy, vram_used, vram_total, vram_perc, gtt_used,
--                                     gtt_total, sclk, mclk (GHz), power, power_cap (W),
--                                     fan (rpm), edge, junction, mem (°C)
--     ${lua_graph gpu_busy h,w ...}   ${lua_bar h,w gpu_busy}   ${lua_bar h,w gpu_vram_perc}
--     ${lua gpu_top <field> <n> [w]}  n-th busiest process: name (cut to w, 24),
--                                     pid, gpu (with %), vram; '' past the last one
-- With several GPUs the one with the most VRAM wins (the discrete card next to an
-- iGPU); pick another with CONKY_GPU=card1.

local M = { has = {} }

local function read(path)
	local f = io.open(path)
	if not f then return nil end
	local s = f:read('*l')
	f:close()
	return s
end

local function num(path)
	return tonumber(read(path) or '')
end

-- Pick the card: amdgpu exposes gpu_busy_percent (Intel/NVIDIA don't, they're left out)
do
	local want = os.getenv('CONKY_GPU')
	local best, best_vram = nil, -1
	for i = 0, 15 do
		local dev = '/sys/class/drm/card' .. i .. '/device'
		if num(dev .. '/gpu_busy_percent') and (not want or want == 'card' .. i) then
			local vram = num(dev .. '/mem_info_vram_total') or 0
			if vram > best_vram then best, best_vram = dev, vram end
		end
	end
	M.card = best
end

if M.card then
	-- PCI slot from the uevent, to match /proc/*/fdinfo drm-pdev
	local f = io.open(M.card .. '/uevent')
	if f then
		for line in f:lines() do M.pci = M.pci or line:match('^PCI_SLOT_NAME=(.+)') end
		f:close()
	end
	for i = 0, 63 do
		local h = M.card .. '/hwmon/hwmon' .. i
		if read(h .. '/name') then M.hwmon, M.hwmon_index = h, i break end
	end
	local h = M.hwmon or '/nonexistent'
	M.has.fan = num(h .. '/fan1_input') ~= nil
	M.has.power = num(h .. '/power1_average') ~= nil or num(h .. '/power1_input') ~= nil
	M.has.power_cap = num(h .. '/power1_cap') ~= nil
	M.has.gtt = num(M.card .. '/mem_info_gtt_total') ~= nil
	-- Temperatures and clocks by label: edge/junction/mem, sclk/mclk
	M.temp, M.freq = {}, {}
	for i = 1, 8 do
		local label = read(h .. '/temp' .. i .. '_label')
		if label then M.temp[label] = h .. '/temp' .. i .. '_input'; M.has[label] = true end
		label = read(h .. '/freq' .. i .. '_label')
		if label then M.freq[label] = h .. '/freq' .. i .. '_input'; M.has[label] = true end
	end
end

-- Sizes the way conky prints them: 820MiB, 4.44GiB, 11.2GiB
local function human(bytes)
	if not bytes then return '-' end
	local units = { 'B', 'KiB', 'MiB', 'GiB', 'TiB' }
	local u = 1
	while bytes >= 1024 and u < #units do bytes, u = bytes / 1024, u + 1 end
	if u == 1 or bytes >= 100 then return math.floor(bytes + 0.5) .. units[u] end
	return (bytes < 10 and '%.2f%s' or '%.1f%s'):format(bytes, units[u])
end

local function uptime()
	return tonumber((read('/proc/uptime') or '0'):match('^[%d.]+')) or 0
end

-- One sample of every reading per update, however many ${lua} calls ask for it
local sample, sampled_at = {}, -1

local function refresh()
	local now = uptime()
	if now - sampled_at < 0.5 then return end
	sampled_at = now
	local c, h = M.card, M.hwmon or '/nonexistent'
	local s = {}
	s.busy = num(c .. '/gpu_busy_percent') or 0
	s.vram_used = num(c .. '/mem_info_vram_used')
	s.vram_total = num(c .. '/mem_info_vram_total')
	s.vram_perc = (s.vram_used and s.vram_total and s.vram_total > 0)
		and math.floor(s.vram_used * 100 / s.vram_total + 0.5) or 0
	s.gtt_used = num(c .. '/mem_info_gtt_used')
	s.gtt_total = num(c .. '/mem_info_gtt_total')
	s.power = num(h .. '/power1_average') or num(h .. '/power1_input')
	s.power_cap = num(h .. '/power1_cap')
	s.fan = num(h .. '/fan1_input')
	for label, path in pairs(M.temp) do s[label] = num(path) end
	for label, path in pairs(M.freq) do s[label] = num(path) end
	sample = s
end

local format = {
	busy = function(s) return tostring(s.busy) end,
	vram_used = function(s) return human(s.vram_used) end,
	vram_total = function(s) return human(s.vram_total) end,
	vram_perc = function(s) return tostring(s.vram_perc) end,
	gtt_used = function(s) return human(s.gtt_used) end,
	gtt_total = function(s) return human(s.gtt_total) end,
	power = function(s) return s.power and tostring(math.floor(s.power / 1e6 + 0.5)) or '-' end,
	power_cap = function(s) return s.power_cap and tostring(math.floor(s.power_cap / 1e6 + 0.5)) or '-' end,
	fan = function(s) return s.fan and tostring(s.fan) or '-' end,
}

function conky_gpu(field)
	if not M.card then return '' end
	refresh()
	if format[field] then return format[field](sample) end
	local v = sample[field]
	if not v then return '-' end
	if M.freq[field] then return ('%.2f'):format(v / 1e9) end -- Hz -> GHz
	if M.temp[field] then return math.floor(v / 1000 + 0.5) .. '°C' end -- m°C
	return tostring(v)
end

function conky_gpu_busy()
	if not M.card then return 0 end
	refresh()
	return sample.busy
end

function conky_gpu_vram_perc()
	if not M.card then return 0 end
	refresh()
	return sample.vram_perc
end

-- Per-process use from the DRM fdinfo files (/proc/<pid>/fdinfo/<fd>, drm-* keys).
-- Finding them means opening every process's fdinfo (thousands of files), so that full
-- scan runs every RESCAN seconds; between scans only the known GPU clients are re-read.
-- Several fds can share one DRM client (drm-client-id): each client counts once.
-- gpu % = gfx + compute engine time since the last read; vram = drm-total-vram (the
-- compositor's drm-memory-vram counts every window it imports and runs into the 100 GiB).
local RESCAN = 10
local clients, scanned_at = {}, -1e9 -- [client id] = { pid, path }
local busy_ns, procs, procs_at = {}, {}, -1

local SIZE = { KiB = 1024, MiB = 1024 ^ 2, GiB = 1024 ^ 3 }

local function fdinfo(path)
	local f = io.open(path)
	if not f then return nil end
	local t = {}
	for line in f:lines() do
		-- Sizes come in KiB or MiB depending on the amount: store bytes; times stay ns
		local k, v, unit = line:match('^drm%-([%w%-]+):%s*(%d+)%s*(%a*)')
		if k then t[k] = tonumber(v) * (SIZE[unit] or 1) end
		local pdev = line:match('^drm%-pdev:%s*(%S+)')
		if pdev then t.pdev = pdev end
	end
	f:close()
	return t
end

local function rescan()
	clients = {}
	local p = io.popen("grep -s -l -m1 '^drm-client-id' /proc/[0-9]*/fdinfo/* 2>/dev/null")
	for path in p:lines() do
		local pid = path:match('^/proc/(%d+)/')
		local t = fdinfo(path)
		if t and t['client-id'] and t.pdev == M.pci and not clients[t['client-id']] then
			clients[t['client-id']] = { pid = pid, path = path }
		end
	end
	p:close()
end

local function comm(pid)
	return read('/proc/' .. pid .. '/comm') or '?'
end

local function refresh_procs()
	local now = uptime()
	if now - procs_at < 0.5 then return end
	local dt = now - procs_at
	procs_at = now
	if now - scanned_at >= RESCAN then
		rescan()
		scanned_at = now
	end
	local by_pid, seen = {}, {}
	for id, c in pairs(clients) do
		local t = fdinfo(c.path)
		if t and t['client-id'] == id then
			local ns = (t['engine-gfx'] or 0) + (t['engine-compute'] or 0)
			local prev = busy_ns[id]
			busy_ns[id] = ns
			seen[id] = true
			local p = by_pid[c.pid] or { pid = c.pid, gpu = 0, vram = 0 }
			by_pid[c.pid] = p
			if prev and dt < 10 then p.gpu = p.gpu + math.max(ns - prev, 0) / (dt * 1e9) * 100 end
			p.vram = p.vram + (t['total-vram'] or t['memory-vram'] or 0)
		else
			clients[id] = nil -- closed or the process is gone
		end
	end
	for id in pairs(busy_ns) do if not seen[id] then busy_ns[id] = nil end end
	procs = {}
	for _, p in pairs(by_pid) do
		p.gpu = math.min(p.gpu, 100)
		procs[#procs + 1] = p
	end
	table.sort(procs, function(a, b)
		if math.abs(a.gpu - b.gpu) >= 0.05 then return a.gpu > b.gpu end
		return a.vram > b.vram
	end)
	for _, p in ipairs(procs) do p.name = comm(p.pid) end
end

function conky_gpu_top(field, n, width)
	if not M.card then return '' end
	refresh_procs()
	local p = procs[tonumber(n) or 1]
	if not p then return '' end
	if field == 'name' then return p.name:sub(1, tonumber(width) or 24) end
	if field == 'pid' then return p.pid end
	if field == 'gpu' then return ('%.1f%%'):format(p.gpu) end
	if field == 'vram' then return human(p.vram) end
	return ''
end

return M
