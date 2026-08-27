<#
.SYNOPSIS
    获取 CopyFileW 的原始 Win32 错误码。

.DESCRIPTION
    Node / .NET 等运行时会把不认识的 Win32 错误映射成无信息的值
    （例如 libuv 的 errno -4094 / code UNKNOWN）。这个脚本绕开所有封装，
    直接 P/Invoke CopyFileW 并调用 GetLastWin32Error，拿到未经处理的错误号。

    脚本同时做一组对照实验，用于定位失败究竟发生在哪一环：
      1. 读取源文件            -> 排除读权限问题
      2. 在目标目录新建文件    -> 排除写权限问题
      3. CopyFileW 复制        -> 若只有这一步失败，问题在「复制所携带的元数据」

    常见错误码：
      5    ERROR_ACCESS_DENIED
      32   ERROR_SHARING_VIOLATION
      6000 ERROR_ENCRYPTION_FAILED   <- 源文件带 NTFS EFS Encrypted 属性，
                                        但当前用户没有可用的 EFS 证书

.EXAMPLE
    .\copyfile-probe.ps1 -Source "C:\Program Files\WindowsApps\Some.Package\file.dat"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string]   $Source,
    [string[]] $Destinations = @($env:TEMP, $env:USERPROFILE, $env:LOCALAPPDATA)
)

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class Win32Probe {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool CopyFileW(string src, string dst, bool failIfExists);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern IntPtr CreateFileW(string path, uint access, uint share,
        IntPtr sa, uint creation, uint flags, IntPtr template);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool CloseHandle(IntPtr h);
}
"@

if (-not (Test-Path -LiteralPath $Source)) { throw "源文件不存在: $Source" }

$item = Get-Item -LiteralPath $Source -Force
Write-Host "源文件   : $Source"
Write-Host "属性     : $($item.Attributes)"        -ForegroundColor Cyan
Write-Host "大小     : $($item.Length) bytes"
if ($item.Attributes -band [IO.FileAttributes]::Encrypted) {
    Write-Host '>> 源文件带 Encrypted 属性 —— 这是 6000 错误的直接来源' -ForegroundColor Yellow
    Write-Host '   检查当前用户是否有 EFS 证书:  cipher /y'
}
Write-Host ''

# --- 对照 1: 能否读取源文件 ---
try {
    $bytes = [IO.File]::ReadAllBytes($Source)
    Write-Host ("[OK]   读取源文件           -> {0} bytes" -f $bytes.Length) -ForegroundColor Green
} catch {
    Write-Host ("[FAIL] 读取源文件           -> {0}" -f $_.Exception.Message) -ForegroundColor Red
}

foreach ($d in $Destinations) {
    if (-not (Test-Path -LiteralPath $d)) { continue }
    Write-Host ''
    Write-Host "目标目录: $d"

    # --- 对照 2: 能否在目标目录新建文件 ---
    $probe = Join-Path $d ("probe_{0}.tmp" -f $PID)
    $h = [Win32Probe]::CreateFileW($probe, 0x40000000, 0, [IntPtr]::Zero, 2, 0x80, [IntPtr]::Zero)
    if ($h -ne [IntPtr]::new(-1)) {
        [void][Win32Probe]::CloseHandle($h)
        Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
        Write-Host '  [OK]   CreateFileW 新建文件' -ForegroundColor Green
    } else {
        Write-Host ("  [FAIL] CreateFileW 新建文件 -> Win32 {0}" -f [Runtime.InteropServices.Marshal]::GetLastWin32Error()) -ForegroundColor Red
    }

    # --- 对照 3: CopyFileW ---
    $dst = Join-Path $d ("copytest_{0}.tmp" -f $PID)
    Remove-Item -LiteralPath $dst -Force -ErrorAction SilentlyContinue
    if ([Win32Probe]::CopyFileW($Source, $dst, $false)) {
        $a = (Get-Item -LiteralPath $dst -Force).Attributes
        Write-Host ("  [OK]   CopyFileW            -> 目标属性 {0}" -f $a) -ForegroundColor Green
        Remove-Item -LiteralPath $dst -Force -ErrorAction SilentlyContinue
    } else {
        $e = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
        $name = switch ($e) {
            5    { 'ERROR_ACCESS_DENIED' }
            32   { 'ERROR_SHARING_VIOLATION' }
            6000 { 'ERROR_ENCRYPTION_FAILED' }
            default { '' }
        }
        Write-Host ("  [FAIL] CopyFileW            -> Win32 {0} (0x{1:X}) {2}" -f $e, $e, $name) -ForegroundColor Red
    }
}

Write-Host ''
Write-Host '判读: 读取成功 + 新建成功 + 复制失败  =>  问题在复制所携带的元数据（属性 / ACL / 加密标记）' -ForegroundColor Cyan
