# evidence/ — 脱敏后的取证快照

本目录保存排查过程中的关键输出，用于支撑主文档中的每一条结论。

**脱敏规则**（所有文件均已应用）：

| 原始内容 | 替换为 |
|:---|:---|
| 用户名 / 用户目录 | `<USER>` / `%USERPROFILE%` |
| 包安装绝对路径 | `<PKG>` |
| 机器 SID | `<SID>` |
| API Key / Token / 端点 | 整体移除 |

内容本身（错误码、属性位、线程状态、计数）**未作任何修改**。

| 文件 | 对应章节 |
|:---|:---|
| [`01-thread-state.txt`](01-thread-state.txt) | §4 步骤 1 —— 单线程独占 CPU |
| [`02-window-enum.txt`](02-window-enum.txt) | §4 步骤 2 —— 窗口存在但无 `WS_VISIBLE` |
| [`03-cdp-callstack.txt`](03-cdp-callstack.txt) | §4 步骤 3 —— 递归 `copyFileSync` |
| [`04-cdp-exception.txt`](04-cdp-exception.txt) | §4 步骤 4 —— 被吞掉的 `UNKNOWN` |
| [`05-copyfile-probe.txt`](05-copyfile-probe.txt) | §4 步骤 5 —— Win32 6000 与对照实验 |
| [`06-efs-scan.txt`](06-efs-scan.txt) | §4 步骤 6~7 —— 4680/4680 全加密，父目录干净 |
| [`07-security-drivers.txt`](07-security-drivers.txt) | §4 步骤 7 —— 归因到 360 反窃密驱动 |
| [`08-store-catalog.txt`](08-store-catalog.txt) | §3 假设 1 —— 8 个市场均无 826 版本 |
| [`09-after-fix.txt`](09-after-fix.txt) | §6.1 —— 修复后的成功日志 |
