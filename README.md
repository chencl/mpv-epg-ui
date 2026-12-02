# epg_ui —— mpv 直播节目单

给 `IPTV-bj-telecom.m3u` 这类 IPTV 直播源补上 EPG：右上角浮层 + 全屏节目单。

直播 TS 里没有 EIT，m3u 头部的 `x-tvg-url` / `tvg-*` 会被 mpv 丢弃，所以脚本自己下载
外部 XMLTV、按频道名匹配，再用 `osd-overlay` 画出来。

## 按键

| 键 | 作用 |
| :-- | :-- |
| `e` | 右上角浮层：台名 / 当前节目 / 时间进度 / 下一档。常驻显示，再按一次关闭 |
| `TAB` | 节目单（左频道列表 + 右节目单），再按一次、`Esc` 或 `Backspace` 关闭 |
| `↑` `↓` | 节目单里选频道，右侧实时跟着换 |
| `←` `→` | 在右侧节目单里前后移动选中行（只看，不切台） |
| `PgUp` `PgDn` | 频道列表翻页 |
| `Enter` | 切到选中频道并关闭节目单 |
| `Home` | 回头看"正在播"那一档 |

鼠标：

| 操作 | 作用 |
| :-- | :-- |
| 左键点频道 | 只选中（右侧跟着换，不打断当前播放） |
| 左键双击频道 | 切到该台并关闭节目单 |
| 左键点节目行 | 只选中，不动播放 |
| 滚轮在左栏 | 翻频道（不切台） |
| 滚轮在右栏 | 翻节目 |
| 左键点面板外 | 关闭节目单 |

换台后浮层会自动弹 8 秒（`show_on_load`）。节目单打开期间按键只影响节目单，关闭即释放，
不会占用 mpv 的其他键位。

## 安装

整个 `scripts/epg_ui/` 目录放进 `portable_config/scripts/`，mpv 启动自动加载，不需要改 `mpv.conf`。

```
portable_config/
├─ scripts/epg_ui/
│  ├─ main.lua     入口：读配置、绑键、派发事件
│  ├─ core.lua     数据：下载/解压 XMLTV、解析、频道名匹配、节目查询
│  ├─ panel.lua    右上角浮层
│  ├─ guide.lua    全屏节目单
│  └─ ui.lua       ASS 绘制小工具（矩形/文字/宽度估算）
└─ _cache/epg/
   ├─ epg1.xml   第 1 个源（myEPG）的缓存
   ├─ epg2.xml   第 2 个源（mymigu）的缓存
   └─ epg3.xml   第 3 个源（zsdc）的缓存
```

缓存文件和 `sources` 的**位置**一一对应，都可以随时删，下次启动会重下。旧的单源缓存 `epg.xml`
会在首次升级时自动改名为 `epg1.xml`，之后不再读写。**改过 `sources` 的顺序或删掉某个源之后，
要把 `_cache/epg/` 下的 `epgN.xml` 一起删掉**，否则旧文件会按位置被当成新源的数据。

## 配置

默认值写在 `core.lua` / `main.lua` 顶部的 `o` 表里。要改就在 `portable_config/script-opts.conf`
里追加（本配置体系用的是 `script-opts-append`）：

```conf
script-opts-append = epg_ui-key=e
script-opts-append = epg_ui-guide_key=TAB
script-opts-append = epg_ui-duration=8
script-opts-append = epg_ui-refresh_sec=20
script-opts-append = epg_ui-font_size=26
script-opts-append = epg_ui-margin=30
script-opts-append = epg_ui-refresh_hours=6
script-opts-append = epg_ui-url=https://gitee.com/mytv-android/myEPG/raw/master/output/epg.gz
script-opts-append = epg_ui-sources=https://gitee.com/mytv-android/myEPG/raw/master/output/epg.gz|https://gitee.com/mytv-android/mymigu/raw/main/epg.xml.gz|https://epg.zsdc.eu.org/t.xml.gz
script-opts-append = epg_ui-m3u_path=../IPTV-bj-telecom.m3u
script-opts-append = epg_ui-debug=no
```

多个源用 `|` 分隔。**不要写逗号**：`script-opts-append` 会把逗号原样留在值里，于是
`url1,url2` 变成一条非法地址（日志会提示"源地址不合法，已忽略"）；如果改用
`--script-opts=` 传参，逗号还会把后面的选项全部截断。

| 选项 | 默认 | 说明 |
| :-- | :-- | :-- |
| `key` | `e` | 浮层开关键 |
| `guide_key` | `TAB` | 节目单开关键 |
| `duration` | `8` | 浮层自动隐藏秒数，0 = 不自动隐藏 |
| `refresh_sec` | `20` | 进度刷新间隔 |
| `show_on_load` | `yes` | 换台时是否自动弹浮层 |
| `font_size` | `26` | 浮层字号（节目单按窗口高度自适应，不吃这个值） |
| `margin` | `30` | 浮层距右上角边距 |
| `bg_alpha` | `138` | 节目单面板透明度 0~255，越大越透明（138 ≈ 46% 不透明；200 ≈ 22%） |
| `refresh_hours` | `6` | 节目单缓存有效期，超时才重新下载；`0` = 不按时间刷新（首次仍会下载一次） |
| `url` | myEPG 的 `epg.gz` | 单源回退，`sources` 全部非法时才用 |
| `sources` | myEPG + mymigu + zsdc | XMLTV 源列表，`\|` 分隔；每个源独立下载、独立缓存 |
| `m3u_path` | `../IPTV-bj-telecom.m3u` | 播放列表路径，用来取 `tvg-name` 提高匹配率 |
| `cache_dir` | 空 = `<配置目录>/_cache/epg` | 缓存目录 |
| `debug` | `no` | 打日志，并把节目单渲染结果 dump 到 `_cache/epg/guide.ass` |

