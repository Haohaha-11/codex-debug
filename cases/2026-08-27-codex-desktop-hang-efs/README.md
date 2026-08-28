# Codex 桌面版启动即卡死：一路追到 NTFS EFS 加密属性

> **一句话结论**：第三方安全软件给 MSIX 安装包里的 4680 个文件打上了 NTFS EFS `Encrypted` 属性，导致应用启动时解压内置 Node 运行时的 `CopyFileW` 全部返回 `ERROR_ENCRYPTION_FAILED (6000)`；应用的同步兜底逻辑跑在 Electron 主线程上，把消息循环彻底饿死 —— 窗口被创建了，但永远拿不到 `WS_VISIBLE`。

> ### ⚠️ 上面这句结论在次日被部分推翻
>
> 2026-08-28 故障复发。复查发现本机 **39/40 个 MSIX 包**都带 `Encrypted` 属性，
> 包括系统自带包和 360 移除之后才安装的包 —— 所以「360 加密了 Codex」**不是本案的根因**。
>
> 真正的根因是：**本机是 Windows 家庭版，不支持 EFS**，
> 因此永远无法签发证书、`CopyFileW` 永远无法创建加密副本。
> 这一条从第一天起就成立，却直到复发才被检查。
>
> **§1–§7 保留为当时的原始排查记录**（包括那条错误归因），
> 修正过程、证据与最终方案见 **[附录 C](#附录-c2026-08-28-复发--一次被证伪的预测)**。
> 保留错误结论是刻意的：它本身就是本案最重要的教训（见教训 ⑩ ⑪）。

| | |
|:---|:---|
| **发生日期** | 2026-08-27 |
| **系统** | Windows 11 (Build 26200.8875) |
| **应用** | Codex / ChatGPT 桌面版，MSIX `OpenAI.Codex_26.820.9563.0_x64__2p2nqsd0c76g0` |
| **症状** | 双击无任何窗口；单核 100%；应用日志恒定停在第 2 行 |
| **根因层** | 文件系统属性（NTFS EFS）× **Windows 家庭版不支持 EFS** |
| **排查耗时** | 约 5 小时 |
| **关键工具** | Chrome DevTools Protocol · `Win32_Thread` · `CopyFileW` P/Invoke · `EnumWindows` |
| **后续** | 2026-08-28 应用升级后**复发** —— 见 [附录 C](#附录-c2026-08-28-复发--一次被证伪的预测) |

---

## 目录

- [1. 症状](#1-症状)
- [2. 为什么这个问题难](#2-为什么这个问题难)
- [3. 被排除的假设](#3-被排除的假设)
- [4. 取证过程](#4-取证过程)
- [5. 根因链](#5-根因链)
- [6. 修复](#6-修复)
- [7. 经验教训](#7-经验教训)
- [附录 A：完整命令速查](#附录-a完整命令速查)
- [附录 B：为什么应用自带的兜底没救回来](#附录-b为什么应用自带的兜底没救回来)
- [附录 C：2026-08-28 复发 —— 一次被证伪的预测](#附录-c2026-08-28-复发--一次被证伪的预测)

---

## 1. 症状

- 双击图标 / `shell:AppsFolder\...!App` 启动，进程起来了，**但没有任何窗口出现**
- 主进程持续占满一个 CPU 核心，可持续数十分钟不结束
- 应用日志文件每次都**精确地停在同样两行**：

```
info Launching app agentRunId=null allowDebugMenu=false allowDevtools=false
     allowInspectElement=false buildFlavor=prod enableSparkle=false enableUpdater=true
     nodeEnv=undefined packaged=true platform=win32
info Appshot hotkey inactive configured=true enabled=false platform=win32
```

- 从微软商店重装**无效**
- 关键背景：**这台机器以前能正常启动**；同版本在别人的机器上正常

---

## 2. 为什么这个问题难

这个故障踩中了几个典型的排查陷阱：

**① 日志在故障点之前就断了。** 两行日志只能说明「进程启动了，然后死了」，对定位毫无帮助。

**② 事件查看器完全干净。** 没有崩溃记录、没有 WER 报告、没有 AppX 部署错误 —— 因为进程从未崩溃，它只是**永远不返回**。

**③ 症状与一个官方 issue 高度吻合。** 社区里有 issue 描述了几乎一样的现象（HID 设备枚举导致启动挂起），指向 Codex Micro / 设备套件。这个假设极具诱惑力，但**是错的** —— 后文有证伪过程。

**④ 存在一个诱人但无关的差异。** 别人能用的版本号是 `26.826.12353`，本机是 `26.820.9563.0`。「升级到 826 就好了」看起来是显然的答案，实际是**红鲱鱼**。

---

## 3. 被排除的假设

**这一节是本案例最有价值的部分。** 每条都附证伪依据。

| # | 假设 | 证伪依据 |
|:--|:---|:---|
| 1 | **版本过旧**，需升级到 `26.826.12353` | 查询微软 `displaycatalog` 公共 API，覆盖 **CN/US/JP/GB/DE/SG/HK/TW 共 8 个市场**，全部只返回 `26.820.9563.0`。826 不存在于任何商店渠道。结合日志中 `enableSparkle=false platform=win32`（Sparkle 是 macOS 更新器），该版本几乎可以确定是 macOS 或非商店渠道构建 |
| 2 | **HID / 串口设备枚举挂起**（对应社区 issue） | CDP 检查已加载的 native 模块：`HID.node` 与 `serialport` 的 `bindings.node` **从未被加载**，唯一加载的原生模块是 `better_sqlite3.node`。假设不成立 |
| 3 | **商店缓存损坏**（对应另一 issue） | AppX 部署日志完整且干净，无 `0x80073D02` 之类错误，安装流程正常结束 |
| 4 | **操作系统版本被清单门槛拦截** | 包清单 `MinVersion = 10.0.19041`，本机为 26200.8875，远高于门槛 |
| 5 | **`config.toml` 配置错误**（第三方 API 端点） | 移除后重启，症状完全不变 |
| 6 | **Electron 状态文件损坏** | `.codex-global-state.json` 共 21 个键，逐一做数值异常扫描 → **0 处异常**；备份后整体删除测试，症状完全不变 |
| 7 | **SQLite 数据库损坏** | 对全部 7 个数据库执行 `PRAGMA integrity_check` → **全部返回 `ok`** |
| 8 | **窗口被移到屏幕外** | `EnumWindows` + `GetWindowRect` 实测：窗口位于 `(156,156)-(1009,646)`，完全在屏幕内，样式 `0x06CF0000` 正常，**唯独缺少 `WS_VISIBLE (0x10000000)`** |
| 9 | **`MAX_PATH` 260 字符限制** | 一度启用 `LongPathsEnabled` 尝试修复 —— **这是一次错误的修复**。实际失败路径仅约 180 字符。后被「异常断点」证据推翻 |

> 💡 第 9 条值得单独说：它是一次基于**推测**而非**证据**的修复。无害，但无效。真正的转折点是下一节的第 3 步 —— 停止猜测，让程序自己报告异常。

---

## 4. 取证过程

### 步骤 1 — 区分「卡住」与「空转」

先确定进程是在等待还是在计算。这决定后续方向：

```powershell
Get-CimInstance Win32_Thread -Filter "ProcessHandle=36940" |
  Select-Object Handle, ThreadState, ThreadWaitReason, UserModeTime
```

结果：

- **51 个线程中 50 个空闲**
- **线程 34864：累计 1253.8 秒 CPU，`ThreadState = Running`，从不进入 `Wait`，优先级 `AboveNormal`**

`AboveNormal` 是 Electron 主 UI 线程的特征。持续 `Running` 意味着**这不是死锁、不是 IO 等待、不是数据库锁**，而是一个纯粹的 CPU 循环。

> **这一步排除了整整一类假设**（死锁 / 网络超时 / 句柄泄漏），并把目标锁定为「主线程上的循环」。

### 步骤 2 — 确认窗口存在但未显示

```powershell
# EnumWindows + GetWindowLong + GetWindowRect（完整脚本见 scripts/enum-windows.ps1）
Chrome_WidgetWin_0  rect=(156,156)-(1009,646)  853x490  style=0x06CF0000  vis=False
```

窗口**已创建、位置正常、样式正常**，只是没有 `WS_VISIBLE`。

进一步佐证：对该窗口调用 `ShowWindow(SW_SHOW)` —— **调用本身挂起了 120 秒**。

`ShowWindow` 需要目标线程处理消息才能返回。它挂起，直接证明**主线程的消息循环从未被泵送**。这与步骤 1 的「主线程在死循环」完全吻合。

### 步骤 3 — 让程序自报家门（转折点）

不再猜测。直接开调试端口：

```bash
ChatGPT.exe --inspect=9229
curl http://127.0.0.1:9229/json     # → webSocketDebuggerUrl
```

通过 CDP 发送 `Debugger.enable` + `Debugger.pause`，从 `Debugger.paused` 事件读取 `callFrames`：

```
WP → $P → tF → gF → (anonymous)
     → rF → rF → rF → ... (17 层自递归)
     → nF
     → copyFileSync          ← 就是这里
```

用 `Debugger.getScriptSource` 取回压缩后的源码（`.vite/build/src-*.js`），再用 `Runtime.getProperties` 读局部变量，得到真实路径：

- **源**：`<包目录>\app\resources\cua_node\...`
- **目标**：`%LOCALAPPDATA%\OpenAI\Codex\runtimes\cua_node\.staging-<hash>-<rand>\...`

原来应用启动时要把**内置的 Node 运行时（一棵 pnpm 依赖树）从只读的 MSIX 包里解压出来**，而且用的是**全同步** API：`readdirSync` / `mkdirSync` / `copyFileSync`，全部跑在主线程上。

### 步骤 4 — 抓住被吞掉的异常

栈告诉我们卡在哪，但没说**为什么**。异常被 `try/catch` 吞了。于是打开全异常断点：

```js
await send('Debugger.setPauseOnExceptions', { state: 'all' })
```

捕获到真实错误：

```
Error: UNKNOWN: unknown error, copyfile
  errno   : -4094
  code    : UNKNOWN
  syscall : copyfile
```

`-4094` 是 libuv 的 `UV_UNKNOWN` —— 意思是「Node 不认识这个 Win32 错误码」。**信息在映射过程中丢失了。** 必须绕开 Node 才能拿到原始错误。

### 步骤 5 — 脱离应用，最小复现

直接 P/Invoke 调用 Win32 API：

```powershell
[DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
public static extern bool CopyFileW(string src, string dst, bool failIfExists);
```

测试矩阵：**6 个源文件 × 3 个目标目录**（`%TEMP%` / 用户目录 / `%LOCALAPPDATA%`）

```
[FAIL] 全部 18 种组合 -> Win32 6000 (0x1770)  「无法加密指定的文件」
[OK]   同一目标目录下用 CreateFileW 新建文件  -> 成功
[OK]   用 File.ReadAllBytes 读取源文件        -> 成功（2674 字节）
```

**`ERROR_ENCRYPTION_FAILED (6000)`** —— 这就是被 Node 抹成 `UNKNOWN` 的那个码。

注意这组对照的意义：**读源文件没问题、在目标目录建新文件也没问题，唯独「复制」失败** —— 说明问题既不在读权限，也不在写权限，而在复制这个操作本身要携带的**某种元数据**。

### 步骤 6 — 找到那个元数据

```powershell
(Get-Item -LiteralPath $src -Force).Attributes
# → Archive, Encrypted        ← 找到了
```

范围确认：

```powershell
$f = Get-ChildItem <包>\app\resources\cua_node -Recurse -File -Force
$f.Count                                                              # 4680
($f | ? { $_.Attributes -band [IO.FileAttributes]::Encrypted }).Count  # 4680  ← 全部
```

**包里 4680 个文件、318.9 MB，无一例外全部带 `Encrypted` 属性。**

而关键的一点：

```powershell
cipher /y      # 查询当前用户的 EFS 证书
# → 无任何输出：该用户根本没有 EFS 证书
```

`CopyFileW` 默认会尝试保留源文件的加密属性，即为目标文件创建一份加密副本 —— 但系统里**没有可用的 EFS 密钥**，于是返回 6000。

### 步骤 7 — 归因

加密**不是从父目录继承的**：

```
<包父目录>\WindowsApps                    : Hidden, Directory          ← 无 Encrypted
<包目录>\OpenAI.Codex_...                 : Directory, ReparsePoint    ← 无 Encrypted
<包目录>\OpenAI.Codex_...\app             : Directory, Archive, Encrypted   ← 有
```

父目录干净、子内容全加密 → **是安装完成之后，被某个程序递归加密的。**

排查运行中的进程与驱动：

```
proc: 360tray · ZhuDongFangYu · safesvr
drv : 360FsFlt        (mini-filter 文件过滤驱动)
drv : 360Box64        (mini-filter)
drv : 360AntiSteal    ← "360Safe Anti Steal File Service"（反窃密文件保护）
drv : 360AntiHijack · 360AntiAttack · 360netmon · 360Sensor
```

**360安全卫士**，其「反窃密 / 文件保护」组件正是给文件批量打加密属性的典型行为。

> 补充证据：用户此前认为已经卸载了 360，实际上它**仍在完整运行**。「以为卸了但没卸」本身也是排查中要警惕的信息偏差 —— 应当核实而非采信。

---

## 5. 根因链

```
360安全卫士「反窃密」组件
        │
        ▼
递归给 MSIX 包内 4680 个文件打上 NTFS EFS `Encrypted` 属性
        │
        ▼
应用启动 → 解压内置 Node 运行时（cua_node，199.7MB / 4663 文件）
        │
        ▼
copyFileSync → CopyFileW 尝试保留加密属性
        │
        ▼
当前用户无 EFS 证书 → ERROR_ENCRYPTION_FAILED (6000)
        │
        ▼
Node 无法映射该错误码 → errno -4094 / code UNKNOWN
        │
        ▼
应用兜底：writeFileSync(readFileSync(src)) —— 同步、逐文件、主线程
        │
        ▼
4663 次「失败的 CopyFileW + V8 抛异常 + 全量同步读写」占满主线程
        │
        ▼
消息循环从未泵送 → 窗口创建但无 WS_VISIBLE → 界面不出现，单核 100%
        │
        ▼
用户等不及杀进程 → 遗留一个 .staging-* 目录 → 累积 72 个 → 下次启动重来
```

**这条链解释了全部反常现象：**

| 现象 | 解释 |
|:---|:---|
| 以前能正常启动 | 加密属性是后来才被打上的 |
| 重装无效 | MSIX「重装」只是重新注册，**不会重新落盘**，文件还是那批加密的 |
| 别人的电脑正常 | 他们的包没被安全软件加密 |
| 版本差异 | 无关。红鲱鱼 |
| 读得到但复制不了 | 读不涉及加密属性；复制要携带它 |
| 没有崩溃日志 | 进程从未崩溃，只是永不返回 |

---

## 6. 修复

### 6.1 让应用先恢复可用

清除累积的 72 个残留 staging 目录，然后**让解压过程完整跑完、中途不要杀进程**：

```powershell
# 清理残留（完整脚本见 scripts/purge-staging.ps1）
Get-ChildItem "$env:LOCALAPPDATA\OpenAI\Codex\runtimes\cua_node" -Directory -Filter ".staging-*" |
  Remove-Item -Recurse -Force
```

耗时约 **545 秒 CPU**（因为每个文件都走慢速兜底路径）。跑完后运行时被缓存到
`runtimes\cua_node\<hash>\`，**后续启动直接命中缓存、不再复制**，秒开。

验证成功的标志：

```
日志行数         2 → 32+
关键字段         rendererWindowVisible=true  rendererWindowFocused=true
staging 目录数   0
```

### 6.2 根治：移除安全软件

360 的自我保护会拦截自己的卸载程序（`uninst.exe` 返回 `Access is denied`，且进程路径不可读）。

**处理顺序很重要**：

1. **先禁用、不要删除。** 把全部 360 服务与驱动的 `Start` 改为 `4`（禁用），**并备份原值**
   → [`scripts/disable-360-services.ps1`](scripts/disable-360-services.ps1)
2. **重启。** 驱动不加载，自我保护随之失效
3. **跑官方卸载程序。** 让它正确反注册内核驱动
4. **再清残留**：孤儿服务键、`.sys` 文件、COM/shell 扩展注册项、目录
   → [`scripts/cleanup-360-residue.ps1`](scripts/cleanup-360-residue.ps1)

> ⚠️ **绝对不要跳过第 1~3 步直接删驱动文件。** 保留一个 `Start=0`（Boot）或 `Start=1`（System）的驱动注册键、而文件已被删除，是把 Windows 搞到无法引导的经典方式。

清理结果：

```
360 进程                : 0
360 服务/驱动注册键     : 0
system32\drivers\*.sys : 0
COM / shell 扩展        : 32 个 CLSID + 1 个图标覆盖处理器已移除
```

### 6.3 一个必须诚实说明的点

**卸载 360 不会自动清除已经打在文件上的 `Encrypted` 属性。** 实测验证：

```
360 完全移除后重新测试 CopyFileW
→ 仍然 Win32 6000
```

属性是**静态标记**，卸载施加者并不会撤销它。

但这**已不再构成威胁**，原因有二：

1. 运行时已完整缓存，启动路径**不再触碰**那些加密文件
2. 文件过滤驱动已从内核移除，实测**新建文件不再被打加密标记** → 应用下次升级时，商店落盘的新版本文件天然干净，问题自行消失

因此**没有必要**冒险执行 `Remove-AppxPackage` + 重装。如果确实想彻底清除，正确做法是完整卸载（`Remove-AppxPackage`，而**不是**在商店点「重装」）后重新安装。

---

## 7. 经验教训

**① 运行时的错误映射会销毁信息。**
`errno -4094 / UNKNOWN` 等于什么都没说。看到 `UNKNOWN` 就该意识到：**原始错误码在下一层，必须绕过运行时去拿。** 一次 `CopyFileW` P/Invoke 就把 5 小时的谜题变成了一个具体的错误号。

**② 全异常断点是被吞异常的唯一解法。**
`Debugger.setPauseOnExceptions {state:'all'}` 能抓住所有被 `try/catch` 静默处理的异常。在「有兜底逻辑」的代码里，这往往是唯一的可见性来源。

**③ `Running` 与 `Wait` 是排查的第一个分岔口。**
在读任何日志之前先看线程状态。它一次就能砍掉半棵假设树。

**④ 症状匹配 ≠ 根因匹配。**
社区 issue 的现象描述可以一模一样而成因完全不同。**永远要验证该假设的必要前提**（本例：那个模块到底有没有被加载？）。

**⑤ 对照实验比单点测试信息量大得多。**
「读成功 + 建新文件成功 + 复制失败」这组对照，直接把问题锁死在「复制所携带的元数据」上。任何单独一项测试都做不到。

**⑥ 用户报告的状态需要核实。**
「我已经卸载 360 了」「我已经关掉自我保护了」「我已经重启了」—— 三条都与实测不符（进程仍在跑、注册表无变化、开机时间未变）。**核实成本极低，采信代价极高。**

**⑦ 记录错误的修复。**
本案例中启用 `LongPathsEnabled` 是基于推测的无效修复。把它记下来，是为了标记那个**方法论转折点**：从猜测转向取证。

---

## 附录 A：完整命令速查

```powershell
# ── 进程是在等待还是在空转 ──────────────────────────────
Get-CimInstance Win32_Thread -Filter "ProcessHandle=<PID>" |
  Select Handle, ThreadState, ThreadWaitReason, UserModeTime |
  Sort UserModeTime -Descending

# ── 文件属性 / EFS ─────────────────────────────────────
(Get-Item -LiteralPath <path> -Force).Attributes     # 看 Encrypted
cipher /y                                            # 当前用户 EFS 证书
cipher /c <path>                                     # 文件的加密详情
$f = Get-ChildItem <dir> -Recurse -File -Force
($f | ? { $_.Attributes -band [IO.FileAttributes]::Encrypted }).Count

# ── 内核过滤驱动 ───────────────────────────────────────
fltmc filters                                        # 需管理员
Get-CimInstance Win32_SystemDriver | ? State -eq Running

# ── MSIX 包 ────────────────────────────────────────────
Get-AppxPackage OpenAI.Codex | Select Name, Version, InstallLocation
Start-Process "shell:AppsFolder\<PackageFamilyName>!App"
Get-AppxPackage OpenAI.Codex | Remove-AppxPackage     # 真正的卸载

# ── 商店可用版本（公共 API，无需登录）──────────────────
# https://displaycatalog.mp.microsoft.com/v7.0/products/<ProductId>
#   ?languages=zh-CN&market=CN

# ── Electron / Node 调试 ───────────────────────────────
YourApp.exe --inspect=9229
curl http://127.0.0.1:9229/json
#   → Debugger.enable / Debugger.pause / Debugger.paused
#   → Debugger.setPauseOnExceptions {"state":"all"}
#   → Debugger.getScriptSource / Runtime.getProperties
```

---

## 附录 B：为什么应用自带的兜底没救回来

有意思的是，**OpenAI 明确预见到了这个错误**。反编译出的启动代码：

```js
function nF(e, t) {
  try {
    (0, c.copyFileSync)(e, t)
  } catch (n) {
    if (!(n instanceof Error) || !(`errno` in n) ||
        n.errno !== 6e3 && (n.errno !== -4094 || !(`code` in n) || n.code !== `UNKNOWN`))
      throw n;
    (0, c.writeFileSync)(t, (0, c.readFileSync)(e))    // ← 兜底
  }
}

function rF(e, t) {                                    // 递归遍历目录
  (0, c.mkdirSync)(t, { recursive: !0 });
  for (let n of (0, c.readdirSync)(e, { withFileTypes: !0 })) {
    let r = (0, i.join)(e, n.name), a = (0, i.join)(t, n.name);
    if (n.isDirectory()) { rF(r, a); continue }
    nF(r, a)
  }
}
```

注意 **`6e3` 就是 `6000`** —— 正是 `ERROR_ENCRYPTION_FAILED`。他们不但预见到了，还专门为 `-4094 / UNKNOWN` 这个 Node 映射后的变体加了判断。

**兜底逻辑本身是正确的，问题在于它的代价：**

- 全部使用**同步 API**
- 跑在 **Electron 主线程**（即 UI 线程）上
- 对 **4663 个文件 / 199.7 MB** 逐个执行「失败的 CopyFileW → V8 抛异常 → 全量同步读 → 全量同步写」

结果就是**功能上能成功，交互上等于死机**。等它跑完需要约 9 分钟满载 CPU，期间不渲染任何窗口、不响应任何输入 —— 任何正常用户都会在此之前杀掉进程，而每次杀进程都会遗留一个 staging 目录、让下一次启动从头再来。

> **可改进之处**：这类解压逻辑应当放在 worker 线程或子进程中，并向用户显示进度。一个「正在准备运行时…」的进度条，就能把这个故障从「应用完全打不开」降级为「首次启动较慢」。

---

## 附录 C：2026-08-28 复发 —— 一次被证伪的预测

修复后第二天，故障**完全复发**。这一节记录复发原因，以及 §6.3 里哪一条预测错了。

### 复发现象

与首次完全一致：无窗口、单核 100%、`.staging-*` 目录再次堆积（半小时内 14 个）。

### 取证

| 检查项 | 结果 |
|:---|:---|
| 已安装版本 | **`26.825.3734.0`**（原为 `26.820.9563.0`，且安装盘从 `D:` 变为 `C:`） |
| 包安装时间 | 2026-08-28 12:56 —— **在 360 被移除之后** |
| 缓存目录 | 只有旧版的 `57937f104cca4dc5`；新版需要 `759ccb73c5d75f83` |
| 新包加密情况 | **4680 / 4680 全部带 `Encrypted`** |
| `CopyFileW` 实测 | 仍然 **Win32 6000** |
| 360 是否复活 | 否 —— 0 进程、0 服务键、安装目录不存在 |
| 新建文件是否被加密 | **否**（`%TEMP%` / `%LOCALAPPDATA%` 实测均为 `Archive`，干净） |

### 复发链

```
应用自动升级 26.820.9563.0 -> 26.825.3734.0
        │
        ▼
运行时缓存目录名是**版本相关的哈希** -> 57937f10… 失效
        │
        ▼
新包同样带 Encrypted 属性 -> 重新走一遍失败的 CopyFileW + 同步兜底
        │
        ▼
主线程再次被饿死 -> 完全相同的症状
```

### §6.3 里被证伪的那句话

原文写的是：

> 文件过滤驱动已从内核移除，实测**新建文件不再被打加密标记** → 应用下次升级时，商店落盘的新版本文件天然干净，问题自行消失

**前半句是对的，后半句是错的。** 新建文件确实不再被加密（复发时重新实测，仍然干净），
但 2026-08-28 12:56 落盘的新版本包**依然是全量加密的**。

进一步取证：

```
> cipher /c manifest.json
 Listing ...\app\resources\cua_node\
 New files added to this directory will be encrypted.      <- 目录级加密标志

E manifest.json
  Compatibility Level:
    Application Protected                                  <- 非标准 EFS 输出
                                                           <- 且没有 "Users who can decrypt this file" 段
```

也就是说：**文件带 `Encrypted` 属性，但没有任何可解密用户 / 密钥材料** ——
这解释了为什么内容可以被明文读出（`ReadAllBytes` 成功），而 `CopyFileW` 却失败：
复制要为目标建立加密副本，需要一张证书，而本机没有。

至于**新包为什么会带上这个属性**，尚未定论。最可能的解释是 MSIX 增量升级
从上一版（已被加密的）包继承了该属性，但**这一点没有被证明**，此处不下结论。

### 复发时采用的修复

不再等应用自己跑完（实测 **2.6 文件/秒 ≈ 30 分钟**），而是**自己把缓存建好**：

用 `ReadAllBytes` / `WriteAllBytes` 直接读写，完全绕开 `CopyFileW` ——
既没有那次注定失败的系统调用，也没有 V8 抛异常的开销，更不占用 UI 线程。

→ [`scripts/prebuild-runtime-cache.ps1`](scripts/prebuild-runtime-cache.ps1)

```
复制 4680 个文件 / 318.9 MB
用时 66.3 秒，0 失败
文件数 4680 -> 4680      MATCH
字节数 334373982 -> 同   MATCH
缓存中加密文件数 0        CLEAN
```

启动后：`.staging-*` 数量 0，主窗口 `1280x815 @ (214,102)` 可见，
10 秒内 CPU 增量 **0.00 秒**（空闲，健康）。

**对比：应用自身路径约 30 分钟，本脚本 66 秒。**

### 追加的经验教训

### 「能不能彻底修复？」—— 不能，而且原因很具体

复发后追问了一步：为什么这台机器**永远**拿不到 EFS 证书？答案让整个案例的性质变了。

**关键对照：加密的不只是 Codex。**

```
扫描本机 40 个 MSIX 包的安装目录属性
-> 39 / 40 带 Encrypted
   包括 Microsoft.AccountsControl / BioEnrollment / CredDialogHost 等系统自带包，
   也包括 2026-08-28 13:07（360 移除之后）才装上的第三方包
```

所以**这不是 360 针对 Codex 干的**，也不是 MSIX 升级继承 ——
本机 `WindowsApps` 下的包内容基本都带这个属性。真正异常的不是「文件被加密」，
而是**这个账户无法创建加密文件**。

于是查 EFS 本身：

| 检查项 | 结果 |
|:---|:---|
| `NtfsDisableEncryption` | `0`（未禁用） |
| `EfsConfiguration` 策略 | 未设置 |
| `cipher /y` | 无证书 |
| 个人证书存储中的 EFS 证书 | 无 |
| **`cipher /e` 实测加密一个文件** | **失败：「不支持该请求」** |
| **系统版本** | **Windows 11 家庭版（SKU 99）** |

**Windows 家庭版不支持 EFS。** 这是版本级别的功能阉割，不是配置问题：

- 永远无法签发 EFS 证书 → `CopyFileW` 永远无法为目标创建加密副本 → 永远返回 6000
- 尝试清除包内文件的 `Encrypted` 属性 → **拒绝访问**（TrustedInstaller 持有 ACL）
- 包目录不可写 → 无法就地改写
- 即便能改，**每次应用升级都会重新落盘**

也就是说，根因在这台机器上**无法消除**。三条路各自被堵死：

| 思路 | 为什么不行 |
|:---|:---|
| 给账户签发 EFS 证书，让 `CopyFileW` 成功 | 家庭版不支持 EFS，`cipher /e` 直接报「不支持该请求」 |
| 清除包内文件的 `Encrypted` 属性 | WindowsApps 由 TrustedInstaller 持有，拒绝访问；且升级后重置 |
| 卸载重装应用 | 新落盘的包同样带该属性（39/40 的对照已经说明这不是 Codex 独有） |

> 这也顺带解释了「别人的机器为什么正常」：**大概率是专业版**。
> 专业版上 EFS 可用，`CopyFileW` 会按需自动签发证书并成功，
> 整条兜底路径根本不会被触发。原文 §3 假设 1 把差异归到版本号上，方向就错了 ——
> 真正的差异是 **Windows 版本（家庭版 / 专业版）**，不是应用版本。

### 那就换个目标：让它不再有机会发作

既然根因动不了，就**抢在应用之前把缓存建好**，让那条慢路径永远没有执行的机会。

→ [`scripts/launch-codex.ps1`](scripts/launch-codex.ps1)

```
1. 启动应用
2. 观察是否出现 .staging-* 目录
     没出现 -> 缓存命中，正常启动，退出
     出现了 -> 缓存失效（通常是刚升级过）
3. 从 staging 目录名读出新哈希，结束应用
4. 绕开 CopyFileW 直接建缓存（66 秒）
5. 重新启动
```

关键设计：**哈希是从 staging 目录名里读出来的，不需要知道应用的哈希算法。**
所以以后任何一次升级都能自动适配，不用改脚本。

配套的 [`scripts/install-launcher.ps1`](scripts/install-launcher.ps1) 把它装成
一个全局命令 `codex-start`（放进默认就在 PATH 上的
`%LOCALAPPDATA%\Microsoft\WindowsApps\`）和一个桌面快捷方式，
以后就用它启动，不要再用开始菜单里的原图标。

> **踩坑记录（与仓库里 .ps1 的坑正好相反）**：
> 这个 `.cmd` 里最初写了中文 `REM` 注释，结果 `cmd.exe` 直接报
> 「系统找不到指定的路径。」——`cmd.exe` 按系统 OEM 代码页（简中 936）读 `.cmd`，
> UTF-8 的中文字节被按 936 解析后产生了破坏语法的序列。
>
> 于是同一个仓库里有两条相反的编码规则：
>
> | 文件类型 | 规则 | 原因 |
> |:---|:---|:---|
> | `.ps1` | **必须带 UTF-8 BOM** | PowerShell 5.1 对无 BOM 的 UTF-8 按 GBK 解析 |
> | `.cmd` | **必须纯 ASCII** | `cmd.exe` 压根不读 UTF-8，且 BOM 也救不了 |

实测（缓存命中路径）：

```
Codex 26.825.3734.0
启动应用…
缓存命中，应用正常启动。
-> 可见主窗口 1 个，10 秒内 CPU 增量 0.00 秒
```

**真正的修复属于上游**：这段解压逻辑应当放到 worker 线程或子进程，
并且在调用时使用 `CopyFileEx` + `COPY_FILE_ALLOW_DECRYPTED_DESTINATION`
（该标志正是用来解决「源加密但目标无法加密」这一情况的）。
只要加上这个标志，家庭版上的整条故障链就不存在了。

### 追加的经验教训

**⑧ 「缓存修复」的有效期等于缓存键的有效期。**
把结果缓存起来绕过一个坏掉的路径，只在缓存键不变时有效。
这里的键是版本哈希，所以修复的寿命恰好是「到下次升级为止」。
**记录修复时应当一并记录它的失效条件。**

**⑨ 对未来的预测要和已验证的事实分开写。**
§6.3 里「新建文件不再被加密」是**实测**，「下次升级就会干净」是**推断**。
两者被写在同一个论断里，导致一条未经验证的推断获得了实测数据的可信度。
复发时错的只是推断那一半。

**⑩ 找到一个能解释现象的原因，不等于找到了唯一的原因。**
首次排查把「文件被加密」归因到 360，证据链是成立的（时间点、驱动名、行为特征都吻合）。
但复发时的对照扫描显示：**39/40 个 MSIX 包都带该属性，包括系统自带包**。
360 或许确实做过加密，但它**不是**本机故障的必要条件 ——
真正的必要条件是「家庭版没有 EFS」，这一条从头到尾都成立，却一直没被检查。
**当一个假设能解释现象时，仍然要问：没有它，现象是否依然成立？**

**⑪ 先确认平台能力，再排查平台行为。**
「当前用户有没有 EFS 证书」问了，「这个 Windows 版本**支不支持** EFS」没问。
前者是状态，后者是能力 —— **能力问题会让所有基于状态的修复方案全部失效**。
一条 `cipher /e` 测试（5 秒）本可以在第一天就把方向从「谁加密了文件」
转到「为什么这台机器不能加密文件」。

---

## 相关文件

| 路径 | 说明 |
|:---|:---|
| [`scripts/thread-state.ps1`](scripts/thread-state.ps1) | 线程级 CPU 与状态诊断 |
| [`scripts/enum-windows.ps1`](scripts/enum-windows.ps1) | 枚举进程窗口与可见性 |
| [`scripts/copyfile-probe.ps1`](scripts/copyfile-probe.ps1) | `CopyFileW` 原始错误码探针 |
| [`scripts/efs-scan.ps1`](scripts/efs-scan.ps1) | EFS 加密属性范围扫描 |
| [`scripts/cdp-stack.mjs`](scripts/cdp-stack.mjs) | CDP 抓取调用栈 |
| [`scripts/cdp-exceptions.mjs`](scripts/cdp-exceptions.mjs) | CDP 全异常断点 |
| [`scripts/purge-staging.ps1`](scripts/purge-staging.ps1) | 清理残留 staging 目录 |
| [`scripts/prebuild-runtime-cache.ps1`](scripts/prebuild-runtime-cache.ps1) | 绕过 `CopyFileW` 预建运行时缓存（66 秒 vs 30 分钟） |
| [`scripts/launch-codex.ps1`](scripts/launch-codex.ps1) | **推荐日常使用**：自动检测缓存失效并重建后启动 |
| [`scripts/install-launcher.ps1`](scripts/install-launcher.ps1) | 把上面那个装成全局命令 `codex-start` + 桌面快捷方式 |
| [`scripts/disable-360-services.ps1`](scripts/disable-360-services.ps1) | 禁用安全软件服务（含备份） |
| [`scripts/cleanup-360-residue.ps1`](scripts/cleanup-360-residue.ps1) | 清理卸载残留 |
| [`evidence/`](evidence/) | 脱敏后的日志与快照 |
