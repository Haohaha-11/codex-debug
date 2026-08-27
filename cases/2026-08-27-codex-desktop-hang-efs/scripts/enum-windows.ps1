<#
.SYNOPSIS
    枚举指定进程的所有顶层窗口，输出可见性、位置与样式。

.DESCRIPTION
    用于区分三种「界面打不开」：
      1. 窗口根本没被创建        -> 启动流程在建窗之前就死了
      2. 窗口存在但缺 WS_VISIBLE -> 建窗成功，但主线程没走到 show()
      3. 窗口可见但在屏幕外      -> 位置/多显示器问题

    Electron 主窗口的类名是 Chrome_WidgetWin_0。
    WS_VISIBLE = 0x10000000。

    注意：如果对一个「主线程死循环」的窗口调用 ShowWindow，调用本身会挂起
    ——因为它需要目标线程泵送消息才能返回。挂起本身就是有力证据。

.EXAMPLE
    .\enum-windows.ps1 -ProcessName ChatGPT
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $ProcessName
)

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;

public class WinEnum {
    public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int max);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int max);
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int idx);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }
}
"@

$pids = @{}
Get-Process -Name $ProcessName -ErrorAction Stop | ForEach-Object { $pids[[uint32]$_.Id] = $true }
Write-Host ("目标进程: {0}  ({1} 个 pid)" -f $ProcessName, $pids.Count) -ForegroundColor Cyan
Write-Host ''

# 重要：回调里不能用 Write-Output —— 它不会进入外层管道。累积到集合中，返回后再打印。
$script:rows = New-Object System.Collections.ArrayList

$callback = [WinEnum+EnumProc] {
    param($h, $l)
    $wpid = [uint32]0
    [void][WinEnum]::GetWindowThreadProcessId($h, [ref]$wpid)
    if ($pids.ContainsKey($wpid)) {
        $cls = New-Object Text.StringBuilder 256
        [void][WinEnum]::GetClassName($h, $cls, 256)
        $txt = New-Object Text.StringBuilder 256
        [void][WinEnum]::GetWindowText($h, $txt, 256)

        $r = New-Object WinEnum+RECT
        [void][WinEnum]::GetWindowRect($h, [ref]$r)
        $style = [WinEnum]::GetWindowLong($h, -16)   # GWL_STYLE

        [void]$script:rows.Add([pscustomobject]@{
            Hwnd    = $h
            Pid     = $wpid
            Class   = $cls.ToString()
            Title   = $txt.ToString()
            Visible = [WinEnum]::IsWindowVisible($h)
            Style   = ('0x{0:X8}' -f $style)
            WsVis   = [bool]($style -band 0x10000000)
            Rect    = ('({0},{1})-({2},{3}) {4}x{5}' -f $r.Left, $r.Top, $r.Right, $r.Bottom, ($r.Right - $r.Left), ($r.Bottom - $r.Top))
        })
    }
    return $true
}

[void][WinEnum]::EnumWindows($callback, [IntPtr]::Zero)

if ($script:rows.Count -eq 0) {
    Write-Host '未找到任何顶层窗口 —— 启动流程可能在创建窗口之前就卡住了。' -ForegroundColor Yellow
    exit
}

$script:rows | Format-Table Hwnd, Pid, Class, Visible, WsVis, Style, Rect -AutoSize

$main = $script:rows | Where-Object { $_.Class -eq 'Chrome_WidgetWin_0' }
foreach ($m in $main) {
    if (-not $m.WsVis) {
        Write-Host ''
        Write-Host '>> 主窗口已创建、位置正常，但缺少 WS_VISIBLE。' -ForegroundColor Yellow
        Write-Host '   说明建窗成功而 show() 未被执行 —— 主线程多半卡在启动逻辑里。'
        Write-Host '   下一步: 用 thread-state.ps1 确认线程状态，再接 --inspect 抓调用栈。'
    }
}
