-- epg_ui/core.lua —— 数据层：拉取 XMLTV、解析、频道名匹配、节目查询
-- 面板与节目单共用，保证只有一份缓存和一套匹配规则

local mp    = require 'mp'
local msg   = require 'mp.msg'
local utils = require 'mp.utils'
local opts  = require 'mp.options'

local M = {}

local o = {
    url           = "https://gitee.com/mytv-android/myEPG/raw/master/output/epg.gz",
    -- 用 | 分隔（mpv 的 script-opts 用逗号分隔选项，值里不能再出现逗号）。
    -- 不同源的站位不同：myEPG 的央视数据新、卫视数据旧，mymigu 正好相反
    sources       = "https://gitee.com/mytv-android/myEPG/raw/master/output/epg.gz|https://gitee.com/mytv-android/mymigu/raw/main/epg.xml.gz|https://epg.zsdc.eu.org/t.xml.gz",
    m3u_path      = "../IPTV-bj-telecom.m3u",
    cache_dir     = "",
    refresh_hours = 6,
    font_size     = 26,     -- 浮层字号（节目单按窗口高度自适应）
    margin        = 30,     -- 浮层离屏幕右/上边距
    bg_alpha      = 138,    -- 节目单面板透明度 0~255，越大越透明（138 ≈ 46% 不透明）
    debug         = false,
}
opts.read_options(o, "epg_ui")
M.o = o

local TZ_SRC = 8 * 3600   -- 时间串没写偏移时的兜底（XMLTV 惯例 +0800）

-- mpv 的 msg 在本构建里不做 C 风格格式化，统一自己拼好再输出
local function log(m)
    if o.debug then msg.info(m) end
end
M.log = log

---------------------------------------------------------------------------
-- 时间
---------------------------------------------------------------------------

