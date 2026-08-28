# codex-debug

> 疑难故障的排查档案 — 记录从症状到根因的完整推理链，而不只是结论。
>
> *A forensic archive of hard-to-diagnose failures — the full reasoning chain from symptom to root cause, not just the fix.*

---

## 这个仓库是什么

大多数「解决方案」类文章只给你最后那条命令。但真正难的从来不是执行修复，而是**在一堆看似合理的假设里找到真正的那个**。

本仓库收录我遇到的、值得完整复盘的故障案例。每个案例都保留：

- **被排除的错误假设**，以及排除它们的依据 — 这部分往往比正确答案更有价值
- **实际使用的取证手段** — 调试器、内核态查询、协议级探针，而非「重装试试」
- **可复现的脚本与命令**，全部脱敏后归档
- **完整的因果链**，从最表层的现象一路推到物理层面的成因

如果你正被某个「找不到任何日志、搜不到任何结果」的问题卡住，这里的**方法**可能比结论更有用。

---

## 案例索引

| 日期 | 案例 | 症状关键词 | 根因层 | 耗时 |
|:---|:---|:---|:---|:---|
| 2026-08-27 | [Codex 桌面版启动即卡死：一路追到 NTFS EFS 加密属性](cases/2026-08-27-codex-desktop-hang-efs/) | 无窗口 · 单核 100% · 日志停在第 2 行 | 文件系统属性 / Windows 版本能力 | ~5h |

