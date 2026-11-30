-- Active TCP connections for the conky network widget, busiest first, from `ss`.
-- Load with lua_load and use in conky.text:
--   ${lua conn_count}              established connections (loopback left out)
--   ${lua conn <field> <n> [w]}    n-th busiest connection: name (process, cut to w),
--                                  host (remote, reverse DNS name when it has one, fit
--                                  to w by dropping leading labels),
--                                  port (service name for the common ones), down, up
--                                  (rates per second), '' past the last one
-- Rates come from the kernel's per-socket byte counters (bytes_received/bytes_acked)
-- between two reads, so no root and no packet capture is needed. QUIC/UDP traffic
-- (browsers to Google, Cloudflare...) has no such counters and isn't listed.
-- Process names (ss -p walks every /proc/<pid>/fd, the slow part) are refreshed every
-- NAMES seconds; sockets without one we can see (sshd, NFS/SMB mounts) show the service.

local INTERVAL = 2 -- seconds between reads
local NAMES = 10

local SERVICES = {
	[20] = 'ftp', [21] = 'ftp', [22] = 'ssh', [25] = 'smtp', [53] = 'dns', [80] = 'http',
	[110] = 'pop3', [143] = 'imap', [443] = 'https', [445] = 'smb', [465] = 'smtps',
	[587] = 'smtp', [853] = 'dot', [2049] = 'nfs', [993] = 'imaps', [995] = 'pop3s', [3389] = 'rdp',
	[5222] = 'xmpp', [8080] = 'http', [8443] = 'https', [27017] = 'steam', [27018] = 'steam',
	[27019] = 'steam', [27020] = 'steam', [27021] = 'steam',
}

local function uptime()
	local f = io.open('/proc/uptime')
	local s = f and f:read('*l') or '0'
	if f then f:close() end
	return tonumber(s:match('^[%d.]+')) or 0
end

local function human(bytes)
	local units = { 'B', 'KiB', 'MiB', 'GiB' }
	local u = 1
	while bytes >= 1024 and u < #units do bytes, u = bytes / 1024, u + 1 end
	if u == 1 or bytes >= 100 then return math.floor(bytes + 0.5) .. units[u] end
	return (bytes < 10 and '%.2f%s' or '%.1f%s'):format(bytes, units[u])
end

-- "1.2.3.4:443" / "[2a00::1]:443" / "10.2.0.1%enp8s0:68" -> address, port
local function split(addr)
	local host, port = addr:match('^%[(.*)%]:(%d+)$')
	if not host then host, port = addr:match('^(.*):(%d+)$') end
	host = host and host:gsub('%%.*', '') -- drop the %interface suffix
	return host, tonumber(port)
end

local function loopback(host)
	return host == '::1' or host:match('^127%.') or host:match('^::ffff:127%.')
end

-- Reverse DNS without stalling conky: lookups run in the background into a file that
-- the next read picks up
local rdns_file = (os.getenv('XDG_RUNTIME_DIR') or '/tmp') .. '/conky_rdns' -- "ip name" lines
local rdns, asked = {}, {}

-- Fit a host name in w characters by dropping labels from the left, so the domain stays
-- (h-176-10-160-82.a205.priv.bahnhof.se -> a205.priv.bahnhof.se); addresses are cut
local function fit(name, w)
	if not w or #name <= w then return name end
	if not name:match('^[%d.]+$') and not name:match(':') then
		local rest = name
		while #rest > w and rest:find('%.') do rest = rest:gsub('^[^.]*%.', '', 1) end
		if #rest <= w then return rest end
	end
	return name:sub(1, w)
end

local function read_rdns()
	local f = io.open(rdns_file)
	if not f then return end
	for line in f:lines() do
		local ip, name = line:match('^(%S+)%s+(%S+)')
		if ip then rdns[ip] = name end
	end
	f:close()
end

