<#
    Zynq-7000 QSPI 固化工具（通用版）

    环境全部可配置，不绑定任何具体机器：
      优先级：命令行参数  >  jtag_tool.ini  >  自动探测  >  内置默认

    子命令：
      list     只扫 JTAG 链（只读，不碰板子）
      restart  只重启 hw_server（不扫链）
      reset    重启 hw_server + 扫链，验证只剩一条 cable
      flash    烧写 QSPI（自动定位 arm_dap 的 target_id）

    用法：
      jtag_tool.bat                      交互菜单
      jtag_tool.bat list
      jtag_tool.bat restart
      jtag_tool.bat reset
      jtag_tool.bat flash                            列出候选 bin 让你选
      jtag_tool.bat flash "D:\...\BOOT.bin"
      jtag_tool.bat flash "D:\...\BOOT.bin" "D:\...\FSBL.elf"

    常用参数：
      -SdkBin "C:\Xilinx\SDK\2018.3\bin"   指定 SDK/Vitis 的 bin 目录
      -Url tcp:192.168.1.10:3121           远程 hw_server
      -FlashType qspi-x1-single            默认 qspi-x4-single
      -SearchRoot "D:\prj1;E:\prj2"        自动找 bin 的根目录（分号分隔）
      -Yes                                 跳过确认
      -NoVerify                            跳过写后校验
      -DryRun                              只打印命令，不写入
      -NoConfig                            忽略 ini

    配置文件：与脚本同目录的 jtag_tool.ini，首次运行自动生成。
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Command = '',
    [Parameter(Position = 1)][string]$Bin,
    [Parameter(Position = 2)][string]$Fsbl,
    [string]$SdkBin,
    [string]$FlashType,
    [string]$Url,
    [string]$SearchRoot,
    [int]$Port = 0,
    [switch]$Yes,
    [switch]$NoVerify,
    [switch]$DryRun,
    [switch]$NoConfig
)

$ErrorActionPreference = 'Continue'

function Say($m, $c = 'Gray') { Write-Host $m -ForegroundColor $c }
function Step($n, $m) {
    Write-Host ''
    Write-Host ("[{0}] {1}" -f $n, $m) -ForegroundColor Cyan
}

#========================================================== 一、配置
$IniPath = Join-Path $PSScriptRoot 'jtag_tool.ini'

function Read-SimpleIni($path) {
    $h = @{}
    if (-not (Test-Path -LiteralPath $path)) { return $h }
    foreach ($ln in (Get-Content -LiteralPath $path -Encoding UTF8 -ErrorAction SilentlyContinue)) {
        if ($ln -match '^\s*[#\[]') { continue }
        if ($ln -match '^\s*([^=]+?)\s*=\s*(.*)$') {
            $k = $matches[1].Trim()
            $v = $matches[2]
            $v = ($v -replace '\s*#.*$', '').Trim()
            $h[$k] = $v
        }
    }
    return $h
}

function Test-SdkBin($p) {
    if ([string]::IsNullOrWhiteSpace($p)) { return $false }
    return (Test-Path -LiteralPath (Join-Path $p 'program_flash.bat'))
}

function Find-SdkBinAll {
    $hits = New-Object System.Collections.ArrayList
    $add = {
        param($p)
        if (Test-SdkBin $p) {
            $full = (Resolve-Path -LiteralPath $p).Path
            if (-not ($hits -contains $full)) { $null = $hits.Add($full) }
        }
    }
    # 1) 环境变量
    foreach ($n in @('XILINX_SDK', 'XILINX_VITIS', 'XILINX_VIVADO', 'XILINX')) {
        $v = [Environment]::GetEnvironmentVariable($n)
        if (-not $v) { continue }
        foreach ($sub in @('bin', 'Vitis\bin', 'SDK\2018.3\bin', 'SDK\2019.1\bin')) {
            & $add (Join-Path $v $sub)
        }
    }
    # 2) 常见安装布局（SDK / Vitis 优先，Vivado 兜底）
    $drives = @(Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue |
                Where-Object { $_.Root -match '^[A-Za-z]:\\$' })
    $pats = @(
        'Xilinx\SDK\*\bin',
        'Xilinx\Vitis\*\bin',
        'Xilinx\Vitis\bin',
        'vivado\SDK\*\bin',
        'vivado\Vitis\*\bin',
        'Program Files\Xilinx\SDK\*\bin',
        'Program Files\Xilinx\Vitis\*\bin',
        'Program Files (x86)\Xilinx\SDK\*\bin',
        'Xilinx\Vivado\*\bin',
        'vivado\Vivado\*\bin',
        'Program Files\Xilinx\Vivado\*\bin'
    )
    foreach ($d in $drives) {
        foreach ($pat in $pats) {
            $hit = Get-Item -Path (Join-Path $d.Root $pat) -ErrorAction SilentlyContinue
            foreach ($h in @($hit)) {
                if ($h) { & $add $h.FullName }
            }
        }
    }
    # 3) PATH
    $cmd = Get-Command 'program_flash.bat' -ErrorAction SilentlyContinue
    if ($cmd) { & $add (Split-Path -Parent $cmd.Source) }
    return @($hits)
}

