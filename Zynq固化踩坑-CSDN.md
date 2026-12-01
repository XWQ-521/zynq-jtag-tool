# Zynq-7020 固化 QSPI 踩坑记：两个报错、四个原因、一个工具

> 环境：Xilinx SDK 2018.3（64-bit）、Zynq-7020（xc7z020）、
> 下载器 FTDI FT2232H（VID_0403 / PID_6014）、Flash w25q256（32MB / 扇区 4KB）

给 Zynq 固化 QSPI，本来点几下鼠标的事。这次连着撞了两个报错，一个在“选器件”阶段，一个在“跑 FSBL”阶段，一开始都往硬件上想，绕了不少弯路。最后定位到四个原因，顺手把它们合并成了一个命令行工具。

---

## 一、遇到的问题

### 问题 1：`ERROR: Given target do not exist`

点 `Program Flash`，Console 里只有这么几行：

```
****** Xilinx Program Flash
****** Program Flash v2018.3 (64-bit)
Connected to hw_server @ TCP:127.0.0.1:3121
Available targets and devices:
Target 0 : jsn-jmnp-0ABC01

ERROR: Given target do not exist
```

注意 `Target 0 : jsn-xxx` 后面**没有 `Device 0:` 那一行**。下载器认出来了，但链上的器件没认出来。SDK 实际生成的命令是：

```
program_flash -f BOOT.bin -offset 0 -flash_type qspi-x4-single -fsbl FSBL.elf \
  -cable type xilinx_tcf url TCP:127.0.0.1:3121
```

里面一个指定器件的参数都没有。

### 问题 2：`Problem in running uboot`

把器件参数补上以后，烧写能进到 FSBL 阶段了，又卡在另一句：

```
===== mrd->addr=0xF800025C, data=0x00000005 =====
BOOT_MODE REG = 0x00000005
WARNING: [Xicom 50-100] The current boot mode is SD.
Downloading FSBL...
Running FSBL...
Finished running FSBL.
...
Problem in running uboot
Flash programming initialization failed.
ERROR: Flash Operation Failed
```

`Finished running FSBL.` 说明 FSBL 本身跑完了，是后面那一步没接上。

---

## 二、怎么解决的

先给结论，这两个报错属于**两个完全不同的阶段**，混在一起查会一直绕：

- `Given target do not exist` = 没告诉 program_flash 烧**哪个器件**
- `Problem in running uboot` = FSBL 已经跳转了，但 U-Boot 没在 DCC 上**应答**

逐个说原因和改法。

### 原因 1：2018.3 的命令行里没有 `-cable` 这个参数

`-cable type xilinx_tcf url ...` 是很早期版本的写法。2018.3 的 `program_flash -help` 里只有：

```
    -jtagtargets <cable type>
    -target_name <Target Name>
    -target_id <Target ID>
    -url <URL of the TCF agent>
```

正确姿势是 `-url` 配上 `-target_name` 或 `-target_id`，指向链上具体的那个器件。

为什么 GUI 会生成那种命令？因为 Program Flash 对话框里 **Device 默认是 `Auto Detect`**。链上有 arm_dap、xc7z020、bscan-switch 好几级器件时，Auto Detect 选不中，最终命令里就缺了 target 参数。

**改法**：点 Device 右边的 `Select...`，手动选名字结尾是 `4ba00477` 的 arm_dap，不要选 `23727093` 那个 xc7z020。下拉列表是空的，先在 Hardware Manager 里 Open Target 让链枚举出来。

### 原因 2：hw_server 缓存了已经拔掉的下载器

设备管理器里只有一个 FTDI，`-jtagtargets` 却报出两条 cable：

```
Target 0 : jsn-my board-0ABC01
Target 1 : jsn-ZCU106-11199
```

`11199` 那块板早就拔了，hw_server 还记着。这时候按名字或 ID 挑，很容易挑到不存在的那条，报错还是 `Given target do not exist`。

`hw_server -help` 里翻了一遍，没有任何按 cable 过滤的选项。**改法**只有结束进程、等端口释放、重新枚举：

```powershell
Get-Process hw_server | Stop-Process -Force
# 等 3121 端口真正释放后再启动
& "<SDK_BIN>\unwrapped\win64.o\hw_server.exe" -s tcp:127.0.0.1:3121
```

重启后再扫一次，幽灵 cable 就没了。

### 原因 3：下载器名字带空格，`-target_name` 会被截断

