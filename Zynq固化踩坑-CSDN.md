# Zynq-7020 固化 QSPI 踩坑全记录：从 "Given target do not exist" 到 "Problem in running uboot"

> 环境：Vivado / Xilinx SDK 2018.3（64-bit），Zynq-7020（xc7z020），
> 下载器为 FTDI FT2232H（VID_0403 / PID_6014），Flash 为 w25q256（32MB，扇区 4KB）

用 SDK 的 Program Flash 给 Zynq 固化 QSPI，本来是个点几下鼠标的事，结果前后撞了四个坑，报错各不相同，但根因层次很清楚。这篇把每个坑的现象、判定依据、改法都记下来，最后给一个把自己写的命令行工具合并后的版本。

---

## 一、现象：报错长什么样

第一次点 Program Flash，Console 里只有这么几行：

```
****** Xilinx Program Flash
****** Program Flash v2018.3 (64-bit)
Connected to hw_server @ TCP:127.0.0.1:3121
Available targets and devices:
Target 0 : jsn-jmnp-0ABC01

ERROR: Given target do not exist
```

注意 `Target 0 : jsn-xxx` 后面**没有 `Device 0:` 那一行**。这是第一层线索：只认到了下载器（cable），没有认到链上器件。

再看 SDK 实际生成的命令行，问题就露出来了：

```
program_flash -f BOOT.bin -offset 0 -flash_type qspi-x4-single -fsbl FSBL.elf \
  -cable type xilinx_tcf url TCP:127.0.0.1:3121
```

一个 `-target_name` 都没有。

---

## 二、先排除硬件：证明链路本身是好的

报 "Given target do not exist" 时，很容易怀疑下载器坏了、线断了、板子没上电。判断方法是不走 GUI，直接用 SDK 自带的 `program_flash` 做只读扫描：

```bat
program_flash -jtagtargets -url tcp:127.0.0.1:3121
```

正常输出应该是这样：

```
JTAG chain configuration
--------------------------------------------------
1 Xilinx 0ABC01
        2    jsn-my board-0ABC01-4ba00477-0  (name arm_dap  idcode 4ba00477)
        3    jsn-my board-0ABC01-23727093-0  (name xc7z020  idcode 23727093)
```

也可以拿 xsct 再交叉验证一次：

```tcl
connect -url tcp:127.0.0.1:3121
jtag targets
```

```
1  xilinx jmnp 0ABC01
   2  arm_dap (idcode 4ba00477 irlen 4)
   3  xc7z020 (idcode 23727093 irlen 6 fpga)
      4  bscan-switch (idcode 04900101 irlen 1 fpga)
         5  unknown (idcode 04900220 irlen 1 fpga)
```

能扫出 `arm_dap` + `xc7z020`，说明下载器、JTAG 排线、PS 电源、VREF 全部正常。硬件这条线可以排除，问题在命令参数层面。

---

## 三、坑 1：2018.3 的 program_flash 根本没有 `-cable` 参数

这是最容易踩的。`-cable type xilinx_tcf url ...` 是很早期版本（ISE / 早期 SDK）的写法，2018.3 已经不支持。看帮助就明白：

```bat
program_flash -help
```

```
Usage: program_flash   <FLASH OPTIONS>   <CABLE & DEVICE OPTIONS>

...
    -jtagtargets <cable type>
	Returns the available targets on the Jtag chain
    -target_name <Target Name>
    -target_id <Target ID>
    -url <URL of the TCF agent>

 EXAMPLE:
  1. Zynq (QSPI)
    program_flash -f BOOT.bin -fsbl fsbl.elf -flash_type qspi-x4-single \
           -blank_check -verify -target_name jsn-DLC10-0000153f74cd01-4ba00477-0 \
           -url tcp:localhost:3121
```

正确姿势是 `-url` 配 `-target_name` 或 `-target_id`，指向链上**具体的那个器件**，而不是只给一个 cable。