$cfg = @{}
if (-not $NoConfig) { $cfg = Read-SimpleIni $IniPath }

# 参数 > ini > 默认
if (-not $SdkBin)     { $SdkBin = $cfg['sdk_bin'] }
if (-not $FlashType)  { if ($cfg['flash_type']) { $FlashType = $cfg['flash_type'] } else { $FlashType = 'qspi-x4-single' } }
if (-not $Url)        { if ($cfg['url']) { $Url = $cfg['url'] } else { $Url = 'tcp:127.0.0.1:3121' } }
if (-not $SearchRoot) { $SearchRoot = $cfg['search_roots'] }

if ($Port -le 0) {
    if ($cfg['port'] -and $cfg['port'] -match '^\d+$') { $Port = [int]$cfg['port'] }
    elseif ($Url -match ':(\d+)$') { $Port = [int]$matches[1] }
    else { $Port = 3121 }
}

# SDK 目录：无效就自动探测
if (-not (Test-SdkBin $SdkBin)) {
    Say '自动查找 program_flash.bat ...' 'DarkGray'
    $found = @(Find-SdkBinAll)
    if ($found.Count -gt 0) {
        $SdkBin = $found[0]
        Say ("  使用: {0}" -f $SdkBin) 'DarkGray'
        if ($found.Count -gt 1) {
            Say ("  发现 {0} 个：{1}" -f $found.Count, ($found -join ' | ')) 'DarkGray'
            Say '  需要换成别的，用 -SdkBin 指定，或在 jtag_tool.ini 里改 sdk_bin' 'DarkGray'
        }
    } else {
        $SdkBin = $null
    }
}

if (-not (Test-SdkBin $SdkBin)) {
    Say ''
    Say '没有自动找到 program_flash.bat。' 'Yellow'
    Say '它位于 Vivado / Vitis / SDK 安装目录的 bin 下，例如：' 'Gray'
    Say '  C:\Xilinx\SDK\2018.3\bin' 'Gray'
    Say '  C:\Xilinx\Vitis\2020.1\bin' 'Gray'
    Say '  D:\Xilinx\Vivado\2022.2\bin' 'Gray'
    if ($Yes) {
        Say '请用 -SdkBin 指定后重试。' 'Red'
        exit 1
    }
    $answer = Read-Host '请输入 SDK 的 bin 目录（回车退出）'
    if ([string]::IsNullOrWhiteSpace($answer)) { exit 1 }
    $SdkBin = $answer.Trim().Trim('"')
    if (-not (Test-SdkBin $SdkBin)) {
        Say '该目录下没有 program_flash.bat，退出。' 'Red'
        exit 1
    }
}

$pf = Join-Path $SdkBin 'program_flash.bat'
$hw = Join-Path $SdkBin 'unwrapped\win64.o\hw_server.exe'

# 首次运行写一份 ini，记住探测结果
if (-not (Test-Path -LiteralPath $IniPath) -and -not $NoConfig) {
    $tpl = @"
# Zynq 固化工具配置（首次运行自动生成，可以随时改）
# 格式： key = value    # 号后面是注释
# 留空的项走自动探测或内置默认

sdk_bin      = $SdkBin
url          = $Url
port         = $Port
flash_type   = $FlashType
search_roots = $SearchRoot
verify       = 1
"@
    [IO.File]::WriteAllText($IniPath, $tpl, (New-Object Text.UTF8Encoding($true)))
}

