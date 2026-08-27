<#
.SYNOPSIS
    扫描 NTFS EFS 加密属性的分布范围，并判断加密是「继承」还是「被递归施加」。

.DESCRIPTION
    关键判读逻辑：
      * 父目录带 Encrypted、子内容也带  -> 属性继承，正常的 EFS 用法
      * 父目录不带、子内容全部带        -> 有程序在安装完成之后递归加密了这棵树
                                          （典型来源：安全软件的「文件保护 / 反窃密」组件）

    同时检查当前用户是否持有 EFS 证书。若没有证书却存在加密文件，
    任何 CopyFileW 都会失败并返回 ERROR_ENCRYPTION_FAILED (6000)。

.EXAMPLE
    .\efs-scan.ps1 -Path "C:\Program Files\WindowsApps\Some.Package"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Path,
    [switch] $ShowFiles
)

function Get-Attr($p) {
    if (-not (Test-Path -LiteralPath $p)) { return '<不存在>' }
    try { (Get-Item -LiteralPath $p -Force -ErrorAction Stop).Attributes }
    catch { '<拒绝访问>' }
}

Write-Host '=== 1. 祖先链上的属性（找加密的继承来源）===' -ForegroundColor Cyan
$chain = @()
$cur = (Resolve-Path -LiteralPath $Path).Path
while ($cur) {
    $chain = , $cur + $chain
    $parent = Split-Path $cur -Parent
    if ($parent -eq $cur -or [string]::IsNullOrEmpty($parent)) { break }
    $cur = $parent
}
foreach ($c in $chain) {
    $a = Get-Attr $c
    $flag = if ("$a" -match 'Encrypted') { '  <== Encrypted' } else { '' }
    Write-Host ("  {0,-70} {1}{2}" -f $c, $a, $flag)
}

Write-Host ''
Write-Host '=== 2. 目标树内的加密文件统计 ===' -ForegroundColor Cyan
$files = Get-ChildItem -LiteralPath $Path -Recurse -File -Force -ErrorAction SilentlyContinue
$enc   = @($files | Where-Object { $_.Attributes -band [IO.FileAttributes]::Encrypted })
$mb    = if ($files) { [math]::Round(($files | Measure-Object Length -Sum).Sum / 1MB, 1) } else { 0 }

Write-Host ("  文件总数   : {0}" -f $files.Count)
Write-Host ("  已加密     : {0}" -f $enc.Count) -ForegroundColor $(if ($enc.Count) { 'Yellow' } else { 'Green' })
Write-Host ("  合计大小   : {0} MB" -f $mb)

if ($ShowFiles -and $enc.Count) {
    Write-Host ''
    $enc | Select-Object -First 20 | ForEach-Object { Write-Host ("    " + $_.FullName) }
    if ($enc.Count -gt 20) { Write-Host ("    ... 另有 {0} 个" -f ($enc.Count - 20)) }
}

Write-Host ''
Write-Host '=== 3. 当前用户的 EFS 证书 ===' -ForegroundColor Cyan
$y = cmd /c 'cipher /y' 2>&1
if ([string]::IsNullOrWhiteSpace(($y -join '').Trim())) {
    Write-Host '  无 EFS 证书' -ForegroundColor Yellow
    if ($enc.Count) {
        Write-Host '  >> 存在加密文件但没有 EFS 密钥：所有 CopyFileW 都会返回 6000' -ForegroundColor Red
    }
} else { $y | ForEach-Object { Write-Host ("  " + $_) } }

Write-Host ''
Write-Host '=== 4. 新建文件是否仍被加密（判断是否仍在实时施加）===' -ForegroundColor Cyan
foreach ($d in @($env:TEMP, [IO.Path]::GetPathRoot($Path))) {
    $t = Join-Path $d ("efstest_{0}.txt" -f $PID)
    try {
        Set-Content -LiteralPath $t -Value 'test' -ErrorAction Stop
        $a = (Get-Item -LiteralPath $t -Force).Attributes
        $verdict = if ("$a" -match 'Encrypted') { '仍在实时加密！' } else { 'OK（不再加密）' }
        Write-Host ("  {0,-40} -> {1}   {2}" -f $d, $a, $verdict)
        Remove-Item -LiteralPath $t -Force -ErrorAction SilentlyContinue
    } catch { Write-Host ("  {0,-40} -> 无法写入" -f $d) }
}

Write-Host ''
Write-Host '=== 结论 ===' -ForegroundColor Cyan
$parentEnc = "$(Get-Attr (Split-Path $Path -Parent))" -match 'Encrypted'
if ($enc.Count -and -not $parentEnc) {
    Write-Host '  父目录未加密而子内容全部加密 => 是被程序递归施加的，不是继承。' -ForegroundColor Yellow
    Write-Host '  排查方向: fltmc filters / Win32_SystemDriver 中的安全软件过滤驱动。'
} elseif ($enc.Count) {
    Write-Host '  属性由父目录继承而来（正常的 EFS 用法）。'
} else {
    Write-Host '  未发现加密文件。' -ForegroundColor Green
}
