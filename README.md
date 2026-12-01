# zynq-jtag-tool

Zynq-7000（xc7z020）用 Xilinx SDK / Vitis 的 `program_flash` 固化 QSPI 时，最常见的几类失败都能在这一个脚本里处理掉：扫链、清 hw_server 缓存、避开含空格的电缆名、失败后直接告诉你 boot mode 拨错了。

## 它解决什么问题

| 现象 | 真正原因 | 工具的动作 |
| --- | --- | --- |
| `ERROR: Given target do not exist` | 命令行里没指定器件（缺 `-target_id` / `-target_name`），或 hw_server 缓存了已拔掉的 cable | 自动扫链取 `arm_dap` 的 `target_id`；`reset` 清缓存 |
| 同上，但只有一个 cable、没有 Device 行 | 板子没上电，或 JTAG 排线/方向/VCCO 有问题 | `list` 直接打印排查清单和系统里能看到的下载器 |
| `Flash programming initialization failed` + `Problem in running uboot` | boot mode 拨在 SD/MMC，或 FSBL 关掉了 DAP | 解析日志里的 `BOOT_MODE REG`，直接提示拨码 |
| 电缆名带空格，`-target_name` 被截断 | 下载器 product string 里含空格 | 一律用 `-target_id`，解析用非贪婪加 `(name` 锚点 |

## 下载

- 整个包：页面右上角 **Code → Download ZIP**
- 或者 `git clone https://github.com/XWQ-521/zynq-jtag-tool.git`

## 用法

> **请通过 `jtag_tool.bat` 启动。** 首次运行它会自动给 `jtag_tool.ps1` 补上 UTF-8 BOM。仓库里的 `.ps1` 本身不带 BOM，直接右键运行、或用 Windows PowerShell 5.1 跑 `.ps1`，会因为中文解码错位而直接报语法错误。走 bat 就没这个问题。

解压后双击 `jtag_tool.bat`，进菜单：

1. 扫描 JTAG 链（只读，不碰板子）
2. 只重启 hw_server（不扫链）
3. 重置链：重启 + 验证只剩一条 cable
4. 烧写 QSPI

命令行方式：

```bat
jtag_tool.bat list
jtag_tool.bat restart
jtag_tool.bat reset
jtag_tool.bat flash
jtag_tool.bat flash "D:\prj\BOOT.bin" "D:\prj\FSBL.elf"
jtag_tool.bat flash "D:\prj\BOOT.bin" -DryRun
```

## 环境配置

不需要先配。首次运行会自动查找 `program_flash.bat`，把结果写进同目录的 `jtag_tool.ini`，之后直接读，不再扫盘。

查找顺序：

1. 环境变量 `XILINX_SDK` / `XILINX_VITIS` / `XILINX_VIVADO` / `XILINX`
2. 各盘符常见布局：`Xilinx\SDK\*\bin`、`Xilinx\Vitis\*\bin`、`vivado\SDK\*\bin`、`Program Files\Xilinx\...`（SDK/Vitis 优先，Vivado 兜底）
3. PATH 里的 `program_flash.bat`

判定标准只有一条：目录下有没有 `program_flash.bat`。装了多套会全部列出来并说明用了哪一个；一套都没有会直接问你要目录，不会拿错路径硬跑。

取值优先级：**命令行参数 > jtag_tool.ini > 自动探测 > 内置默认**。

`jtag_tool.ini` 示例：

```ini
sdk_bin      = C:\Xilinx\SDK\2018.3\bin    # 留空 = 每次自动探测
url          = tcp:127.0.0.1:3121          # 远程 hw_server 也能填
port         = 3121
flash_type   = qspi-x4-single
search_roots = D:\prj;E:\prj2              # 自动找 .bin 的根目录，分号分隔
verify       = 1                           # 0 = 跳过写后校验
```

## 依赖

- Windows + PowerShell 5.1 或 7（首次经 `jtag_tool.bat` 启动会自动补 UTF-8 BOM，别跳过 bat 直接跑 `.ps1`）
- Xilinx SDK 2018.3 或 Vitis（要 `program_flash.bat`）
- FTDI 驱动（Digilent / Xilinx cable driver）

## 使用注意

- `restart` / `reset` 会结束 hw_server，SDK 那边会掉线，之后要重新 Open Target。别在别人正烧板子的时候跑。
- `flash` 会擦写 Flash，执行前有二次确认；只想看命令用 `-DryRun`。
- boot mode 必须是 JTAG（`MIO[5:3]=000`）或 QSPI（`001`）。报 `Problem in running uboot` 时先回来看拨码，别先怀疑 FSBL。
- 2018.3 的 `program_flash` 失败时也可能返回 exit code 0，所以成功与否只看输出里有没有 `Flash Operation Successful`。

## 排错过程

四个坑的完整排查记录在 [Zynq固化踩坑-CSDN.md](Zynq固化踩坑-CSDN.md)，可以直接对照自己的日志看。

## License

MIT
