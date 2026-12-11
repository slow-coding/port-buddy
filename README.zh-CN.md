# PortBuddy

macOS 菜单栏小工具：列出**你自己的进程**在监听哪些 TCP 端口、每个端口背后是哪个工程或应用，点两下就把进程终止。不用再敲 `lsof -i :3000` 再 `kill`。

**[English README](README.md)**

<p>
  <img src="docs/panel-dark.png" width="360" alt="深色外观下的面板：一个应用一行，带代价列与合计">
  <img src="docs/panel-confirm.png" width="360" alt="筛到 Google Chrome，聚合行的终止按钮等待第二次点击">
</p>

<p>
  <img src="docs/settings.png" width="330" alt="设置：全局快捷键与开机自启">
</p>

界面跟随系统语言（中文 / 英文）。

## 它做什么

- **罪魁祸首排最上面。** 顺序是**近一小时累计耗电**优先、当前 CPU 第二、内存第三（平分时按名字）：开了一上午吃电池的那个在最上面，刚闪一下的排在下面。面板顶部的 ⇅ 能换成其它任何一种：最省电、运行最久、最近启动、内存最多、端口最多、名字、端口号，每个方向都能倒过来，选过就记住，下次打开还是它。两个都安静的应用不会每 2 秒互换位置。
- **一个应用一行，不是一个端口一行。** 你自己进程的每个监听套接字都收进它所属的应用里 —— `shop-web`、`api`、`Google Chrome` —— 前面带个数（`▸ 4`）。点这个数就展开成每个端口一行，再点一下收回去。取名顺序：进程启动时的工作目录最后一段 → 所在的 `.app` 包名 → 可执行文件名。Chrome 的渲染器、GPU 这些 helper 各自占着套接字，但没人把它们当成不同的东西，所以它们归到同一个 `Google Chrome` 里。
- **按类筛选**。点某一行的名字就把列表筛成那个应用，再点一次那个名字（或在下拉里选**全部**）就取消。下拉里带着每个应用有几个端口。筛选状态在应用运行期间一直保留，重启后回到全部。
- **系统进程完全不列**。ControlCenter、rapportd 这些不提权杀不掉，就不占位置了。
- **耗电 / CPU / 内存：每个应用多少，一共多少。** 每个应用行右边是它近一小时用了多少电（`0.2 Wh`）、此刻占一个核的百分比（`94%`）、常驻内存（`1.9 G`）—— 该应用所有进程加起来；单个端口那行显示的是它自己的运行时长。列表下面的第一行把当前可见的行加起来（耗电、CPU、内存、几个应用几个端口），所以「这两个应用已经用了 3.4 Wh、占着 3.6 GB」这种数字才拿得动刀。
- **整机耗电和电池。** 下面第二行是电源管理控制器报的：整机此刻的功耗（`整机 47 W`）和电池 —— 百分比加上充电功率（`电池 24% · 充电 3.8 W`）、用电池时的放电功率，或者充满时的「已接电源」。来自 AppleSmartBattery 节点的 `PowerTelemetryData` 与 `IOPowerSources`，不要 root、不跑 `powermetrics`。
- **终止**：第一次点击把胶囊点亮成红色「确认」，第二次点击发 `SIGTERM`；第二次点击时按住 ⌥ 发 `SIGKILL`。没有弹窗，3 秒不动自己恢复。在应用行上，信号发给**这个应用的每一个进程** —— 整组一次确认，不用一个端口点两次；只想收拾其中某个端口就先点开这一组。
- **全部终止**：同样两段式，作用于**当前列表里**的每一行 —— 筛了某个应用，就是终止那个应用。
- **已运行时长**在行的 tooltip 里，以及展开后单个端口那行上（`1h2m`、`4m`）。
- **全局快捷键**（齿轮图标，或右键 → 设置）在任何地方都能唤出面板。面板**不抢键盘焦点**：不会把你从正在打字的地方拽出来。设置里还有外观（跟随系统 / 浅色 / 深色）与开机自启。
- **点端口号**复制 `http://localhost:端口`。
- 菜单栏徽标 = 你自己在监听的端口数。

不需要 sudo、没有常驻后台、没有依赖、不联网。