不想用默认键，也可以在自己的 `input.conf` 里绑 script-message：

```conf
Ctrl+t  script-message epg_guide
Ctrl+t  script-message epg_guide 117    # 可选参数：直接定位到第 117 个频道
```

## 数据与匹配

- 源：默认三个（`sources`）。`myEPG` 约 22MB 解压后、1500+ 频道，央视频道最全；
  `zsdc` 5.3MB / 118 频道，卫视和地方台最全；`mymigu` 0.7MB / 127 频道，数据常滞后。
  三个源的频道名归一化后进同一套索引，同名频道合成一组
- 合并：同一组里先挑"能覆盖当前时刻、且最后一条节目结束最晚"的那份当主源，
  其余源的节目**只补主源没有覆盖的时段**，再按 `(开始时间, 标题)` 去重。
  这样两个源都覆盖同一时段时不会出现两行重复节目，也不会选中停更那份
- 下载：脚本自带的 Lua 没有 HTTP/gzip，走 `subprocess` 调 PowerShell 的
  `Invoke-WebRequest` + `GZipStream`，后台异步，不阻塞播放；每个源单独落盘，
  一个源 404/报错时其余源照常更新；失败源保留旧缓存，并从失败起退避 10 分钟再试
  （否则源永久 404 时会每 20 秒重下 22MB）
- 匹配：`播放列表标题` 和 `tvg-name` 各查一次 XMLTV 的 `id` + `display-name`，
  两边都做名字归一化（去空格/全角空格、去 `-·_（）()`、`＋→+`、转小写、
  剥离 `高清/超清` 等清晰度后缀、CCTV 系剥离"综合/财经/体育赛事"等栏目后缀，
  "中文国际"单独处理以区分欧洲/美洲版）；纯数字的频道 id 不参与名字匹配，
  避免不同源里 `id="1"` 这种撞号串台
- 结果：实测前 70 个频道里 68 个有节目单（央视、卫视、地方台都有）；剩下的是上游
  确实没有的台（4K超清等），节目单里显示"EPG 里没有这个频道"，频道号右侧标一个 `·`

## 设计说明

**信息架构**：一块居中卡片，占屏宽约 60%、屏高约 82%，四周留出直播画面。左栏是
"看什么"（频道，稳定不变），右栏是"什么时候播"（选中频道的节目，随时间变化）。
左栏占卡片宽度 26%，右栏 74%——先用最小面积把信息放全，再谈美观。

**透明度**：不要全屏蒙版。面板底色默认约 46% 不透明（`epg_ui-bg_alpha=138`，数值越大越透明），
选中行 66% 不透明，文字靠 1px 黑色描边 + 1px 投影保证在亮画面上也能读。
实测面板叠纯白时合成色约 `#707073`，白字对比 ≈4.8:1。

**自适应**：字号系数按窗口高 `h/720` 缩放（0.85～3.2），4K 下不会被截断成"小字卡片"；
窗口高 < 620px 时进紧凑模式——去掉频道序号列、压紧行高，把宽度让给台名。

**交互模型**：不用 Tab 切换焦点。↑↓ 永远管左栏，←→ 永远管右栏，Enter 永远等于"切台"。
鼠标是等价的第二套：单击只选中（右侧跟着换），双击才切台，滚轮只翻不切，点面板外关闭。

**视觉层级**（按注意力排序）：

1. 选中行：蓝色底 + 左侧 3px 亮条
2. 正在播：绿色时间 + "正在播 xx%" + 底部细进度条
3. 即将播：正常白字
4. 已播完：灰字（保留上下文，不隐藏）
5. 跨天：该行右侧显示日期（`12-02 周三`），省掉一整行分隔符

**状态覆盖**：加载中（`节目单加载中…`）、源全部不可用（`EPG 源不可用，稍后自动重试`）、
部分源失败（`部分 EPG 源不可用`）、上游数据过期（`EPG 数据已过期，等待源更新`）、
无此频道、该频道暂无节目数据、列表为空、数据刷新后已打开的面板立即重绘。

**性能**：XML 只在启动、缓存过期、解析失败重试时解析（约 0.8s，主线程），
之后是纯内存查表；失败源会退避 10 分钟，不会反复重解析或重下载 22MB。
节目单每次重绘约 60~90 个 ASS 事件，按键无延迟。

## 排错

- 一直"节目单加载中…"：看日志里有没有 `EPG 下载完成`，没有就是网络/PowerShell 被拦
- 显示"EPG 源不可用"：所有源都没下成功，看日志里 `EPG 有 N 个源失败` 后面的原因
- 显示"EPG 数据已过期"：文件下载成功但节目都在时间窗口外，等上游更新，10 分钟后自动重试
- 显示"EPG 无此频道"：该台 EPG 源里确实没有，可加源或加映射表
- 排版怪：开 `debug=yes` 后打开节目单，会生成 `_cache/epg/guide.ass`，
  可直接用 `ffmpeg -f lavfi -i color=c=0x222222:s=1920x1080 -vf subtitles=guide.ass` 出图看

## 运行截图
![alt text](a-1.png)