这块下载器的 FTDI EEPROM 里 product string 被改成了 `my board`，于是链上的目标名是：

```
jsn-my board-0ABC01-4ba00477-0
```

名字中间有空格。这个值一路经过 `.bat` 的 `%*` 转发，引号很容易丢；自己写脚本解析 `-jtagtargets` 输出时按空白切分，也会断成 `board-0ABC01-4ba00477-0`，一个不存在的目标。

**改法**：改用 `-target_id`。

```
1 Xilinx 0ABC01
        2    jsn-my board-0ABC01-4ba00477-0  (name arm_dap  idcode 4ba00477)
        3    jsn-my board-0ABC01-23727093-0  (name xc7z020  idcode 23727093)
```

arm_dap 的 `target_id` 就是 `2`，纯数字，没有空格问题：

```
program_flash -f BOOT.bin -offset 0 -flash_type qspi-x4-single -fsbl FSBL.elf \
  -target_id 2 -url tcp:127.0.0.1:3121 -verify
```

注意 `target_id` 会随 cable 增减而变化，每次都要重新扫描、重新取，不能写死。

### 原因 4：boot mode 拨在 SD

日志里两句话已经把答案说明白了：

- `BOOT_MODE REG = 0x00000005` —— boot strap 拨在 SD/MMC
- `Finished running FSBL.` —— FSBL 是好的

`Problem in running uboot` 的机制：program_flash 下载 FSBL 后，会把自己携带的 runtime U-Boot 放到 OCM 的 `0xFFFC0000`，让 FSBL 跳过去，然后通过 DCC（JTAG 虚拟串口）等 U-Boot 回显，收不到就报这句。

SD/MMC 模式下，如果卡里有能启动的镜像，boot ROM 会从卡里把程序拉进同一块 OCM 开始执行，和 JTAG 下载的 FSBL 抢地方，U-Boot 就起不来。

Zynq-7000 的 boot mode 编码（MIO[5:3]）：

| BOOT_MODE | 启动设备 |
|---|---|
| 0x0 | JTAG |
| 0x1 | QSPI |
| 0x2 | NOR |
| 0x3 | NAND |
| 0x4 | SD |
| 0x5 | MMC |

**改法**：先把 SD/MMC 卡拔掉重烧一次（最省事）；不行就把拨码设成 JTAG（MIO[5:3] = 000）再烧，烧完再拨回 QSPI 启动。

### 排查顺序

1. `program_flash -jtagtargets -url tcp:127.0.0.1:3121` 扫链
   - 只有 cable、没有 Device 行 → 板子没上电或 JTAG 不通
   - 有 cable 有器件 → 硬件没问题，往下看参数
2. cable 数量和设备管理器对不上 → 原因 2，重启 hw_server
3. 名字里带空格 → 原因 3，用 `-target_id`
4. 报 `Problem in running uboot` → 原因 4，先看 `BOOT_MODE REG`

另外有个容易忽略的点：2018.3 的 `program_flash` **失败时也可能返回 exit code 0**，所以成功与否不能看返回码，只能看输出里有没有 `Flash Operation Successful`。

---

## 三、解决的工具

上面这些每次手敲不现实，合并成了一个工具，放在 GitHub 上：

**https://github.com/XWQ-521/zynq-jtag-tool**

它把四个原因都固化成动作：

- 自动扫链，取 `arm_dap` 的 `target_id`（规避原因 1 和原因 3）
- 一条命令重启 hw_server 并验证只剩一条 cable（规避原因 2）
- 自动找 `BOOT.bin` 和配套的 `FSBL.elf`
- 烧写失败时自动解析日志里的 `BOOT_MODE REG`，直接告诉你是不是拨码问题（规避原因 4）
- 成功判定只看 `Flash Operation Successful`，不看 exit code

两个文件：`jtag_tool.bat` 是入口，`jtag_tool.ps1` 是主体。

---

## 四、工具怎么用

### 1. 下载

- 网页右上角 **Code → Download ZIP**
- 或者 `git clone https://github.com/XWQ-521/zynq-jtag-tool.git`

解压到任意目录，不需要安装。

### 2. 启动

**双击 `jtag_tool.bat`**，进交互菜单。

> 不要直接右键运行 `jtag_tool.ps1`。仓库里的 ps1 不带 UTF-8 BOM，Windows PowerShell 5.1 会按 GBK 解码中文，直接报一堆 `Missing closing '}'` 的语法错误。bat 首次运行会自动补上 BOM，之后正常。