为什么 SDK GUI 会生成这种命令？因为 Program Flash 对话框里的 **Device 默认是 `Auto Detect`**。链上有多级器件（arm_dap、xc7z020、bscan-switch）时 Auto Detect 选不中，最终生成的命令里就缺了 target 参数。

**改法**：在对话框里点 Device 右边的 `Select...`，手动选 arm_dap 那一项（名字末尾是 `4ba00477`），不要选 `23727093` 那个 xc7z020。如果下拉列表是空的，先在 Hardware Manager 里 Open Target 让链枚举出来再回来。

---

## 四、坑 2：hw_server 会缓存已经拔掉的电缆

症状很迷惑：Windows 设备管理器里明明只有一个 FTDI 设备，`program_flash -jtagtargets` 却报出两条 cable。

```
Connected to hw_server @ tcp:127.0.0.1:3121
Available targets and devices:
Target 0 : jsn-my board-0ABC01
Target 1 : jsn-ZCU106-11199
ERROR: Given target do not exist
```

对照设备管理器：

```powershell
Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -match 'VID_0403' }
```

```
OK  USB Serial Converter  USB\VID_0403&PID_6014\0ABC01
```

只有 `0ABC01`，`11199` 早就拔掉了，但 hw_server 还记着它。这时候按名字或 ID 挑目标，很容易挑到不存在的那条，直接报 "Given target do not exist"。

`hw_server -help` 里翻了一遍，**没有任何按 cable 过滤的选项**。唯一干净的办法是结束进程、等端口释放、重新枚举：

```powershell
Get-Process hw_server | Stop-Process -Force
# 等 3121 端口真正释放后再启动
# <SDK_BIN> 换成你自己的 SDK/Vitis 的 bin 目录
& "<SDK_BIN>\unwrapped\win64.o\hw_server.exe" -s tcp:127.0.0.1:3121
```

重启后再次 `-jtagtargets`，幽灵 cable 就消失了。

**经验**：换板子、换下载器之后，如果链上器件对不上，先重启 hw_server，再怀疑硬件。

---

## 五、坑 3：电缆名里带空格，`-target_name` 会被截断

给 FTDI 的 EEPROM 改过 product string，名字变成了 `my board`，于是 JTAG 链上的目标名是：

```
jsn-my board-0ABC01-4ba00477-0
```

名字中间有空格。用 `-target_name` 传这个值时：

- 在 PowerShell 里拼成参数数组，空格会被正确引用；
- 但只要经过一层 `.bat`（`%*` 转发给 program_flash.exe），引号处理就容易出问题。

更麻烦的是自己写脚本解析 `-jtagtargets` 输出时，如果按空白切分，名字会在空格处断掉，得到 `board-0ABC01-4ba00477-0`——一个根本不存在的目标，报错还是 "Given target do not exist"。

**改法：改用 `-target_id`**。`-target_id` 用的是 `-jtagtargets` 输出里每行行首的那个全局编号，纯数字，没有空格问题：

```
1 Xilinx 0ABC01
        2    jsn-my board-0ABC01-4ba00477-0  (name arm_dap  idcode 4ba00477)
        3    jsn-my board-0ABC01-23727093-0  (name xc7z020  idcode 23727093)
```

arm_dap 的 `target_id` 就是 `2`：

```bat
program_flash -f BOOT.bin -offset 0 -flash_type qspi-x4-single -fsbl FSBL.elf \
  -target_id 2 -url tcp:127.0.0.1:3121 -verify
```

解析这段输出时，正则也要用非贪婪匹配，并以 `(name` 作锚点：

```powershell
if ($ln -match '(?<id>\d+)\s+(?<name>.+?)\s+\(name\s+(?<dev>[A-Za-z0-9_\.]+)\s+idcode\s+(?<ic>[0-9a-fA-F]+)\)') {
    # $matches['id']   = 全局 target id
    # $matches['name'] = 完整电缆名（含空格）
    # $matches['dev']  = arm_dap / xc7z020
}
```

注意 `-target_id` 会随 cable 增减而变，所以每次都要重新扫描、重新取，不能写死。

