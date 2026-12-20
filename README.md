<p align="center">
  <img src="assets/cover-hero-v2.jpg" alt="Kindle Reading HUD Cover" width="100%" />
</p>

<h1 align="center">Kindle Reading HUD</h1>

<p align="center">
  <strong>越狱 Kindle 原生阅读页 · 纯本地实时阅读时长浮层插件</strong><br/>
  保留 Kindle 原生阅读器，在页脚正中以 GL16 锐利墨水屏字体实时显示「今日累计 · 本次阅读」时长
</p>

<p align="center">
  <img alt="License: MIT" src="https://img.shields.io/badge/License-MIT-black.svg" />
  <img alt="Kindle Tested" src="https://img.shields.io/badge/Tested-KPW4%20%2F%20FW%205.18.1%20(armhf)-333333.svg" />
  <img alt="Zero Network" src="https://img.shields.io/badge/Offline-100%25%20Local-555555.svg" />
  <a href="#sponsor"><img alt="请作者喝杯咖啡" src="https://img.shields.io/badge/%E8%AF%B7%E4%BD%9C%E8%80%85%E5%96%9D%E6%9D%AF%E5%92%96%E5%95%A1-Sponsor-FFDD00?style=flat&logo=buymeacoffee&logoColor=FFDD00&labelColor=222222" /></a>
</p>

<p align="center">
  <strong>简体中文</strong> · <a href="README_EN.md">English</a>
</p>

---

## 效果预览

<p align="center">
  <img src="assets/kindle-preview.jpg" alt="Kindle Reading HUD Preview" width="460" />
</p>

- **显示位置**：精准落在原生阅读页最底部页脚行正中（与左下角阅读进度、右下角 `38%` 齐平），**白底按当前实际字宽动态占用**（`padding=VERTICAL`），不遮挡正文，也不遮挡 KPW5/KPW6 等机型左下角较长的「整书剩余时间」。
- **渲染质量**：采用 `FBInk` 的 **`GL16` 16 级灰度无全屏黑闪波形**；中文系统自动选用华文黑体（`STHeitiBold.ttf`，`23px`），英文系统自动切换为 Kindle 原生 **`Amazon-Ember-Bold.ttf`**（`27px`）与英文文案/提示，风格完全融入原生 UI。
- **自动避让**：基于 X11 顶层 `MapState=IsViewable` 窗口 Z-order 精准判定，点开顶部菜单、Aa 字体设置、查词弹窗、退回书库或锁屏时**立即停止绘制，零界面穿透**。

---

## 核心特性