-- 纯算术把"年月日时分秒"换成 epoch，不经过 os.time。
-- os.time 会按本机时区解释字段，在有夏令时的时区整体差 1 小时，
-- 而这里的数据本身带 +0800 偏移，干脆绕开它
local function days_from_civil(y, mo, d)
    if mo <= 2 then y = y - 1 end
    local era = math.floor(y / 400)
    local yoe = y - era * 400
    local doy = math.floor((153 * (mo + (mo > 2 and -3 or 9)) + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

local function wall_to_epoch(y, mo, d, h, mi, s)
    return days_from_civil(y, mo, d) * 86400 + h * 3600 + mi * 60 + s
end

local function parse_ts(s)
    local Y, Mj, D, h, m, sec = s:match("^(%d%d%d%d)(%d%d)(%d%d)(%d%d)(%d%d)(%d%d)")
    if not Y then return nil end
    -- 时间串自带偏移时以它为准：多源里混进一份 +0000 的数据会整体偏 8 小时
    local off = TZ_SRC
    local sg, oh, om = s:match("([%+%-])(%d%d):?(%d%d)%s*$")
    if sg then
        local v = tonumber(oh) * 3600 + tonumber(om) * 60
        off = (sg == "-") and -v or v
    end
    return wall_to_epoch(tonumber(Y), tonumber(Mj), tonumber(D),
        tonumber(h), tonumber(m), tonumber(sec)) - off
end

---------------------------------------------------------------------------
-- 频道名归一化
---------------------------------------------------------------------------

local QUAL = { "超高清", "高清", "标清", "超清", "hd", "sd", "超" }
local CCTV_SUF = {
    "纪录片", "奥林匹克", "农业农村", "社会与法", "国防军事", "体育赛事", "综合", "财经", "综艺",
    "体育", "电影", "电视剧", "纪录", "科教", "戏曲", "新闻", "少儿", "音乐", "外语",
}

local function strip_suf(s, list)
    local changed = true
    while changed do
        changed = false
        for _, suf in ipairs(list) do
            if #s > #suf + 2 and s:sub(-#suf) == suf then
                s = s:sub(1, -#suf - 1)
                changed = true
                break
            end
        end
    end
    return s
end

local function norm(name)
    if not name then return "" end
    local s = name:gsub("%s+", ""):gsub("\227\128\128", "")
    s = s:gsub("＋", "+"):gsub("－", "-"):gsub("—", "-")
    s = s:gsub("%-", ""):gsub("·", ""):gsub("_", "")
    s = s:gsub("（", ""):gsub("）", ""):gsub("%(", ""):gsub("%)", "")
    s = s:lower():gsub("中文国际", "")   -- 保留“欧洲/美洲”以区分 CCTV4 两个版本
    if s:match("^cctv") or s:match("^cgtn") then
        local all = {}
        for _, v in ipairs(QUAL) do all[#all + 1] = v end
        for _, v in ipairs(CCTV_SUF) do all[#all + 1] = v end
        s = strip_suf(s, all)
    else
        s = strip_suf(s, QUAL)
    end
    return s
end
M.norm = norm

local function unescape(s)
    s = s:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"'):gsub("&apos;", "'")
    return (s:gsub("&amp;", "&"))
end

---------------------------------------------------------------------------
-- 路径 / 缓存
---------------------------------------------------------------------------

local function resolve_path(p)
    if not p or p == "" then return nil end
    if p:sub(1, 2) == "~~" then return mp.command_native({ "expand-path", p }) end
    if p:match("^%a:") or p:match("^/") or p:match("^\\\\") then return p end
    return mp.find_config_file(p) or p
end

-- config-dir 属性在本构建里为空，改为从 mpv.conf 反推配置目录
local function config_base()
    local f = mp.find_config_file("mpv.conf") or mp.find_config_file("script-opts")
    if f then return (utils.split_path(f)) end
    local c = mp.get_property("config-dir")
    if c and c ~= "" then return c end
    return "."
end

local function resolve_dir(p)
    if p and p ~= "" then
        local r = mp.command_native({ "expand-path", p })
        if r and (r:match("^%a:") or r:match("^/") or r:match("^\\\\")) then
            return (r:gsub("[/\\]+$", ""))
        end
        return p
    end
    return utils.join_path(config_base(), "_cache/epg")
end

local cache_dir = resolve_dir(o.cache_dir)
local xml_path  = cache_dir .. "/epg.xml"     -- 旧版单源缓存，仅用于一次性迁移

-- 多源：每个源单独落盘，坏的源不连累好的源
local function split_sources()
    local list = {}
    for u in tostring(o.sources or ""):gmatch("[^|%s]+") do
        if u:match("^https?://") then
            list[#list + 1] = u
        else
            -- 误把分隔符写成逗号会拼出一条 "a,b" 的假地址，早点报出来
            msg.warn("EPG 源地址不合法，已忽略：" .. u)
        end
    end
    if #list == 0 and tostring(o.url or ""):match("^https?://") then list[1] = o.url end
    return list
end
local SOURCES = split_sources()

local function src_path(i)
    return string.format("%s/epg%d.xml", cache_dir, i)
end

-- 升级前的 epg.xml 是第一份源的数据，直接改名接上，省一次下载
local function migrate_legacy()
    if not utils.file_info(xml_path) then return end
    if utils.file_info(src_path(1)) then return end   -- 新缓存已在，旧文件不再读取
    if not os.rename(xml_path, src_path(1)) then
        msg.warn("旧缓存 epg.xml 迁移失败，稍后会重新下载")
    end
end
migrate_legacy()

-- 只看已存在的源，用来判断数据新不新；缺了哪个用 M.missing() 单独看。
-- 两者混在一起会导致"一个源永久失败 → 每轮都重下全部源"
function M.cache_age()
    local oldest
    for i = 1, #SOURCES do
        local info = utils.file_info(src_path(i))
        if info then
            local age = os.time() - (info.mtime or 0)
            if not oldest or age > oldest then oldest = age end
        end
    end
    return oldest
end

function M.missing()
    if #SOURCES == 0 then return true end
    for i = 1, #SOURCES do
        if not utils.file_info(src_path(i)) then return true end
    end
    return false
end

---------------------------------------------------------------------------
-- 状态
---------------------------------------------------------------------------

local idx, db = nil, nil       -- idx: 归一化名 -> XMLTV 频道 id；db: id -> 节目表
local tvg = {}                 -- m3u 标题 -> tvg-name（mpv 丢掉了 tvg-*，只能自己读）
local listeners = {}
-- 任意一个源没更新成功就退避 10 分钟。只按"文件缺失"判断不够：
-- 源有旧缓存但永久 404 时文件一直在，会变成每 20 秒重下 22MB
local next_try = 0
local last_err = nil           -- 给界面用：为什么没有节目单，别让用户去猜

function M.on_update(fn) listeners[#listeners + 1] = fn end

local function notify()
    for _, fn in ipairs(listeners) do pcall(fn) end
end

function M.db() return db end
function M.idx() return idx end
function M.tvg() return tvg end
function M.err() return last_err end

local function count(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
end

-- 该构建的 mp.utils 没有 read_file，统一走 io
local function read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

local function load_tvg_names()
    local path = resolve_path(o.m3u_path)
    local data = path and read_file(path)
    if not data then
        log("未读到 m3u，退化为仅用频道名匹配：" .. tostring(path))
        return
    end
    for line in data:gmatch("[^\r\n]+") do
        if line:sub(1, 7) == "#EXTINF" then
            local name  = line:match('tvg%-name="([^"]*)"')
            local title = line:match("^[^,]*,(.*)$")
            if name and name ~= "" and title then
                title = title:gsub("^%s+", ""):gsub("%s+$", "")
                if tvg[title] == nil then tvg[title] = name end
            end
        end
    end
    log(string.format("m3u 载入 %d 条 标题→tvg-name", count(tvg)))
end

local function load_db()
    local clock = os.clock()
    local now  = os.time()
    local from = now - 6 * 3600        -- 回看 6 小时，凌晨跨档时不至于空
    local to   = now + 48 * 3600       -- 保留两天，够显示“下一档”与明日节目

    local groups, programs = {}, {}
    local n, files, parts = 0, 0, {}

    -- 不同源里同名 id 含义可能完全不同（上游有大量纯数字 id），
    -- 统一加源前缀隔离，否则一个源的节目会串到另一个源的同名频道上
    local function ingest(path, tag)
        local data = read_file(path)
        if not data then return end
        files = files + 1
        local n0 = n
        for id, body in data:gmatch('<channel id="([^"]*)"[^>]*>(.-)</channel>') do
            local key = tag .. "|" .. id
            local names = { norm(id) }
            for name in body:gmatch("<display%-name[^>]*>(.-)</display%-name>") do
                names[#names + 1] = norm(name)
            end
            for _, k in ipairs(names) do
                -- 纯数字 id（上游有一堆，比如 id="1"）不含任何频道名信息，
                -- 拿去当分组 key 只会让不同源的同号频道串台
                if k ~= "" and not k:match("^%d+$") then
                    local g = groups[k]
                    if not g then g = {}; groups[k] = g end
                    g[#g + 1] = key
                end
            end
        end
        for tagx, body in data:gmatch("(<programme[^>]*>)(.-)</programme>") do
            local st = parse_ts(tagx:match('start="([^"]*)"') or "")
            if st and st <= to then
                local et = parse_ts(tagx:match('stop="([^"]*)"') or "") or (st + 1800)
                if et > from then
                    local ch = tagx:match('channel="([^"]*)"')
                    if ch then
                        local key = tag .. "|" .. ch
                        local list = programs[key]
                        if not list then list = {}; programs[key] = list end
                        list[#list + 1] = {
                            s = st, e = et,
                            t = unescape(body:match("<title[^>]*>(.-)</title>") or ""),
                        }
                        n = n + 1
                    end
                end
            end
        end
        parts[#parts + 1] = string.format("%s %d 条", tag, n - n0)
    end

    for i = 1, #SOURCES do
        local p = src_path(i)
        if utils.file_info(p) then ingest(p, "s" .. i) end
    end
    if files == 0 then return false end   -- 首次启动还没有任何缓存，交给下载

    for _, list in pairs(programs) do
        table.sort(list, function(a, b) return a.s < b.s end)
    end

    -- 择优：能覆盖当前时刻的优先，其次比最后一条节目的结束时间
    local index = {}
    for k, ids in pairs(groups) do
        local best, best_score
        for _, id in ipairs(ids) do
            local list = programs[id]
            local score = 0
            if list and #list > 0 then
                local covers, maxe = false, 0
                for i = 1, #list do
                    local p = list[i]
                    if p.e > maxe then maxe = p.e end
                    -- 长节目可能和后面的短节目重叠，不能只看最后一条的结束时间
                    if not covers and p.s <= now and p.e > now then covers = true end
                end
                score = (covers and 1e12 or 0) + maxe
            end
            if best == nil or score > best_score then best, best_score = id, score end
        end
        index[k] = best

        -- 合并只补空档：主源已经覆盖的时段不再接受别的源。
        -- 两个源都覆盖同一时段时直接并集会出现两行重复节目，
        -- now_next 还可能取到停更那份，等于把修好的 bug 换个地方放回来
        local master = programs[best]
        if not master then master = {}; programs[best] = master end
        table.sort(master, function(a, b) return a.s < b.s end)
        local seen = {}
        for _, id in ipairs(ids) do
            if id ~= best and programs[id] and not seen[id] then
                seen[id] = true
                for _, p in ipairs(programs[id]) do
                    local lo, hi = 1, #master + 1
                    while lo < hi do
                        local mid = math.floor((lo + hi) / 2)
                        if master[mid].s < p.s then lo = mid + 1 else hi = mid end
                    end
                    local prev, nxt = master[lo - 1], master[lo]
                    if not (prev and prev.e > p.s) and not (nxt and nxt.s < p.e) then
                        table.insert(master, lo, p)
                    end
                end
            end
        end
        -- 上游同一频道偶有重复条目（同 start 同标题），界面上会显示两行一样的
        if #master > 1 then
            local uniq, last = {}, nil
            for _, p in ipairs(master) do
                if not (last and p.s == last.s and p.t == last.t) then
                    uniq[#uniq + 1] = p
                    last = p
                end
            end
            programs[best] = uniq
        end
    end

    local count = 0
    for _ in pairs(index) do count = count + 1 end
    -- 空索引 = 下载到的是错误页/截断文件，宁可报失败也别把坏数据当成功
    if count == 0 or n < 100 then
        msg.warn(string.format("EPG 数据无效：%d 个频道 / %d 条节目", count, n))
        last_err = "EPG 数据已过期，等待源更新"
        return false
    end

    idx, db = index, programs
    last_err = nil
    msg.info(string.format("EPG 就绪：%d 个频道名索引 / %d 条节目（%s），解析 %.2fs",
        count, n, table.concat(parts, "、"), os.clock() - clock))
    notify()
    return true
end
M.load_db = load_db

---------------------------------------------------------------------------
-- 下载（PowerShell：Invoke-WebRequest + GZipStream，兼容明文 xml）
---------------------------------------------------------------------------

-- PowerShell 单引号字符串里的单引号要写两遍，否则含 ' 的路径会截断命令
local function psq(s)
    return "'" .. tostring(s):gsub("'", "''") .. "'"
end

local busy = false

function M.refresh(cb)
    if busy then
        msg.verbose("EPG 正在更新，忽略重复请求")
        return
    end
    if #SOURCES == 0 then
        msg.warn("EPG 没有可用的源，检查 epg_ui-sources")
        last_err = "EPG 没有可用的源"
        return
    end
    busy = true

    -- 一个源失败不能拖垮其他源：每个源单独 try/catch，成功几个算几个
    local ps = {
        "$ErrorActionPreference='Stop';",
        -- 5.1 的进度条会让大文件下载慢一个数量级，22MB 很容易撞超时
        "$ProgressPreference='SilentlyContinue';",
        "[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12;",
        "[IO.Directory]::CreateDirectory(" .. psq(cache_dir) .. ") | Out-Null;",
        "$ok=0;",
    }
    for i, url in ipairs(SOURCES) do
        local gz   = string.format("%s/epg%d.gz.part", cache_dir, i)
        local part = src_path(i) .. ".part"
        ps[#ps + 1] = "try{"
        ps[#ps + 1] = "Invoke-WebRequest -Uri " .. psq(url) .. " -OutFile " .. psq(gz) .. " -UseBasicParsing -TimeoutSec 300;"
        ps[#ps + 1] = "$b=[IO.File]::ReadAllBytes(" .. psq(gz) .. ");"
        ps[#ps + 1] = "if($b.Length -gt 2 -and $b[0] -eq 0x1f -and $b[1] -eq 0x8b){"
        ps[#ps + 1] = "$gi=[IO.File]::OpenRead(" .. psq(gz) .. ");"
        ps[#ps + 1] = "$g=New-Object IO.Compression.GZipStream($gi,[IO.Compression.CompressionMode]::Decompress);"
        ps[#ps + 1] = "$f=[IO.File]::Create(" .. psq(part) .. ");"
        ps[#ps + 1] = "try{$g.CopyTo($f)}finally{$f.Close();$g.Close();$gi.Close()}"
        ps[#ps + 1] = "}else{Move-Item -Force -LiteralPath " .. psq(gz) .. " -Destination " .. psq(part) .. "}"
        -- mymigu 解压后只有 0.7MB，阈值不能按 myEPG 的 22MB 来；低于 100KB 必然是错误页
        ps[#ps + 1] = "if((Get-Item -LiteralPath " .. psq(part) .. ").Length -lt 102400){Remove-Item -Force -LiteralPath " .. psq(part) .. " -EA SilentlyContinue;throw 'small'}"
        -- 只读最后几行：上游多写两个空行时 -Tail 2 会取到空串，把好文件误判成截断
        ps[#ps + 1] = "if(-not (((Get-Content -LiteralPath " .. psq(part) .. " -Tail 8) -join \"`n\") -match '</tv>\\s*$')){Remove-Item -Force -LiteralPath " .. psq(part) .. " -EA SilentlyContinue;throw 'incomplete'}"
        ps[#ps + 1] = "Move-Item -Force -LiteralPath " .. psq(part) .. " -Destination " .. psq(src_path(i)) .. ";"
        ps[#ps + 1] = "Remove-Item -Force -LiteralPath " .. psq(gz) .. " -EA SilentlyContinue;"
        ps[#ps + 1] = "$ok++"
        ps[#ps + 1] = "}catch{Remove-Item -Force -LiteralPath " .. psq(gz) .. "," .. psq(part) .. " -EA SilentlyContinue;Write-Output ('FAIL'+" .. i .. "+': '+$_.Exception.Message)}"
    end
    ps[#ps + 1] = "Write-Output ('EPGOK='+$ok)"

    msg.info(string.format("开始更新 EPG（%d 个源）", #SOURCES))
    local sent, err = pcall(mp.command_native_async, {
        name = "subprocess",
        args = { "powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", table.concat(ps) },
        playback_only = false,
        capture_stdout = true,
        capture_stderr = true,
    }, function(ok, res)
        local status = type(res) == "table" and res.status or nil
        local out = (type(res) == "table" and (res.stdout or "") or ""):gsub("\r", "")
        -- 取最后一次出现：失败信息里偶尔也会带 EPGOK= 字样
        local okn = 0
        for v in out:gmatch("EPGOK=(%d+)") do okn = tonumber(v) or okn end
        local good = okn > 0

        if okn > 0 then
            msg.info(string.format("EPG 下载完成：%d/%d 个源", okn, #SOURCES))
        end
        if okn < #SOURCES then
            local fails = out:gsub("EPGOK=%d+", ""):gsub("^%s+", ""):gsub("%s+$", "")
            msg.warn(string.format("EPG 有 %d 个源失败：%s", #SOURCES - okn,
                fails ~= "" and fails or tostring(status)))
            next_try = os.time() + 600   -- 有源没更上就退避，不管它有没有旧缓存
        end
        if not ok or (status and status ~= 0) then
            msg.warn(string.format("EPG 下载进程异常：ok=%s status=%s", tostring(ok), tostring(status)))
        end
        if okn == 0 then
            -- PowerShell 本身没跑起来时 stdout 是空的，不把 stderr 带出来就没法排查
            local se = (type(res) == "table" and (res.stderr or "") or ""):gsub("%s+$", "")
            msg.warn("EPG 下载无成功源" .. (se ~= "" and ("：" .. se:sub(1, 300)) or ""))
        end
        if not good then
            last_err = "EPG 源不可用，稍后自动重试"
        elseif okn < #SOURCES then
            last_err = "部分 EPG 源不可用"
        else
            last_err = nil
        end

        -- 回调里要解析 20MB+，期间不能放开 busy，否则定时器会插进来重复下载
        local okcb, cerr = pcall(cb or function() end, good)
        busy = false
        if not okcb then msg.warn("EPG 回调出错：" .. tostring(cerr)) end
    end)
    if not sent then
        busy = false
        last_err = "EPG 下载进程启动失败"
        msg.warn("EPG 下载进程启动失败：" .. tostring(err))
    end
end

---------------------------------------------------------------------------
-- 查询
---------------------------------------------------------------------------

function M.channel_title(pos)
    local pl = mp.get_property_native("playlist") or {}
    local e = pl[(pos or -1) + 1]
    local t = e and e.title
    if not t or t == "" then t = mp.get_property("media-title") end
    if not t or t == "" then
        local p = mp.get_property("path") or ""
        t = p:match("([^/\\]+)$") or p
    end
    return t
end

function M.resolve(title)
    if not idx or not title then return nil end
    local cands = { title }
    if tvg[title] and tvg[title] ~= "" then cands[#cands + 1] = tvg[title] end
    for _, c in ipairs(cands) do
        local id = idx[norm(c)]
        if id then return id end
    end
end

-- 频道列表：按标题去重。同一个台在 m3u 里常有多条组播地址，
-- 这里把它们的 playlist 下标都收进 pos_list，播放时无论落在哪条都能对上
function M.channels()
    local pl = mp.get_property_native("playlist") or {}
    local list, seen = {}, {}
    for i, e in ipairs(pl) do
        local t = e.title
        if not t or t == "" then
            local f = e.filename or ""
            t = f:match("([^/\\]+)$") or f
        end
        t = t:gsub("^%s+", ""):gsub("%s+$", "")
        if t ~= "" then
            local ch = seen[t]
            if ch then
                ch.pos_list[#ch.pos_list + 1] = i - 1
            else
                ch = { pos = i - 1, pos_list = { i - 1 }, title = t, url = e.filename }
                seen[t] = ch
                list[#list + 1] = ch
            end
        end
    end
    return list
end

function M.programs(id)
    return id and db and db[id] or nil
end

-- 只用于排查排版：把渲染结果落成可直接给 libass 读的 ASS
-- 注意 data 里每行是 event 的 Text，落盘时要补回 Dialogue 头
function M.dump_ass(w, h, data)
    if not o.debug then return end
    local f = io.open(cache_dir .. "/guide.ass", "wb")
    if not f then return end
    local head = string.format(
        "[Script Info]\nScriptType: v4.00+\nPlayResX: %d\nPlayResY: %d\nWrapStyle: 2\n\n" ..
        "[V4+ Styles]\nFormat: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, " ..
        "OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, " ..
        "Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding\n" ..
        "Style: Default,Microsoft YaHei,24,&H00FFFFFF,&H00FFFFFF,&H00000000,&H00000000," ..
        "0,0,0,0,100,100,0,0,1,2,0,7,0,0,0,1\n\n" ..
        "[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n",
        w, h)
    f:write(head)
    for line in (data .. "\n"):gmatch("([^\n]*)\n") do
        f:write("Dialogue: 0,0:00:00.00,9:59:59.99,Default,,0,0,0,," .. line .. "\n")
    end
    f:close()
end

-- 返回：当前节目、下一档；播放空档时 current 为 nil、next 为即将开始的那档
function M.now_next(list)
    if not list then return nil end
    local now = os.time()
    for i = 1, #list do
        local p = list[i]
        if p.e > now then
            if p.s <= now then return p, list[i + 1], i end
            return nil, p, i
        end
    end
end

---------------------------------------------------------------------------
-- 启动
---------------------------------------------------------------------------

local booted = false
local parse_fail = 0   -- 上次解析失败的时间，防止每次换台都再啃一遍几十兆

-- 缓存里一份都没有也是"解析失败"，但那是首次启动，应该交给下载而不是退避
local function parse_cache()
    if load_db() then
        parse_fail = 0
        return true
    end
    parse_fail = M.cache_age() and os.time() or 0
    return false
end

-- 要不要重新下载：缺源也算，但 refresh_hours=0 时只在完全没有缓存时下
local function stale()
    local hours = o.refresh_hours or 0
    if M.missing() then
        return M.cache_age() == nil or hours > 0
    end
    if hours <= 0 then return false end
    -- 文件是新的却解析不出节目（上游发了一份过期数据），别等满 6 小时
    if parse_fail > 0 then return true end
    local age = M.cache_age()
    return not age or age >= hours * 3600
end

-- 没有可用数据时可以被反复调用：每次打开节目单都会试一次，
-- 避免"一次失败就整个会话再也不恢复"；但失败后 10 分钟内不重复干重活
function M.ensure()
    if db then return end
    if busy then return end
    if not booted then
        booted = true
        load_tvg_names()
    end
    if parse_fail > 0 and os.time() - parse_fail < 600 then return end

    -- 有缓存就先解析，哪怕缺一个源；下载完成后再整体覆盖，
    -- 避免"多源里坏了一个就整个节目单空着"
    if not db then parse_cache() end
    if db and not stale() then return end
    if os.time() < next_try then return end

    M.refresh(function(ok)
        if ok and not parse_cache() then
            msg.warn("EPG 解析失败，保留现有数据")
            next_try = os.time() + 600
        end
    end)
end

function M.tick()
    if busy then return end
    if not stale() then return end
    if os.time() < next_try then return end
    M.refresh(function(ok)
        if ok and not parse_cache() then next_try = os.time() + 600 end
    end)
end

return M