---

## 六、坑 4：boot mode 拨错，报 "Problem in running uboot"

target 参数修好之后，烧写能进到 FSBL 了，但又卡在另一句：

```
Retrieving Flash info...
Initialization done, programming the memory
===== mrd->addr=0xF800025C, data=0x00000005 =====
BOOT_MODE REG = 0x00000005
WARNING: [Xicom 50-100] The current boot mode is SD.
If flash programming fails, configure device for JTAG boot mode and try again.
Downloading FSBL...
Running FSBL...
Finished running FSBL.
...
Problem in running uboot
Flash programming initialization failed.
ERROR: Flash Operation Failed
```

关键信息有两处：

1. `BOOT_MODE REG = 0x00000005` —— boot strap 拨在 SD/MMC；
2. `Finished running FSBL.` —— FSBL 本身是好的，已经跑完并跳转。

`Problem in running uboot` 的机制：program_flash 下载 FSBL 后，会把自身携带的 runtime U-Boot 放到 OCM 的 `0xFFFC0000`，让 FSBL 跳过去，然后通过 DCC（JTAG 虚拟串口）等 U-Boot 回显。收不到回显就报这句。

所以它有两种可能：

- U-Boot 确实没跑起来（最常见的就是 boot mode 抢占）；
- U-Boot 跑了，但 DCC 通道断（排线质量、接触不良）。

而这次日志里 U-Boot 的 banner 一行都没出来，指向第一种。

Zynq-7000 的 boot mode 编码（MIO[5:3]）：

| BOOT_MODE 值 | 启动设备 |
|---|---|
| 0x0 | JTAG |
| 0x1 | QSPI |
| 0x2 | NOR |
| 0x3 | NAND |
| 0x4 | SD |
| 0x5 | MMC |

SD/MMC 模式下，如果卡里有能启动的镜像，上电后 boot ROM 会从卡里把程序拉进 OCM 并开始执行，和 JTAG 下载的 FSBL 抢同一块 OCM，U-Boot 就起不来。

**改法**：

1. 先把 SD/MMC 卡拔掉，重烧一次（最省事，不用拆机）；
2. 还不行就把拨码设成 JTAG（MIO[5:3] = 000），也就是 Xilinx 那句 warning 的原话；
3. 最后再排查排线/DCC。

顺带一个对照：之前 QSPI 模式（`0x1`）下是完全能烧成功的，同一块板子、同一个下载器、同一版 bin。这能反证不是硬件问题。

---

## 七、把排查过程做成工具

四个坑分散在「参数、进程状态、命名、拨码」四个层面，每次手敲命令都不现实。于是把三件事合并成一个脚本：

- `list`：只扫链，看 cable 和器件；
- `restart`：只重启 hw_server，不扫链；
- `reset`：重启 + 扫链，验证只剩一条 cable；
- `flash`：自动扫链取 arm_dap 的 `target_id`，自动找 bin 和配套 FSBL，烧写 + 校验。

**环境一律不写死。** 这是能不能发给别人用的分界线：SDK 装在哪、hw_server 连哪个地址、Flash 是 x1 还是 x4、工程放在哪个盘，每台机器都不一样，写死一个 `D:\...` 别人拿到就是一堆“找不到文件”。脚本的取值优先级是：

1. 命令行参数：`-SdkBin` / `-Url` / `-FlashType` / `-SearchRoot` / `-Port`
2. 脚本同目录的 `jtag_tool.ini`
3. 自动探测
4. 内置默认（`tcp:127.0.0.1:3121`、`qspi-x4-single`）

自动探测 SDK 的顺序：`XILINX_SDK`、`XILINX_VITIS`、`XILINX_VIVADO`、`XILINX` 环境变量 → 各盘符下的常见安装布局（`Xilinx\SDK\*\bin`、`Xilinx\Vitis\*\bin`、`vivado\SDK\*\bin`、`Program Files\Xilinx\...`）→ PATH 里的 `program_flash.bat`。判定标准只有一条：这个目录下有没有 `program_flash.bat`。SDK/Vitis 排在 Vivado 前面，因为 Zynq 固化要用 SDK/Vitis 那一份。