# 搜索根目录：没配就用脚本目录 + 当前目录
$roots = @()
if ($SearchRoot) {
    $roots = @($SearchRoot -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}
if ($roots.Count -eq 0) {
    $roots = @($PSScriptRoot, (Get-Location).Path)
}

$Verify = $true
if ($cfg['verify'] -eq '0' -and -not $NoVerify) { $Verify = $false }
if ($NoVerify) { $Verify = $false }

#========================================================== 二、公共函数
function Get-Chain {
    $raw = & $pf -jtagtargets -url $Url 2>&1 | Out-String
    $lines = $raw -split '\r?\n'
    $cables = @()
    $devs   = @()
    foreach ($ln in $lines) {
        # 器件行： 2    jsn-my board-0ABC01-4ba00477-0  (name arm_dap  idcode 4ba00477)
        # 电缆名可能含空格，用非贪婪 + "(name" 锚点
        if ($ln -match '(?<id>\d+)\s+(?<name>.+?)\s+\(name\s+(?<dev>[A-Za-z0-9_\.]+)\s+idcode\s+(?<ic>[0-9a-fA-F]+)\)') {
            $devs += [pscustomobject]@{
                Id = [int]$matches['id']; Name = $matches['name']
                Device = $matches['dev']; Idcode = $matches['ic']
            }
        }
        # cable 行： 1 Xilinx 0ABC01
        elseif ($ln -match '^\s*(?<id>\d+)\s+Xilinx\s+(?<sn>[^\s]+)\s*$') {
            $cables += [pscustomobject]@{ Id = [int]$matches['id']; Serial = $matches['sn'] }
        }
    }
    return [pscustomobject]@{ Raw = $raw; Lines = $lines; Cables = $cables; Devices = $devs }
}

function Show-Chain($chain) {
    foreach ($c in $chain.Cables)  { Say ("  cable {0}: {1}" -f $c.Id, $c.Serial) 'Gray' }
    foreach ($d in $chain.Devices) { Say ("    dev {0}: {1}  ({2})" -f $d.Id, $d.Name, $d.Device) 'DarkGray' }
}

function Get-ArmDap($chain) {
    return ($chain.Devices | Where-Object { $_.Device -eq 'arm_dap' } | Select-Object -First 1)
}

function RestartHwServer {
    if (-not (Test-Path -LiteralPath $hw)) {
        Say ("找不到 hw_server.exe: {0}" -f $hw) 'Red'
        return $false
    }
    foreach ($p in (Get-Process -Name hw_server -ErrorAction SilentlyContinue)) {
        Say ("  结束 hw_server PID {0}" -f $p.Id) 'DarkGray'
        Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
    }
    for ($i = 0; $i -lt 48; $i++) {
        if (-not (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)) { break }
        Start-Sleep -Milliseconds 250
    }
    Start-Process -FilePath $hw -ArgumentList @('-s', $Url) -WindowStyle Hidden -ErrorAction SilentlyContinue | Out-Null
    for ($i = 0; $i -lt 48; $i++) {
        Start-Sleep -Milliseconds 250
        if (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue) { return $true }
    }
    return $false
}

function Find-Fsbl($binPath) {
    $dir = Split-Path -Parent $binPath
    foreach ($n in @('FSBL.elf', 'fsbl.elf')) {
        $t = Join-Path $dir $n
        if (Test-Path -LiteralPath $t) { return $t }
    }
    $cur = $dir
    for ($i = 0; $i -lt 6; $i++) {
        $cur = Split-Path -Parent $cur
        if (-not $cur) { break }
        foreach ($n in @('FSBL.elf', 'Debug\FSBL.elf')) {
            $t = Join-Path $cur $n
            if (Test-Path -LiteralPath $t) { return $t }
        }
        $sub = Get-ChildItem -LiteralPath $cur -Filter 'FSBL.elf' -Recurse -Depth 3 -File -ErrorAction SilentlyContinue |
               Select-Object -First 1
        if ($sub) { return $sub.FullName }
    }
    return $null
}

function Get-BinCandidates($rootList, [int]$count = 8) {
    $all = @()
    foreach ($r in $rootList) {
        if (-not (Test-Path -LiteralPath $r)) { continue }
        $all += Get-ChildItem -LiteralPath $r -Filter '*.bin' -Recurse -File -ErrorAction SilentlyContinue
    }
    if ($all.Count -eq 0) { return @() }
    return @($all | Sort-Object FullName -Unique |
             Sort-Object LastWriteTime -Descending | Select-Object -First $count)
}

function Explain-NoDap {
    Say ''
    Say '======================================================================' 'Red'
    Say ' 链上没有 arm_dap，现在无法固化。' 'Red'
    Say '======================================================================' 'Red'
    Say ' 1. 板子是否上电？PS 三路电源都要有：VCCPINT 1.0V / VCCPAUX 1.8V / VCCPLL 1.8V' 'Gray'
    Say ' 2. JTAG 排线方向、GND、JTAG 口 VREF（bank0 VCCO）是否接对' 'Gray'
    Say ' 3. 只有 USB 插着、JTAG 排线没插或接触不良时：cable 认出来、链上一个器件都没有' 'Gray'
    Say ' 4. 换过板子/下载器后先跑 jtag_tool.bat reset，清掉 hw_server 的陈旧缓存' 'Gray'
    Say ''
    Say ' 系统里能看到的下载器：' 'Yellow'
    Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceId -match 'VID_0403|VID_1A86' } |
        ForEach-Object { Say ("   {0}  {1}" -f $_.Status, $_.InstanceId) }
}