> 📌 2026-08-28 更新：该案例在应用升级后**复发**，并推翻了原文中的两条结论 ——
> 根因不是第三方安全软件，而是 **Windows 家庭版不支持 EFS**（本机 39/40 个 MSIX 包都带加密属性）。
> 该根因在本机无法消除，只能绕开。见[附录 C](cases/2026-08-27-codex-desktop-hang-efs/#附录-c2026-08-28-复发--一次被证伪的预测)。

<!-- 新案例请追加到本表，保持倒序 -->

---

## 仓库结构

```
codex-debug/
├── README.md                     # 本文件：索引与方法论
├── TEMPLATE.md                   # 新案例的写作模板
├── tools/
│   └── api-push.py               # github.com 被阻断时的推送兜底（见下）
└── cases/
    └── <YYYY-MM-DD>-<slug>/
        ├── README.md             # 案例正文：时间线 · 证据 · 根因 · 修复
        ├── scripts/              # 可复现的取证与修复脚本
        └── evidence/             # 脱敏后的日志、堆栈、注册表快照
```

命名规范：`<ISO 日期>-<小写连字符 slug>`，slug 描述**现象**而非结论（写案例时你还不知道结论）。

### 关于 `tools/api-push.py`

本仓库的首次提交是在一个 **`github.com:443` 被 TCP 重置、但 `api.github.com` 可达**的网络里完成的 —— `git push` 直接不可用。

`tools/api-push.py` 用 GitHub Git Data API 复现 push：上传 blob → 建 tree → 建 commit → 移动 ref。关键在于它**沿用本地提交对象的 author / committer / 时间戳**，因此远端算出的 commit SHA 与本地逐字节一致，不会产生分叉。

```bash
export GH_TOKEN=...                                   # 不要写进任何文件
git commit -m "..."                                   # 正常提交
python tools/api-push.py <owner> <repo> . main        # 代替 git push
```

> 这本身就是本仓库风格的一个小样本：先测出「api 通、github.com 不通」这个事实，再针对事实构造方案，而不是反复重试同一条失败的路径。

---

## 方法论

这些案例反复验证了同一套流程。按顺序执行，不要跳步：

### 1. 先证伪，再证实

搜索引擎会把你导向「最流行的那个原因」。**流行 ≠ 相关。**

对每个候选假设，先问：*如果它成立，我应该观察到什么？* 然后去验证那个观察，而不是直接套用它的修复方案。在 2026-08-27 的案例里，这一步排除了 8 个看起来都很合理的假设 —— 包括一个官方 issue 里高票的、症状描述几乎一模一样的原因。

### 2. 区分「等待」与「空转」

进程占用 100% CPU 和进程挂起是**两种完全不同的故障**，排查方向相反：

```powershell
# 线程级状态 —— Wait 说明在等锁/IO，Running 说明在死循环
Get-CimInstance Win32_Thread -Filter "ProcessHandle=<PID>" |
  Select-Object Handle, ThreadState, ThreadWaitReason, KernelModeTime, UserModeTime
```

全部线程 `Wait` → 查死锁、句柄、网络。
单线程恒为 `Running` → 是**计算或重试循环**，可以直接上调试器抓栈。

### 3. 让程序自己说出它在哪一行

日志停止的位置只说明「日志之后死了」，信息量极低。Electron / Node 应用可以直接接调试器问：

```bash
YourApp.exe --inspect=9229
curl http://127.0.0.1:9229/json          # 拿 webSocketDebuggerUrl
```

随后通过 CDP 发 `Debugger.pause`，从 `Debugger.paused` 事件里读 `callFrames` —— 精确到函数与行号。
配合 `Debugger.setPauseOnExceptions {"state":"all"}`，连**被 catch 吞掉的异常**都能抓出来。这一步是整个案例的转折点。

### 4. 把失败拉出程序，在最小环境里复现

拿到失败的系统调用后，脱离应用直接调 Win32 API 复现。这一步区分「应用的 bug」与「环境的问题」，并给出**未经任何封装的原始错误码**：

```powershell
[DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
public static extern bool CopyFileW(string src, string dst, bool failIfExists);
# 失败后立刻取错误码
[Runtime.InteropServices.Marshal]::GetLastWin32Error()
```

运行时把错误映射成 `UNKNOWN` / `errno -4094` 这类无信息的值时，**原始 Win32 错误码就是全部答案**。

### 5. 追问「为什么会变成这样」

找到直接原因不等于找到根因。文件带了异常属性 → 谁打上去的？为什么只有这台机器有？
不回答这个问题，故障就会复发。

---

## 通用速查

| 目的 | 命令 |
|:---|:---|
| 线程级 CPU 与状态 | `Get-CimInstance Win32_Thread -Filter "ProcessHandle=<PID>"` |
| 文件属性（含 `Encrypted`） | `(Get-Item -LiteralPath <path> -Force).Attributes` |
| EFS 证书是否存在 | `cipher /y` |
| 运行中的内核过滤驱动 | `fltmc filters`（需管理员） |
| 服务/驱动的加载方式 | `Get-CimInstance Win32_SystemDriver` |
| 谁锁住了这个 DLL | `Get-Process \| % { $_.Modules }` 过滤模块名 |
| MSIX 包真实落盘位置 | `Get-AppxPackage <Name> \| Select InstallLocation` |
| 商店某产品的可用版本 | `displaycatalog.mp.microsoft.com/v7.0/products/<ProductId>` |
| AppX 部署日志 | 事件查看器 → `Microsoft-Windows-AppXDeploymentServer/Operational` |

---

## 关于脚本

`cases/*/scripts/` 下的脚本按「可直接运行」整理，但：

- 涉及注册表与驱动的操作**一律先备份原值**，脚本里保留了这部分逻辑，请勿删除
- 路径已替换为环境变量（`%LOCALAPPDATA%` / `$env:ProgramFiles`），不含任何本机绝对路径
- 运行前请通读。**照抄修改注册表和删除内核驱动是可以把系统搞到进不去的**

> ⚠️ **编码注意**：所有 `.ps1` 均以 **UTF-8 with BOM** 保存，请勿去掉 BOM。
> Windows PowerShell 5.1（`powershell.exe`）会按系统 ANSI 代码页（简中为 GBK）读取
> **无 BOM** 的 UTF-8 脚本，导致中文注释乱码并引发语法错误
> （实测：9 个脚本全部报 `MissingEndParenthesisInExpression`）。
> 加 BOM 后 5.1 与 7+ 都能正确解析 —— 本仓库已全部加上并逐个通过语法校验：
>
> ```powershell
> Get-ChildItem cases\*\scripts\*.ps1 | ForEach-Object {
>   $e = $null
>   [void][Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$null, [ref]$e)
>   '{0,-32} {1}' -f $_.Name, $(if ($e.Count) { 'ERRORS: ' + $e.Count } else { 'OK' })
> }
> ```

---

## 贡献与后续

这是个人排查档案，会持续追加新案例。参照 [`TEMPLATE.md`](TEMPLATE.md) 的结构。

原则：**宁可写清楚一个案例，不要罗列十个结论。**

---

## 免责声明

所有案例来自真实环境，已移除凭据、密钥、主机标识与个人路径。
案例中涉及的第三方软件问题基于当时观察到的行为，不构成对该软件的普遍性结论。
脚本按现状提供，使用者自负风险。
