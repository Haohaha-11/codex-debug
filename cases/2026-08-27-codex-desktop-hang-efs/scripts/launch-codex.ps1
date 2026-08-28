<#
.SYNOPSIS
    Codex 桌面版启动器：自动检测运行时缓存失效并在 1 分钟内重建，然后正常启动。

.DESCRIPTION
    >> 为什么需要这个 <<

    本机是 **Windows 家庭版**，不支持 EFS。而 MSIX 包内的文件带有
    `FILE_ATTRIBUTE_ENCRYPTED` 属性，于是：

        copyFileSync -> CopyFileW -> 试图为目标创建加密副本
                                  -> 家庭版无法获得 EFS 证书
                                  -> Win32 6000 ERROR_ENCRYPTION_FAILED

    应用会退回到同步的 writeFileSync(readFileSync(src))，在 Electron 主线程上
    逐个文件执行 4663 次，实测约 2.6 文件/秒 —— 近 30 分钟窗口不显示、完全无响应。

    这个根因在本机**无法消除**：
      * 家庭版不支持 EFS，永远拿不到证书（`cipher /e` 返回「不支持该请求」）
      * WindowsApps 内的文件由 TrustedInstaller 持有，无权清除该属性
      * 即使能清除，每次应用升级都会重新落盘

    所以本脚本不修根因，而是**让根因不再有机会发作**：抢在应用之前把缓存建好。

    >> 工作方式 <<

      1. 启动应用
      2. 观察是否出现 `.staging-*` 目录
         - 没出现  -> 缓存命中，正常启动，脚本退出
         - 出现了  -> 缓存失效（通常是应用刚升级过）
      3. 从 staging 目录名读出新的缓存哈希，结束应用
      4. 用 ReadAllBytes/WriteAllBytes 直接建缓存（绕开 CopyFileW，实测 66 秒）
      5. 重新启动应用

    因为哈希是从 staging 目录名读出来的，所以**不需要知道应用的哈希算法**，
    以后任何一次升级都能自动适配。

.PARAMETER WaitSeconds
    等待 staging 目录出现的秒数。默认 25。

.EXAMPLE
    pwsh -File launch-codex.ps1

.NOTES
    用 PowerShell 7 (`pwsh`) 运行。Windows PowerShell 5.1 会按 GBK 读取
    无 BOM 的 UTF-8 脚本，中文注释会乱码并导致语法错误。
#>
[CmdletBinding()]
param(
    [string] $PackageName  = 'OpenAI.Codex',
    [int]    $WaitSeconds  = 25,
    [string] $RuntimeRoot  = (Join-Path $env:LOCALAPPDATA 'OpenAI\Codex\runtimes\cua_node')
)

$ErrorActionPreference = 'Stop'

$pkg = Get-AppxPackage $PackageName | Select-Object -First 1
if (-not $pkg) { throw "未找到已安装的包: $PackageName" }
$src    = Join-Path $pkg.InstallLocation 'app\resources\cua_node'
$launch = 'shell:AppsFolder\{0}!App' -f $pkg.PackageFamilyName

Write-Host ("Codex {0}" -f $pkg.Version)

function Get-Staging {
    @(Get-ChildItem -LiteralPath $RuntimeRoot -Directory -Force -Filter '.staging-*' -EA SilentlyContinue)
}
function Stop-App {
    $p = Get-Process ChatGPT -EA SilentlyContinue
    if ($p) { $p | Stop-Process -Force -EA SilentlyContinue; Start-Sleep -Seconds 3 }
}

# 先清掉历史残留，否则会把旧的 staging 误判成「本次刚产生的」
$old = Get-Staging
if ($old.Count) {
    Write-Host ("清理 {0} 个历史 staging 残留…" -f $old.Count)
    Stop-App
    foreach ($s in $old) { Remove-Item -LiteralPath $s.FullName -Recurse -Force -EA SilentlyContinue }
}

Write-Host '启动应用…'
Start-Process $launch

# ---- 观察缓存是否命中 ----
$hash = $null
for ($i = 0; $i -lt $WaitSeconds; $i++) {
    Start-Sleep -Seconds 1
    $s = Get-Staging
    if ($s.Count) { $hash = ($s[0].Name -split '-')[1]; break }
}

if (-not $hash) {
    Write-Host '缓存命中，应用正常启动。' -ForegroundColor Green
    return
}

Write-Host ''
Write-Host ("缓存失效（应用正在解压 -> 哈希 {0}）。接管。" -f $hash) -ForegroundColor Yellow
Write-Host '如果交给应用自己跑，约需 30 分钟且界面全程无响应。'
Write-Host ''

Stop-App
foreach ($s in Get-Staging) { Remove-Item -LiteralPath $s.FullName -Recurse -Force -EA SilentlyContinue }

$dst = Join-Path $RuntimeRoot $hash
if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Recurse -Force -EA SilentlyContinue }

$files = @(Get-ChildItem -LiteralPath $src -Recurse -File -Force)
Write-Host ("复制 {0} 个文件（{1:N1} MB）…" -f $files.Count, (($files | Measure-Object Length -Sum).Sum / 1MB))

$sw = [Diagnostics.Stopwatch]::StartNew()
$n = 0; $bad = 0
$prefix = $src.Length
foreach ($f in $files) {
    $out = Join-Path $dst $f.FullName.Substring($prefix).TrimStart('\')
    $dir = Split-Path -Parent $out
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    try { [IO.File]::WriteAllBytes($out, [IO.File]::ReadAllBytes($f.FullName)); $n++ }
    catch { $bad++; Write-Host ("  [失败] " + $f.Name) -ForegroundColor Red }
    if ($n % 1000 -eq 0) { Write-Host ("  {0}/{1}" -f $n, $files.Count) }
}
$sw.Stop()

$got = @(Get-ChildItem -LiteralPath $dst -Recurse -File -Force)
$ok  = ($got.Count -eq $files.Count) -and ($bad -eq 0) -and
       (($got | Measure-Object Length -Sum).Sum -eq ($files | Measure-Object Length -Sum).Sum)

Write-Host ("完成: {0} 文件, {1} 失败, {2:N1} 秒 —— 校验 {3}" -f `
    $n, $bad, $sw.Elapsed.TotalSeconds, $(if ($ok) { 'MATCH' } else { 'MISMATCH' })) `
    -ForegroundColor $(if ($ok) { 'Green' } else { 'Red' })

if (-not $ok) { throw '缓存校验失败，未重新启动应用。请检查上面的错误。' }

Write-Host '重新启动应用…'
Start-Process $launch
Start-Sleep -Seconds 10
Write-Host ("残留 staging: {0}（应为 0）" -f (Get-Staging).Count)