### 3. 四个子命令

| 命令 | 做什么 | 什么时候用 | 副作用 |
|---|---|---|---|
| `list` | 只扫 JTAG 链 | 怀疑板子没上电、线没接、链上器件对不上 | 无，纯只读 |
| `restart` | 只重启 hw_server | SDK 里链和实际对不上，怀疑缓存 | SDK 会掉线，需重新 Open Target |
| `reset` | 重启 + 扫链验证只剩一条 cable | 换过板子或下载器之后 | 同上 |
| `flash` | 扫链取 target_id，然后烧写 | 正式固化 | 会擦写 Flash，有二次确认 |

### 4. 烧写一次

把 `BOOT.bin` 和 `FSBL.elf` 放到同一个目录（或者工具所在目录），然后：

```bat
jtag_tool.bat flash
```

它会列出最近修改的 `.bin` 让你选序号，自动找同目录的 `FSBL.elf`，扫链、确认、烧写、校验，最后给结果。

也可以直接指定路径：

```bat
jtag_tool.bat flash "D:\prj\BOOT.bin" "D:\prj\FSBL.elf"
```

只想看它会执行什么命令，不真的写：

```bat
jtag_tool.bat flash "D:\prj\BOOT.bin" -DryRun
```

失败时它会自己分类提示：日志里出现 `BOOT_MODE REG = 0x5` 就直接说“当前 boot mode 是 MMC，先拨 JTAG 再烧”；出现 `Problem in running uboot` 会列出三个常见原因；出现 `Given target do not exist` 会提示先跑 `reset`。

### 5. 常用参数

```bat
jtag_tool.bat list   -SdkBin "C:\Xilinx\Vitis\2020.1\bin"   :: 指定 SDK
jtag_tool.bat reset  -Url tcp:192.168.1.50:3121             :: 远程 hw_server
jtag_tool.bat flash  "D:\...\BOOT.bin" -FlashType qspi-x1-single  :: x1 的板子
jtag_tool.bat flash  -SearchRoot "D:\prj1;E:\prj2"          :: 临时换搜索范围
```

| 参数 | 说明 |
|---|---|
| `-SdkBin` | SDK / Vitis 的 bin 目录（里面要有 `program_flash.bat`） |
| `-Url` | hw_server 地址，默认 `tcp:127.0.0.1:3121` |
| `-FlashType` | 默认 `qspi-x4-single`，x1 的板子改 `qspi-x1-single` |
| `-SearchRoot` | 自动找 bin 的根目录，分号分隔 |
| `-Yes` | 跳过所有确认，适合脚本调用 |
| `-NoVerify` | 跳过写后校验 |
| `-DryRun` | 只打印命令，不写入 |
| `-NoConfig` | 忽略 ini |

### 6. 环境配置（可选）

工具不绑定任何具体路径。SDK 装在哪、连哪个 hw_server、工程在哪个盘，都不用改代码。

取值优先级：**命令行参数 > `jtag_tool.ini` > 自动探测 > 内置默认**。

首次运行时它会自己找 `program_flash.bat`（先看 `XILINX_SDK` / `XILINX_VITIS` 等环境变量，再扫各盘常见安装目录，最后看 PATH），找到后写进同目录的 `jtag_tool.ini`，之后直接读：

```ini
sdk_bin      = C:\Xilinx\SDK\2018.3\bin    # 留空 = 每次自动探测
url          = tcp:127.0.0.1:3121
port         = 3121
flash_type   = qspi-x4-single
search_roots = D:\prj;E:\prj2              # 自动找 .bin 的根目录
verify       = 1                           # 0 = 跳过校验
```

装了多套 SDK/Vitis 时，它会把候选全列出来并说明用了哪个；一套都找不到会直接问你要目录，不会拿错路径硬跑然后报一堆错。

### 7. 依赖

- Windows + PowerShell（5.1 或 7 都行，走 bat 启动）
- Xilinx SDK 2018.3 或 Vitis（要 `program_flash.bat`）
- FTDI 驱动（Digilent / Xilinx cable driver）

### 8. 两个注意事项

- `restart` / `reset` 会结束 hw_server，别在别人正烧板子的时候跑。
- 烧之前确认 boot mode 是 JTAG 或 QSPI，这一条能省掉一半的排查时间。
