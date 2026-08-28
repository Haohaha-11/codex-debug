<#
.SYNOPSIS
    区分「进程在等待」与「进程在空转」—— 排查挂起类故障的第一步。

.DESCRIPTION
    输出目标进程每个线程的状态与 CPU 占用。

    判读方式：
      * 所有线程 ThreadState = Wait   -> 在等锁 / IO / 网络，查句柄与依赖
      * 单个线程 ThreadState = Running 且 CPU 持续增长
                                      -> 死循环或重试循环，直接上调试器抓栈

    Electron / Chromium 应用中，优先级为 AboveNormal 的线程通常是主 UI 线程。
    如果它恒为 Running，消息循环就不会被泵送，窗口自然出不来。

.EXAMPLE
    .\thread-state.ps1 -ProcessName ChatGPT
    .\thread-state.ps1 -Id 36940
#>
[CmdletBinding(DefaultParameterSetName = 'ByName')]
param(
    [Parameter(ParameterSetName = 'ByName')]  [string] $ProcessName,
    [Parameter(ParameterSetName = 'ById')]    [int]    $Id,
    [int] $Top = 15
)

$procs = if ($PSCmdlet.ParameterSetName -eq 'ById') {
    Get-Process -Id $Id -ErrorAction Stop
} else {
    Get-Process -Name $ProcessName -ErrorAction Stop
}

foreach ($p in $procs) {
    Write-Host ''
    Write-Host ("=== {0}  pid={1}  totalCPU={2}s ===" -f $p.ProcessName, $p.Id, [math]::Round($p.CPU, 1)) -ForegroundColor Cyan

    $threads = Get-CimInstance Win32_Thread -Filter "ProcessHandle='$($p.Id)'" -ErrorAction SilentlyContinue
    if (-not $threads) { Write-Host '  (无法读取线程信息，可能需要管理员权限)'; continue }

    $rows = $threads | ForEach-Object {
        # KernelModeTime / UserModeTime 单位为 100ns
        $cpuSec = ($_.KernelModeTime + $_.UserModeTime) / 1e7
        [pscustomobject]@{
            Tid        = $_.Handle
            State      = $_.ThreadState
            WaitReason = $_.ThreadWaitReason
            Priority   = $_.PriorityBase
            CPUSeconds = [math]::Round($cpuSec, 1)
        }
    } | Sort-Object CPUSeconds -Descending

    $rows | Select-Object -First $Top | Format-Table -AutoSize

    $running = @($rows | Where-Object { $_.State -eq 2 })   # 2 = Running
    $busy    = @($rows | Where-Object { $_.CPUSeconds -gt 10 })

    Write-Host ("  线程总数 {0} | Running {1} | CPU>10s {2}" -f $rows.Count, $running.Count, $busy.Count)
    if ($busy.Count -eq 1 -and $rows.Count -gt 10) {
        Write-Host '  >> 单线程独占 CPU、其余空闲 —— 典型的主线程死循环，建议接调试器抓调用栈。' -ForegroundColor Yellow
    }
}