local function lookup(ips)
	local cmd = {}
	for _, ip in ipairs(ips) do
		asked[ip] = true
		-- ss addresses are only hex digits, dots and colons; anything else isn't asked
		if ip:match('^[%x.:]+$') then
			-- No name: the address itself goes in, so it isn't asked again
			cmd[#cmd + 1] = ('n=$(timeout 2 getent hosts %s | awk \'{print $2; exit}\'); echo "%s ${n:-%s}"')
				:format(ip, ip, ip)
		end
	end
	if #cmd == 0 then return end
	os.execute('( ' .. table.concat(cmd, '; ') .. ' ) >> ' .. rdns_file .. ' 2>/dev/null &')
end

-- State between reads
local conns, count = {}, 0
local last = {}          -- [key] = { rx, tx } at the previous read
local names = {}         -- [key] = process name, from the last ss -p
local read_at, names_at = -1e9, -1e9

local function refresh()
	local now = uptime()
	if now - read_at < INTERVAL then return end
	local dt = now - read_at
	read_at = now
	local with_names = now - names_at >= NAMES
	if with_names then names_at = now end

	local p = io.popen('ss -tinH' .. (with_names and 'p' or '') .. ' state established 2>/dev/null')
	local list, seen, key = {}, {}, nil
	if with_names then names = {} end
	for line in p:lines() do
		if not line:match('^%s') then
			-- Socket line: recv-q send-q local peer [users:(("name",pid=..))]
			local loc, peer, rest = line:match('^%S+%s+%S+%s+(%S+)%s+(%S+)%s*(.*)')
			key = nil
			if loc then
				local host, port = split(peer)
				local _, lport = split(loc)
				if host and not loopback(host) then
					key = loc .. ' ' .. peer
					list[key] = { host = host, port = port, lport = lport }
					if with_names then names[key] = rest:match('%(%("([^"]+)"') end
				end
			end
		elseif key then
			-- tcp_info line of the socket above
			local c = list[key]
			c.rx = tonumber(line:match('bytes_received:(%d+)')) or 0
			c.tx = tonumber(line:match('bytes_acked:(%d+)')) or 0
		end
	end
	p:close()

	conns, count = {}, 0
	for k, c in pairs(list) do
		count = count + 1
		seen[k] = true
		local prev = last[k]
		c.down = (prev and dt < 3 * INTERVAL) and math.max(c.rx - prev[1], 0) / dt or 0
		c.up = (prev and dt < 3 * INTERVAL) and math.max(c.tx - prev[2], 0) / dt or 0
		last[k] = { c.rx, c.tx }
		-- No process: a server of another user (sshd, by its local port) or a kernel
		-- client like an NFS or SMB mount (by the remote port)
		c.name = names[k] or SERVICES[c.lport] or SERVICES[c.port] or '-'
		conns[#conns + 1] = c
	end
	for k in pairs(last) do if not seen[k] then last[k] = nil end end
	-- Busiest now first; idle ones by how much they moved over their life
	table.sort(conns, function(a, b)
		local ra, rb = a.down + a.up, b.down + b.up
		if ra ~= rb then return ra > rb end
		return a.rx + a.tx > b.rx + b.tx
	end)

	-- Reverse DNS for the ones that can show (max 12 per read)
	read_rdns()
	local ask = {}
	for i = 1, math.min(#conns, 12) do
		local h = conns[i].host
		if not rdns[h] and not asked[h] then
			asked[h] = true
			ask[#ask + 1] = h
		end
	end
	lookup(ask)
end

function conky_conn_count()
	refresh()
	return tostring(count)
end

function conky_conn(field, n, width)
	refresh()
	local c = conns[tonumber(n) or 1]
	if not c then return '' end
	local w = tonumber(width)
	if field == 'name' then return w and c.name:sub(1, w) or c.name end
	if field == 'host' then return fit(rdns[c.host] or c.host, w) end
	if field == 'port' then return SERVICES[c.port] or tostring(c.port) end
	if field == 'down' then return human(c.down) end
	if field == 'up' then return human(c.up) end
	return ''
end