## 安装

需要 macOS 13 以上，以及 Xcode 命令行工具（`xcode-select --install`）。

```sh
git clone https://github.com/slow-coding/port-buddy.git
cd port-buddy
make            # 编译成通用二进制（arm64 + x86_64），落在 build/PortBuddy.app
make install    # 复制到 /Applications 并向 LaunchServices 注册
```

Release 页里的安装包一样用：双击 `PortBuddy-<版本>.dmg`，把 `PortBuddy` 拖进 `/Applications`（也有 `PortBuddy-<版本>.zip`，想解压也行）。应用只做了 ad-hoc 签名、没有公证，从网上下载的副本第一次打开要右键 → 打开。

开机自启：系统设置 → 通用 → 登录项 → 把 PortBuddy 加进去。

## 怎么用

| 操作 | 结果 |
| --- | --- |
| 点菜单栏图标 | 打开面板 |
| 设置里绑的快捷键 | 在 macOS 任意位置唤出同一个面板 |
| 面板顶部的下拉 | 只看某一个应用 |
| 点某一行的名字 | 同样筛选到它；再点一下取消 |
| 点应用前面那个 `▸ 4` | 展开成每个端口一行；再点一下收回 |
| 顶部 ⇅ | 换排序：累计耗电（默认）、运行时长、内存、端口数、名字、端口号，每个都能倒排 |
| **终止** | 点亮，第二次点击给这个应用 / 这一行发 `SIGTERM` |
| 第二次点击时按 ⌥ | 改发 `SIGKILL` |
| **全部终止** | 点亮，第二次点击终止列表里全部 |
| 点端口号 | 复制 `http://localhost:端口` |
| 齿轮图标 / 右键 → 设置 | 外观、快捷键、开机自启 |
| 右键图标 | 刷新 / 设置 / 退出 |
| 面板打开时按 ⌘Q | 退出 |

面板打开时每 2 秒刷新一次，关着时每 5 秒刷新一次（徽标要跟着变）。

## 命令行

```
PortBuddy                        启动菜单栏应用
PortBuddy --json                 每个监听套接字一行 JSON
PortBuddy --kill 3000            终止监听 :3000 的进程
PortBuddy --kill 3000 --force    发 SIGKILL
PortBuddy --kill-group "Google Chrome"          终止这个应用的全部进程
PortBuddy --kill-group "Google Chrome" --dry-run  只列出来不杀
PortBuddy --kill-all --dry-run   只列出「全部终止」会杀掉哪些
PortBuddy --kill-all             终止「我的」全部
PortBuddy --version
```

`--json` 每行一个对象，直接喂给 `jq`；与面板不同，它把系统进程也一并报出来：

```json
{"port":3000,"pid":40042,"name":"website","family":"website","command":"python3.14","argv":"python3 -m http.server 3000","cwd":"/Users/me/demo/website","path":"/opt/homebrew/bin/python3.14","uid":501,"system":false,"started":1795249369,"uptime":280,"memory":104857600,"cpu":12.4,"watts":1.83,"hosts":["127.0.0.1"]}
```

`family` 就是面板聚合用的键（开发服务取工程目录，其它取应用名）；`memory` 是常驻内存字节数；`cpu` 与 `watts` 是 0.4 秒窗口内量出来的速率（速率得有两帧才能算）；`energy` 是面板排序用的那一小时累计值 —— 一次性跑没有历史可减，只有应用里才有数。

## 它不做什么

- **不管 UDP**，只看 TCP 监听。
- **面板不列系统进程**。`--json` 里还有，但它们只能提权才能杀，面板就不显示了。
- **看不到别人的进程**，也不会提权；不属于你的进程列不出来也杀不掉。
- **没有常驻后台服务。** 快捷键走 Carbon 的 `RegisterEventHotKey`，不需要辅助功能权限。
- **没有历史、没有日志、没有统计、不联网。**

## 怎么实现的