#========================================================== 三、子命令
function Cmd-List {
    Step 1 '扫描 JTAG 链'
    Say ("  SDK: {0}" -f $SdkBin) 'DarkGray'
    Say ("  链接: {0}" -f $Url) 'DarkGray'
    $chain = Get-Chain
    foreach ($ln in $chain.Lines) {
        if ($ln -match '\S') { Say ('  ' + $ln.TrimEnd()) 'DarkGray' }
    }
    Say ''
    Say ("  {0} 条 cable，{1} 个器件" -f $chain.Cables.Count, $chain.Devices.Count) 'Green'
    $arm = Get-ArmDap $chain
    if ($arm) {
        Say ("  arm_dap: {0}   target_id = {1}" -f $arm.Name, $arm.Id) 'Green'
    } else {
        Say '  没有 arm_dap' 'Yellow'
    }
    if ($chain.Cables.Count -gt 1) {
        Say ("  注意：{0} 条 cable，其中可能有已拔掉下载器的陈旧缓存，跑 reset 清理" -f $chain.Cables.Count) 'Yellow'
    }
    return 0
}

function Cmd-Restart {
    Step 1 '重启 hw_server（不扫链）'
    if (-not (RestartHwServer)) {
        Say '  hw_server 没能在端口上监听，重启失败' 'Red'
        return 2
    }
    $now = Get-Process -Name hw_server -ErrorAction SilentlyContinue | Select-Object -First 1
    $pidTxt = ''
    if ($now) { $pidTxt = ('（PID {0}）' -f $now.Id) }
    Say ("  已重启 {0}，监听 {1}" -f $pidTxt, $Url) 'Green'
    Say '  回 SDK / Vivado 重新 Open Target 即可' 'Green'
    return 0
}

function Cmd-Reset {
    Step 1 '重启 hw_server'
    if (-not (RestartHwServer)) {
        Say '  hw_server 没起来' 'Red'
        return 2
    }
    Start-Sleep -Milliseconds 1000

    Step 2 '扫描验证'
    $chain = Get-Chain
    Show-Chain $chain
    $arm = Get-ArmDap $chain

    Say ''
    if ($chain.Cables.Count -eq 1 -and $arm) {
        Say ("  干净：1 条 cable（{0}）+ arm_dap target_id {1}" -f $chain.Cables[0].Serial, $arm.Id) 'Green'
        return 0
    }
    if ($chain.Cables.Count -gt 1) {
        Say ("  仍有 {0} 条 cable：如果两个下载器确实都插着，拔掉不用的那个再跑一次" -f $chain.Cables.Count) 'Yellow'
        return 3
    }
    Say '  只剩一条 cable 但扫不到 arm_dap：板子没上电或 JTAG 没通' 'Yellow'
    Explain-NoDap
    return 2
}