| 能力 | 说明 |
|---|---|
| **中英文自动跟随系统** | 默认 `HUD_LANG="auto"`，自动读取 Kindle 系统语言（`/var/local/system/locale` → LIPC → framework prefs）：中文系统显示 `今日 1h 26m · 本次 32m`（华文黑体 `23px` + 中文启停提示），英文系统自动切换为 `Today 1h 26m · Session 32m`（`Amazon-Ember-Bold` `27px` + 英文启停提示），并支持在 `config.conf` 手动固定语言、字体、字号、文案标签与垂直基线。 |
| **跨固件 / 多机型自适应** | 纯 POSIX Shell 零 ABI 冲突（兼容 `armel` 与 `5.16.3+ kindlehf`）；自动多路径探测 `fbink`、优先适配 MTK 新机型 `/dev/input/touch` 与 i2c/能力位兜底、按 `167/212/300 PPI` 自动分档缩放字号与底栏高度；Upstart 安装针对 5.18~5.20 增加 inotify 注册轮询，启动日志自动记录固件号与运行参数便于排障。 |
| **保留原生阅读器** | 不替换亚马逊原生阅读器，纯轻量后台守护进程，零侵入系统 UI。 |
| **双模数据源（自动无缝切换）** | ① **联用模式（推荐）**：检测到 `/mnt/us/reading-time/reading-time.tsv`（[kindle-reading-records-enhanced](https://github.com/L-1116/kindle-reading-records-enhanced)）时，自动**只读**汇总今日基准并在内存中实时递增（消除 90 秒持久化延迟，上游每次 flush 自动对齐零漂移）；<br>② **独立兜底模式**：未安装上游统计插件时，自动使用独立本地文件 `/mnt/us/reading-hud/daily.tsv` 记录今日阅读时长，开箱即用。 |
| **独立「本次阅读」计时** | 短暂翻菜单、查词或短暂离屏暂停不清零；锁屏/退书库超过 **10 分钟**（可配置）自动重置本次会话；跨午夜 `00:00` 自动归零今日累计。 |
| **无操作自动暂停** | 连续 **5 分钟**（可配置）无触摸翻页自动暂停计时，防止看书睡着导致时长虚涨；下次翻页自动恢复。 |
| **触摸直驱快速恢复** | 直接监听触摸屏事件节点（`/dev/input/event*`），翻页后约 **0.35~0.45 秒**自动恢复显示；不翻页时仅在分钟跳变时局部刷新。 |
| **点击底栏就地隐藏/恢复** | 阅读页**直接轻点底栏正中文字**即可就地隐藏或恢复浮层（竖屏与横屏均支持，精准避让左下角原生进度；隐藏期间后台继续计时不断档）。 |
| **横竖屏 & 夜间模式自适应** | 切横竖屏时自动重算底栏坐标并在原生重排后稳定补画，无需重进书页；原生夜间模式通过 EPDC 硬件反色自动呈现黑底白字；支持 `hud-ctl.sh diag` 输出完整运行诊断并落盘 `reading-hud/diag.txt`。 |
| **休眠友好 & 低开销省电** | 锁屏时立即关闭触摸监听并通过 `lipc-wait-event` 阻塞挂起（0% CPU）；阅读期采用 2 秒节拍、分钟未变零重复格式化/宽度估算、上游变更 `stat` 秒级检测与节流、无孤儿 `dd` 进程的触摸监听自愈；高频运行态均在 `/tmp/reading-hud/` 保护 eMMC 闪存。 |
| **防错与单调保护** | 内置当日单调高水位（永不倒退、今日永不小于当日本次）、独立写盘失败自动保留待存标记重试、无触摸设备自动降级禁用空闲暂停、USB 重挂载守卫、`0..86400s` 合法范围熔断与 Upstart 安装/卸载严格校验。 |
| **支持 Upstart 开机自启** | 提供一键书库脚本安装 `/etc/upstart/reading-hud.conf`（`start on framework_ready`），重启 Kindle 后自动运行；异常时 `trap` 保证根分区自动恢复只读 `mntroot ro`。 |

---

## 环境与前置要求

安装前请确认你的 Kindle 满足以下全部条件：

1. **已完成越狱**（需具备 root 执行环境与 `mntroot` / `/sbin/initctl`）。
2. **具备脚本启动入口**（二选一）：
   - **SH Integration（推荐）**：支持直接在书库点击 `/mnt/us/documents/*.sh` 运行（如 WinterBreak / AdBreak / Monolithic `jb.sh` 默认自带）；
   - 或已安装 **KUAL**（本插件同时提供 `extensions/reading-hud/menu.json`）。
3. **已内置 `FBInk` 可执行文件**：插件会自动探测 `PATH`、`/mnt/us/libkh/bin/fbink`、`/mnt/us/linkss/bin/fbink`、`/mnt/us/extensions/MRInstaller/bin/*/fbink`、`/mnt/us/koreader/fbink` 等常见路径（亦可在 `config.conf` 中通过 `FBINK_PATH` 手动指定）。
4. **具备系统命令行工具**：`lipc-get-prop`、`lipc-wait-event`、`xwininfo`、`/usr/bin/awk`（Kindle 原生系统自带）。
5. **（可选）联用统计插件**：如需月历热力图、单书封面统计与历史汇总，可先安装 [L-1116/kindle-reading-records-enhanced](https://github.com/L-1116/kindle-reading-records-enhanced)，本插件会自动只读其 `/mnt/us/reading-time/reading-time.tsv` 联用，无需任何额外配置。

### 已实机验收环境

| 机型 | 固件版本 | ABI | 越狱与启动方式 | 状态 |
|---|---|---|---|---|
| **Kindle Paperwhite 4（10 代）** | `5.18.1` | `kindlehf` (`armv7l`) | `Monolithic jb.sh` + `sh_integration` | ✅ 完整实机验收（含开机自启 & 联用模式） |

> 其他机型（如 KPW5/6、Oasis、Scribe）分辨率与页脚像素高度不同：水平方向已默认采用动态字宽遮挡（`HUD_PADDING="VERTICAL"`，不遮挡左下角剩余时间），如需微调字号或垂直高度，可修改 `/mnt/us/reading-hud/config.conf` 中的 `FONT_PX`、`BOT_H`、`BOT_BOTTOM_MARGIN`。

---

## 安装教程

### 方式一：下载 Release 压缩包手动安装（通用）

1. 前往本仓库 **Releases** 页面下载最新版压缩包（如 `kindle-reading-hud-v1.3.0.zip`）并解压。
2. 用数据线将 Kindle 连接到电脑，将解压得到的以下内容复制到 Kindle 根目录（即 `/mnt/us/`）：
   - `extensions/reading-hud/` → 复制到 Kindle `extensions/reading-hud/`
   - `reading-hud/config.conf` → 复制到 Kindle `reading-hud/config.conf`（升级时如已有自定义配置可跳过覆盖）
   - `documents/reading-hud-start.sh`、`reading-hud-stop.sh`、`reading-hud-install-autostart.sh` → 复制到 Kindle `documents/`
3. **安全弹出** Kindle 并拔线，等待几秒书库刷新出脚本条目。

### 方式二：macOS 一键部署脚本

连接 Kindle（挂载在 `/Volumes/Kindle`）后，在仓库根目录执行：

```sh
# 首次安装（包含开机自启安装入口）
INSTALL_AUTOSTART_ENTRY=1 sh deploy.sh /Volumes/Kindle

# 日常升级（自动保留已有 config.conf 与 daily.tsv）
sh deploy.sh /Volumes/Kindle
```

---

## 启用与开机自启

1. **安装开机自启（推荐，只需点一次）**：  
   在 Kindle 书库点击 **`Reading HUD - AutoStart (安装开机自启)`**（白屏闪一下自动回书库），底部提示 **`开机自启：已安装并运行`** / **`HUD AutoStart: OK & RUNNING`** 即表示 `/etc/upstart/reading-hud.conf` 写入并启动成功。  
   > 安装完成后即可在电脑上删除 `documents/reading-hud-install-autostart.sh`，以后每次重启 Kindle 都会自动后台运行（系统切换中英文重启框架时也会自动重新加载对应语言与字体）。
2. **日常手动启停与隐藏**：  
   - 书库点击 **`Reading HUD - Start (开启浮层)`** 或 **`Reading HUD - Stop (停止浮层)`**（已自动对接 `initctl`，手动停止后不会被 Upstart 自动拉起）。  
   - 阅读页**轻点底部正中 HUD 文字**即可就地隐藏或恢复显示（竖屏/横屏均支持，隐藏期间后台继续计时）。
3. **打开任意一本书阅读**：底栏正中即自动显示 `今日 xxm · 本次 xxm`（英文系统下自动显示 `Today xxm · Session xxm`）。
4. **运行诊断（可选）**：在终端执行 `/bin/sh /mnt/us/extensions/reading-hud/bin/hud-ctl.sh diag`，将输出当前状态并保存至 `/mnt/us/reading-hud/diag.txt`。

---

## 个性化配置

将 Kindle 连上电脑，用任意文本编辑器打开 `/Volumes/Kindle/reading-hud/config.conf` 修改参数，安全弹出后在书库重新点一次 **`阅读时长浮层-开启`** 即可生效：

```sh
# 显示语言：auto（自动跟随 Kindle 系统语言）/ zh / en
HUD_LANG="auto"
# 阅读页轻点底栏正中文字隐藏/显示（1=开启，0=关闭）
TAP_FOOTER_HIDE=1

# 字体与字号（FONT_PATH / FONT_PX 留空则按系统语言自动选择中/英文字体与字号）
FONT_PATH=""
FONT_PATH_ZH="/usr/java/lib/fonts/STHeitiBold.ttf"
FONT_PATH_EN="/usr/java/lib/fonts/Amazon-Ember-Bold.ttf"
FONT_PX=""
FONT_PX_ZH=""
FONT_PX_EN=""

# 文案标签（可按喜好缩短，如把 Session 改为 Now / Sess）
LABEL_TODAY_ZH="今日"
LABEL_SESSION_ZH="本次"
LABEL_TODAY_EN="Today"
LABEL_SESSION_EN="Session"

# 底部页脚区域（留空按屏幕 DPI 档位与中英文基线自动适配：300 PPI 中文 bm=8、英文 bm=6）
BOT_H=""
BOT_BOTTOM_MARGIN=""
BOT_BOTTOM_MARGIN_ZH=""
BOT_BOTTOM_MARGIN_EN=""

# 白底遮挡策略：VERTICAL（默认，仅按当前文字实际宽度动态铺白底）/ BOTH / NONE
HUD_PADDING="VERTICAL"

# 左右安全边界（仅作防换行外框，padding=VERTICAL 下不会向外铺白底）
SIDE_MARGIN=120

# 刷新波形：GL16（16级灰度锐利不闪黑，推荐）/ DU（极速黑白）/ AUTO
WAVEFORM="GL16"

# 翻页触摸后等待原生阅读器刷完的延迟（微秒，默认 260000 = 260ms）
PAGE_TURN_DELAY_US=260000

# 上游数据文件路径（存在时自动只读联用，不存在时切独立本地计时）
UPSTREAM_TSV="/mnt/us/reading-time/reading-time.tsv"

# 连续无触摸操作多少秒后自动暂停计时（默认 300 = 5 分钟；0 为关闭）
IDLE_PAUSE_SEC=300

# 锁屏或退出阅读超过多少秒后重置“本次阅读”时长（默认 600 = 10 分钟）
SESSION_RESET_SEC=600
```

---

## 常见问题

### 搭配蓝牙翻页器（如萝卜兔 / KHP + KBM）安装后翻页器无响应？

两个插件本身不冲突。出现无响应通常是连接电脑拷贝插件时（USB 存储模式会临时卸载 `/mnt/us`）或安装 Upstart 开机自启后，蓝牙翻页器的后台服务掉线所致：

- **解决方法**：安装/更新本插件或启用开机自启后，**重启一次 Kindle**（可先点击 `Reading HUD - Stop` 再重启），两个插件即可同时正常工作。
- **使用提示**：若蓝牙翻页器不经过物理触摸屏节点，连续 5 分钟不碰屏幕可能触发空闲自动暂停；如发现计时停止，可在 `config.conf` 中将 `IDLE_PAUSE_SEC=0` 关闭空闲暂停。

---

## 彻底卸载

1. 在书库点击 **`阅读时长浮层-停止`**；
2. 如安装过开机自启，可在 KUAL 中点击 `Reading HUD -> Remove AutoStart (Upstart)`，或在终端执行 `/bin/sh /mnt/us/extensions/reading-hud/bin/hud-ctl.sh uninstall-autostart` 移除 `/etc/upstart/reading-hud.conf`；
3. 连接电脑删除 Kindle 里的：
   - `extensions/reading-hud/`
   - `reading-hud/`
   - `documents/reading-hud-*.sh`

---

## 目录结构

```text
kindle-reading-hud/
├── assets/                                # README 宣传封面与效果图
├── deploy.sh                              # macOS 一键校验与部署脚本
├── package-release.sh                     # 打包 Release ZIP 脚本
├── tests/
│   └── run-tests.sh                       # 本地 POSIX sh 自动化回归测试套件
├── LICENSE                                # MIT License
├── README.md                              # 中文说明文档
├── README_EN.md                           # English documentation
└── src/
    ├── documents/
    │   ├── reading-hud-start.sh           # 书库入口：开启浮层
    │   ├── reading-hud-stop.sh            # 书库入口：停止浮层
    │   └── reading-hud-install-autostart.sh # 书库入口：安装 Upstart 开机自启
    ├── extensions/reading-hud/
    │   ├── config.xml                     # KUAL 扩展定义
    │   ├── menu.json                      # KUAL 菜单配置
    │   └── bin/
    │       ├── hud-lib.sh                 # 配置、双模只读数据源、Z-order/横竖屏判断与 FBInk 渲染
    │       ├── hud-daemon.sh              # 触摸直驱守护进程、单调计时、点击隐藏与休眠挂起
    │       └── hud-ctl.sh                 # 启停、隐藏/显示、运行诊断与 Upstart 管理
    └── reading-hud/
        └── config.conf                    # 用户可调默认配置文件
```

---

## 开源协议与合规说明

- 本仓库所有代码均为 **100% 独立原创编写**，采用 [MIT License](LICENSE) 开源。
- **关于外部依赖与致谢**：
  - 屏幕绘制调用 Kindle 设备端已安装的 [NiLuJe/FBInk](https://github.com/NiLuJe/FBInk)（GPL-3.0）命令行工具，本仓库不打包、不分发 FBInk 二进制。
  - 与 [L-1116/kindle-reading-records-enhanced](https://github.com/L-1116/kindle-reading-records-enhanced) 仅在运行期**单向只读**其本地公开 TSV 数据文件（`/mnt/us/reading-time/reading-time.tsv`），**不包含、不复制、不修改其任何源码或安装包**。

---

<a id="sponsor"></a>

## 请作者喝杯咖啡 ☕

本项目完全免费、纯本地开源。如果这个小插件让你的 Kindle 更好用，欢迎点个 **Star** 支持，也可以扫码请我喝杯咖啡～

<p align="center">
  <img src="assets/sponsor-wechat.jpg" alt="微信赞赏码" height="220" />
  &nbsp;&nbsp;&nbsp;&nbsp;
  <img src="assets/sponsor-alipay.jpg" alt="支付宝收款码" height="220" />
</p>
<p align="center">
  <sub>微信赞赏（左） · 支付宝（右）</sub>
</p>