首次运行会把探测结果写进同目录的 `jtag_tool.ini`，以后直接读，不再扫盘：

```ini
# 每行 key = value，# 后面是注释
sdk_bin      = C:\Xilinx\SDK\2018.3\bin
url          = tcp:127.0.0.1:3121
port         = 3121
flash_type   = qspi-x4-single
search_roots = D:\prj;E:\prj2
verify       = 1
```

- `sdk_bin` 可以留空，留空就每次重新探测；
- `search_roots` 是自动找 `.bin` 的根目录，分号分隔，不填就只在脚本所在目录和当前目录里找；
- `url` 支持远程 hw_server，例如 `tcp:192.168.1.50:3121`，`port` 用来判断它有没有起来；
- `verify = 0` 等价于 `-NoVerify`。

探测不到不会拿着不存在的路径硬报错，而是直接问你要；装了两套 SDK/Vitis 时会把候选全列出来并说明用了哪一个，换的话 `-SdkBin` 或改 ini 即可。

脚本要点（都是上面几个坑的对应补丁）：

```powershell
# 1) 解析链：支持名字含空格，同时统计 cable 数量
if ($ln -match '(?<id>\d+)\s+(?<name>.+?)\s+\(name\s+(?<dev>[A-Za-z0-9_\.]+)\s+idcode\s+(?<ic>[0-9a-fA-F]+)\)') {
    $devs += [pscustomobject]@{ Id=[int]$matches['id']; Name=$matches['name']; Device=$matches['dev'] }
}

# 2) 用 target_id 而不是 target_name
$progArgs = @('-f',$Bin,'-offset','0','-flash_type',$FlashType,'-fsbl',$Fsbl,
              '-target_id',[string]$arm.Id,'-url',$Url,'-verify')

# 3) 成功判定只看关键行，不依赖 exit code
#    （2018.3 在失败时也可能返回 0）
if ($allOut -match 'Flash Operation Successful') { '成功' }

# 4) 失败时解析 BOOT_MODE，直接提示拨码
if ($allOut -match 'BOOT_MODE REG = 0x([0-9A-Fa-f]+)') {
    $bm = [Convert]::ToInt32($matches[1],16)   # 0=JTAG 1=QSPI 4=SD 5=MMC
    if ($bm -ne 0 -and $bm -ne 1) { '不是 JTAG/QSPI，先拨到 JTAG 再烧' }
}
```

用法：

```bat
jtag_tool.bat                   :: 交互菜单
jtag_tool.bat list              :: 只扫链
jtag_tool.bat restart           :: 只重启 hw_server
jtag_tool.bat reset             :: 重置链并验证只剩一个
jtag_tool.bat flash             :: 在 search_roots 里列最近的 bin 让你选，然后烧
jtag_tool.bat flash "D:\...\BOOT.bin" "D:\...\FSBL.elf"
jtag_tool.bat flash "D:\...\BOOT.bin" -DryRun    :: 只打印命令，不写入

:: 环境相关的覆盖方式
jtag_tool.bat list  -SdkBin "C:\Xilinx\Vitis\2020.1\bin"
jtag_tool.bat reset -Url tcp:192.168.1.50:3121
jtag_tool.bat flash "D:\...\BOOT.bin" -FlashType qspi-x1-single
jtag_tool.bat flash -SearchRoot "D:\prj1;E:\prj2"   :: 临时换搜索范围
```

另外还有两个细节值得留在工具里：

- 日志按时间落盘（`logs\flash_日期时间.log`），失败时可以把 ERROR 行和完整过程留档；
- 失败分支会根据日志内容分类提示：`Connect operation failed` 偏 FSBL/时钟，`Problem in running uboot` 偏 boot mode 和 DCC，`Given target do not exist` 偏 cable 缓存。

---

## 八、排查顺序总结

按这个顺序走，基本不会绕弯路：