function Cmd-Flash {
    Step 1 '准备镜像'

    if ($Bin -and -not (Test-Path -LiteralPath $Bin)) {
        Say ("bin 不存在：{0}" -f $Bin) 'Red'
        return 3
    }

    if (-not $Bin) {
        $cands = Get-BinCandidates $roots 8
        if ($cands.Count -eq 0) {
            Say ("在以下目录没找到 .bin：{0}" -f ($roots -join ' ; ')) 'Red'
            Say '把 bin 路径作为参数传进来，或拖到 jtag_tool.bat 上' 'Yellow'
            Say '也可以在 jtag_tool.ini 里配置 search_roots' 'Yellow'
            return 3
        }
        Say ("最近修改的 bin（搜索范围：{0}）" -f ($roots -join ' ; ')) 'Gray'
        for ($i = 0; $i -lt $cands.Count; $i++) {
            Say ("   [{0}] {1:yyyy-MM-dd HH:mm}  {2:N0} B" -f ($i + 1), $cands[$i].LastWriteTime, $cands[$i].Length) 'DarkGray'
            Say ("        {0}" -f $cands[$i].FullName) 'DarkGray'
        }
        $idx = 0
        if (-not $Yes) {
            $ans = Read-Host '   选择序号（回车 = 1）'
            if (-not [string]::IsNullOrWhiteSpace($ans)) {
                if ($ans -match '^\s*\d+\s*$') {
                    $idx = [int]$ans - 1
                } else {
                    Say '序号无效' 'Red'; return 3
                }
                if ($idx -lt 0 -or $idx -ge $cands.Count) { Say '序号无效' 'Red'; return 3 }
            }
        }
        $Bin = $cands[$idx].FullName
    }

    if (-not $Fsbl) { $Fsbl = Find-Fsbl $Bin }
    if (-not $Fsbl -or -not (Test-Path -LiteralPath $Fsbl)) {
        Say '没找到 FSBL.elf，Zynq 固化必须指定它' 'Red'
        Say '用第二个参数手动给： jtag_tool.bat flash "BOOT.bin" "FSBL.elf"' 'Yellow'
        return 3
    }

    $binItem  = Get-Item -LiteralPath $Bin
    $fsblItem = Get-Item -LiteralPath $Fsbl
    Say ("  bin : {0}" -f $Bin)
    Say ("        {0:N0} 字节  {1:yyyy-MM-dd HH:mm:ss}" -f $binItem.Length, $binItem.LastWriteTime) 'DarkGray'
    Say ("  fsbl: {0}" -f $Fsbl)
    Say ("        {0:yyyy-MM-dd HH:mm:ss}" -f $fsblItem.LastWriteTime) 'DarkGray'
    if ($fsblItem.LastWriteTime -lt $binItem.LastWriteTime.AddDays(-120)) {
        Say '  提醒：FSBL.elf 比 bin 早很多，可能不是配套的' 'Yellow'
    }

    Step 2 '扫描 JTAG 链'
    $chain = Get-Chain
    Show-Chain $chain
    $arm = Get-ArmDap $chain
    if (-not $arm) {
        Explain-NoDap
        return 2
    }
    if ($chain.Cables.Count -gt 1) {
        Say ("  警告：{0} 条 cable（{1}）。若有已拔掉的下载器，先跑 reset 清理" -f $chain.Cables.Count, (($chain.Cables | ForEach-Object { $_.Serial }) -join ', ')) 'Yellow'
    }
    Say ("  使用 arm_dap: {0}   [target_id {1}]" -f $arm.Name, $arm.Id) 'Green'

    Step 3 '执行'
    $progArgs = @('-f', $Bin, '-offset', '0', '-flash_type', $FlashType, '-fsbl', $Fsbl, '-target_id', [string]$arm.Id, '-url', $Url)
    if ($Verify) { $progArgs += '-verify' }
    Say ('   program_flash ' + ($progArgs -join ' ')) 'DarkGray'

    if ($DryRun) {
        Say ''
        Say '  干跑模式：未写入 Flash' 'Green'
        return 0
    }
    if (-not $Yes) {
        $ans = Read-Host '   确认烧写？回车继续 / N 取消'
        if ($ans -match '^\s*n') { Say '  已取消'; return 0 }
    }

    $logDir = Join-Path $PSScriptRoot 'logs'
    if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
    $logFile = Join-Path $logDir ('flash_{0}.log' -f (Get-Date -Format 'yyyyMMdd_HHmmss'))

    Say ''
    $allOut = & $pf @progArgs 2>&1 | Tee-Object -FilePath $logFile -Append | Out-String
    foreach ($ln in ($allOut -split '\r?\n')) {
        if ($ln -match '\S') { Say $ln }
    }

    Say ''
    Say ("  日志: {0}" -f $logFile) 'DarkGray'

    if ($allOut -match 'Flash Operation Successful') {
        Say '  结果: 成功，Flash 已写入。断电重启即可从 QSPI 启动。' 'Green'
        return 0
    }

    Say '  结果: 失败' 'Red'
    $errLines = ($allOut -split '\r?\n') | Where-Object { $_ -match 'ERROR|Failed|failed' }
    if ($errLines) {
        Say '  关键错误行：' 'Yellow'
        $errLines | ForEach-Object { Say ('    ' + $_.Trim()) 'Red' }
    }

    if ($allOut -match 'BOOT_MODE REG = 0x([0-9A-Fa-f]+)') {
        $bm = [Convert]::ToInt32($matches[1], 16)
        $bmName = '未知'
        switch ($bm) {
            0x0 { $bmName = 'JTAG' }
            0x1 { $bmName = 'QSPI' }
            0x2 { $bmName = 'NOR' }
            0x3 { $bmName = 'NAND' }
            0x4 { $bmName = 'SD' }
            0x5 { $bmName = 'MMC' }
        }
        Say ''
        Say ("  当前 BOOT_MODE = 0x{0:X}（{1}）" -f $bm, $bmName) 'Yellow'
        if ($bm -ne 0 -and $bm -ne 1) {
            Say '  这一项不是 JTAG/QSPI。固化和上电启动都在抢 PS，先拨到 JTAG（MIO[5:3]=000）再烧。' 'Yellow'
        }
    }

    if ($allOut -match 'Problem in running uboot' -or $allOut -match 'Flash programming initialization failed') {
        Say ''
        Say '  FSBL 已跑完但 U-Boot 没起来，常见于：' 'Yellow'
        Say '    1. boot mode 拨在 SD/MMC，SD 卡里的镜像抢了 OCM' 'Gray'
        Say '    2. FSBL 的 ps7_post_config 关掉了 DAP，DCC 通道断' 'Gray'
        Say '    3. FSBL 与硬件平台不匹配（OCM remap、时钟）' 'Gray'
    }

    return 4
}