- 套接字表来自 `lsof -nP -iTCP -sTCP:LISTEN -Fpcun`，命令行来自 `ps -o pid=,command=`，可执行文件路径、工作目录、启动时刻、常驻内存、累计 CPU 时间来自 `proc_pidpath()` / `proc_pidinfo(PROC_PIDVNODEPATHINFO / PROC_PIDTBSDINFO / PROC_PIDTASKINFO)`，累计能耗来自 `proc_pid_rusage(RUSAGE_INFO_V6)`。
- 耗电列 = 「窗口内最新一次读数 − 窗口内最老的一次读数」，所以应用刚起时是 0，之后才长起来；tooltip 里写着这一行实际覆盖了多久。整机与电池来自 `PowerTelemetryData`（毫瓦，有符号）与 `IOPowerSources`。
- CPU 百分比与瓦数是**两次扫描的差**，不是总量：`2%` 意思是「上次刷新以来占了一个核的 2%」。libproc 的 CPU 时间单位是 mach absolute time 的 tick（苹果芯片 24 MHz，每 tick 41.67 ns），要用 `mach_timebase_info` 换算 —— 当成纳秒读，一个跑满核的进程只会计成 2%。
- 行名取：工作目录最后一段（`…/code/shop-web` → `shop-web`）→ `.app` 包名（`…/Google Chrome.app/…` → `Google Chrome`，`… Helper` 折回它所属的应用）→ 可执行文件名。说不出信息的工作目录（家目录、`/`、临时目录、以及进程自己 `.app` 内部）直接跳过，所以两个工程里的 python 服务仍然是两行，不会都变成 `Python`。
- 筛选按这个名字分组；运行时长与内存都按进程读，同一个 pid 只算一次。
- 终止就是 `kill(pid, SIGTERM)` 或 `SIGKILL`，只对你自己拥有的、且不在 `/System`、`/usr/libexec`、`/usr/sbin`、`/usr/bin` 下的进程生效；一行会把它里面每个不同的 pid 各发一次。

## 开发

```
make bundle   编译出 build/PortBuddy.app
make run      编译并启动
make icon     从 Sources/PortGlyph.swift 重新生成 Resources/AppIcon.icns
make check    扫描器自检（JSON）
make zip      打 build/PortBuddy-<版本>.zip
make dmg      打 build/PortBuddy-<版本>.dmg（app + Applications 快捷方式）
make clean
```

文件：`Sources/PortScanner.swift`（套接字表 → 行）、`Sources/PortPanel.swift`（弹层内容、聚合行、筛选、两段式终止按钮）、`Sources/PortGlyph.swift`（菜单栏与 App 图标共用的图形）、`Sources/AppDelegate.swift`（状态栏、刷新、动作）、`Sources/CLI.swift`、`Sources/L10n.swift`。

面板可以完全不用鼠标来验证，终止按钮就是这么测的：

```
# 打开弹层、真点两次终止按钮、检查套接字消失
python3 -m http.server 8611 &
./build/PortBuddy.app/Contents/MacOS/PortBuddy --selftest-click 8611

# 同一个应用的两个套接字，一次确认全没
(cd /tmp/demo-app && python3 -m http.server 8611 &) ; (cd /tmp/demo-app && python3 -m http.server 8612 &)
./build/PortBuddy.app/Contents/MacOS/PortBuddy --selftest-group demo-app

# 真的走菜单换排序，再核对行是否按那个顺序出来了
./build/PortBuddy.app/Contents/MacOS/PortBuddy --selftest-sort memory-desc
```

设置窗与快捷键同样可以无人值守地验：

```
./build/PortBuddy.app/Contents/MacOS/PortBuddy --settings    # 打开模态设置窗
./build/PortBuddy.app/Contents/MacOS/PortBuddy --hotkey      # 设成 ⌥⌘P 并打印 Carbon 是否接受
```

截图也走同一个门：

```
./build/PortBuddy.app/Contents/MacOS/PortBuddy --show --debug-frame /tmp/f.txt \
    --appearance dark --filter website --expand website --sort memory-desc --arm 3000
# 每 5 秒把弹层窗口 id 追写进 /tmp/f.txt，持续 90 秒
# 把弹层窗口 id 写进 /tmp/f.txt
screencapture -x -l <窗口 id> panel.png
```

## 许可

Apache-2.0，见 [LICENSE](LICENSE)。