1. `program_flash -jtagtargets -url tcp:127.0.0.1:3121` 扫链
   - 只有一个 cable、没有 Device 行 → 板子没上电或 JTAG 不通
   - 有 cable 有器件 → 硬件正常，看参数
2. cable 数量和设备管理器对不上 → hw_server 陈旧缓存，重启它
3. 名字/ID 对不上 → 用 `-target_id`，别用带空格的 `-target_name`
4. 报 `Problem in running uboot` → 先看 `BOOT_MODE REG`，SD/MMC 一律先拨 JTAG 或拔卡
5. 还不行 → 检查 FSBL 的 `ps7_post_config` 是否关掉了 DAP，以及 FSBL 与硬件平台是否匹配

一句话记住：**`Given target do not exist` 是「没告诉它烧哪个器件」，`Problem in running uboot` 是「FSBL 跳过去以后 U-Boot 没应答」**。两句报错完全在不同的阶段，不要混在一起查。

---

## 附：把脚本发出去之后踩到的编码坑

前面四个坑都在板子和参数上，这个坑出现在「把工具发给别人」之后，和 Zynq 没关系，但一样能让人卡半天。

**现象**：同一个 `jtag_tool.ps1`，我自己本机跑得好好的，别人下载后用 Windows PowerShell 5.1 一跑，直接一屏解析错误：

```
At C:\...\jtag_tool.ps1:74 char:25
+ function Find-SdkBinAll {
+                         ~
Missing closing '}' in statement block or type definition.
At C:\...\jtag_tool.ps1:92 char:64
+                 Where-Object { $_.Root -match '^[A-Za-z]:\\$' })
+                                                                ~
Unexpected token ')' in expression or statement.
```

报错行号和内容完全对不上，看上去像脚本本身写坏了，其实文件一个字符都没错。

**原因**：Windows PowerShell 5.1 打开 `.ps1` 时，如果文件是 UTF-8 **不带 BOM**，它会按系统 ANSI 码页（中文系统是 GBK）解码。UTF-8 的中文字节被当成 GBK 拆，会切出半个字符，把字符串字面量的引号吃掉，语法结构就崩了。

PowerShell 7（pwsh）默认按 UTF-8 读，所以在本机用 pwsh 测永远测不出来——这也是它特别容易被忽略的原因。本地能跑，不代表别人能跑。

**判定方法**：看文件头三个字节。

```powershell
$b = [IO.File]::ReadAllBytes('jtag_tool.ps1')
"{0:X2} {1:X2} {2:X2}" -f $b[0], $b[1], $b[2]
# EF BB BF = 带 BOM
# 3C 23 0A = 无 BOM（就是 "<#" 加换行）
```

**改法一**：把 `.ps1` 存成「UTF-8 with BOM」。VS Code 右下角编码 → Save with Encoding → UTF-8 with BOM；记事本另存为 UTF-8 也会带 BOM。

**改法二**：让入口 `.bat` 在启动前检查并补 BOM，已经有了就跳过，只跑一次：

```bat
"%PSEXE%" -NoProfile -ExecutionPolicy Bypass -Command "$f='%~dp0jtag_tool.ps1'; $b=[IO.File]::ReadAllBytes($f); if(-not($b.Length -ge 3 -and $b[0] -eq 239 -and $b[1] -eq 187 -and $b[2] -eq 191)){ $t=[IO.File]::ReadAllText($f,[Text.Encoding]::UTF8); [IO.File]::WriteAllText($f,$t,(New-Object Text.UTF8Encoding($true))) }" >nul 2>nul
```

这段命令本身必须全是 ASCII，否则又会掉进同一个坑。

还有个容易忽略的细节：从 GitHub 网页或接口下载的 `.ps1` 通常**不带 BOM**（存的是裸 UTF-8），所以「我本地好好的」和「别人下载下来就跑不了」完全可以同时成立。

一句话总结：**不要把 `.ps1` 无 BOM 地发出去，也不要用 pwsh 去验证 5.1 的兼容性。**