#========================================================== 四、分发
if ([string]::IsNullOrWhiteSpace($Command)) {
    Say '=================================================='
    Say '  Zynq 固化工具箱'
    Say '=================================================='
    Say ("  SDK : {0}" -f $SdkBin) 'DarkGray'
    Say ("  链接: {0}" -f $Url) 'DarkGray'
    Say ''
    Say '  1  扫描 JTAG 链（只读）'
    Say '  2  只重启 hw_server（不扫链）'
    Say '  3  重置链：重启 + 验证只剩一个'
    Say '  4  烧写 QSPI'
    Say ''
    $sel = Read-Host '  选择 [1-4]'
    switch ($sel) {
        '1' { $Command = 'list' }
        '2' { $Command = 'restart' }
        '3' { $Command = 'reset' }
        '4' { $Command = 'flash' }
        default { Say '  无效选择' 'Red'; exit 1 }
    }
}

$result = 0
switch ($Command.ToLower()) {
    'list'    { $result = Cmd-List }
    'restart' { $result = Cmd-Restart }
    'reset'   { $result = Cmd-Reset }
    'flash'   { $result = Cmd-Flash }
    default {
        Say ("未知命令: {0}" -f $Command) 'Red'
        Say '可用: list | restart | reset | flash' 'Yellow'
        $result = 1
    }
}

exit $result
