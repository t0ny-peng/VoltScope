# VoltScope 1.10

[![CI](https://github.com/t0ny-peng/VoltScope/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/t0ny-peng/VoltScope/actions/workflows/ci.yml)
[下载最新版本](https://github.com/t0ny-peng/VoltScope/releases/latest)

原生 macOS 电源测量工具。使用 SwiftUI、Canvas、libusb 和 CoreBluetooth。已在 Apple Silicon Mac 上连接 ATK-C2 Pro 固件 2.4.4，已实测 2、4、20、50、200、500、1000 SPS 七档。界面只显示来自设备的读数，不使用模拟数据。

## 打开与记录

1. 用数据线把 C2 Pro 侧面的 **PC USB** 口接到 Mac。退出其他正在采集这台表的软件。
2. 在 [Releases](https://github.com/t0ny-peng/VoltScope/releases/latest) 下载 macOS arm64 ZIP，解压并将 `VoltScope.app` 拖入「应用程序」。需要 Apple Silicon 和 macOS 26 或更高版本。应用采用临时签名，未经 Apple 公证，系统可能会阻止首次打开。也可以按下方说明从源码构建。
   如果首次打开时提示无法验证开发者，请先确认文件来源并按下文校验 SHA-256。确认信任该版本后，可按 [Apple 的说明](https://support.apple.com/zh-cn/102445) 前往「系统设置 → 隐私与安全性」，为 VoltScope 选择「仍要打开」。
   启动应用后会自动查询型号并开始测量。插线较晚或连接中断时，点工具栏的「连接」。
3. 实时波形和历史曲线的纵轴按通道独立缩放，刻度间隔采用 1、2、5 及其十进制倍数。当前窗口的读数都非负时，纵轴下限不会低于零。真实负值仍会显示，刻度取整不影响采样、统计和 CSV。点击电压、电流或功率读数可单独显示该曲线，再点一次恢复。悬停查看各时间点。冻结仅暂停波形显示，顶部数字与记录继续更新。
4. 在「记录通道」勾选所需列，点「开始记录」。记录以最近一次有效读数为起点。停止记录后，在「历史记录」选择文件和通道，可框选、平移和测量。
5. CSV 保存在 `~/Library/Application Support/VoltScope/Recordings/`。可在历史页导出副本或在访达中定位。文件名包含 Mac 本地开始时间，第一列是相对秒数。历史曲线使用 VoltScope 格式的 CSV，表内离线槽位需要先导入。
6. 手动添加、移除或替换 CSV 后，在「历史记录」点「刷新」（⌘R）。应用会扫描记录目录及其子文件夹，保留仍存在的选中项，并重新读取当前曲线。正在写入的记录会在停止后显示。
7. 选择记录后点「删除…」，核对文件路径并确认。原始 CSV 会移到系统废纸篓，恢复文件后可点「刷新」重新载入。

## 采样与波形分析

- USB **采样率**直接控制仪表。连接时回读当前档位，底部状态栏显示主机收到的样本数折算的 SPS。切换时先停流，确认后恢复并清空实时图，累计电量和能量保留。切换失败会尝试恢复旧档位。记录中、检测中和高压警告未解除时禁止切换。
- **时窗**仅控制图上显示的时间跨度，范围为 100 毫秒至 60 秒。实时缓存保留约一分钟。在实时页勾选 1 至 4 条曲线。图上显示的通道与写入 CSV 的通道可以不同。
- **框选放大**在主图横向拖出一段时间。**平移**左右拖动已放大的波形。也可拖动底部概览的蓝色窗口或两端把手。概览绘制最上方的通道。**指定窗口**可输入起止秒数。横轴以连接或文件开始为零点。
- **双游标**拖动选择 A、B 两点，吸附到附近的样本。下方显示时间差、各通道 B−A、区间最小值、最大值、均值和峰峰值。清除游标后恢复当前窗口统计。
- 在实时图上分析会冻结波形快照，采集和记录仍继续。双击主图或按 ⌘0 复位，空格键切换冻结，⌘= 和 ⌘− 缩放。⌘1 至 ⌘7 按工具栏顺序切换工作页，切到检测页不会发出检测指令。
- 历史页按通道读取文件。达到 100 万点时会压缩概览以限制内存，界面会标明此时窗口统计和游标仅基于概览点。全程统计与 CSV 不受影响。

## 高压风险

**自动协议检测和手动调压可能切换充电器输出电压，可能烧毁受电设备或引发火灾。务必先拔掉所有负载，输出端完全留空。** 仅保留待测充电器和专用 PC USB 通信线。不要把 Mac 接到测量输出端。详见[正点原子用户手册的协议检测章节](https://www.openedv.com/ATK-Prod/ATK-C/C2/update/windows_x86/download/C2%20User%20Manual%20V1.6%20zh_CN.pdf)。

进入实时页或检测页不会发送升压指令。实时页只显示表端主动上报的协议文本。主动操作需要停止记录、手动勾选和二次确认。软件额外要求连续 3 秒绝对电流低于 5 mA、电压不高于 5.5 V，并在发送前检查新样本。这些是应用的保护阈值，不能检测物理接线。**零电流不代表负载已移除。**

自动检测和手动选档均不自动重试，也不会自动恢复到 5 V。表端没有可靠的完成标志。应用在请求和每条结果后至少锁定 120 秒，计时结束、退出应用、USB 断开或无响应都不代表安全。检查表端，确认检测结束，断开充电器并核实已无电压，再接入设备。警告会跨启动保留。自动检测和手动调压使用合成数据测试，未对真机执行调压验证。

## 读数与边界

- 实时数据以 Mac 收包时刻为时间基准。2 至 200 SPS 每帧只取第一组。500 和 1000 SPS 每帧解码四组，帧内时间按档位和接收间隔估算。USB 调度和系统负载会产生时间抖动，不能保证长期采集无丢帧。应用刷新与采样分开，界面约每秒刷新十次。
- 功率为电压乘带符号电流。电量和能量按连接期间的读数梯形积分，跳过至少 2 秒的数据中断，每次重新连接清零。显示精度不等于仪表精度。CC1 和 CC2 的引脚次序未独立校准。
- CSV 写入所有选定数据点。长记录的概览按区间保留极值，悬停显示绘图点。全程统计使用全部完整记录行，平均值为算术平均。


## 构建和验证

本地包针对 macOS 26 及以上，使用本机临时签名，已内嵌 libusb。开发需要 Xcode 和 Homebrew 的 libusb。用 Xcode 打开 [Package.swift](Package.swift)，选择 VoltScope 可执行目标。命令行也可运行以下命令。

```sh
brew install libusb
swift test
./build-app.sh
open dist/VoltScope.app
```

在应用释放 USB 接口后可使用 `swift run MeterProbe` 做短时采集自检。默认仅查询型号、采样率并启停数据流。追加 `--rates` 会依次切换所有采样档位，正常完成时回到原档位。测试包括真实帧、分包、损坏帧、负电流、被动协议文本、检测结果、保护条件、CSV 回读、波形极值。

## 回归测试

在 macOS 26 或更高版本安装 Xcode 和 `libusb` 后，可在项目根目录运行与 CI 相同的测试。测试不需要连接仪表。

```sh
swift test -c debug --parallel --num-workers 2
swift test -c release --parallel --num-workers 2
```

- `MeterCoreTests` 覆盖 USB 数据包解析、采样率、协议检测保护条件、CSV 读写和波形分析。
- `VoltScopeTests` 使用模拟仪表、可控时钟、独立偏好设置和临时目录，验证连接、断连、采样率切换、能量积分、录制及高压警告。测试不会向 USB 设备发送指令。

在 [CI](https://github.com/t0ny-peng/VoltScope/actions/workflows/ci.yml) 页面可手动运行两个配置。每次运行的测试报告可在 Artifacts 中下载，保留 7 天。任一配置失败或缺少整组测试都会阻止后续打包及版本发布。

## 自动构建与发布

GitHub Actions 在分支推送和拉取请求时运行测试并构建应用。推送 `v1.10` 或 `v1.10.1` 这样的版本标签会重新验证该标签的代码，并在 GitHub Releases 发布 ZIP 和 SHA-256 校验文件。应用版本号取自标签。仅发布任务具有仓库写入权限。

将两个文件下载到同一目录后，可按以下方式校验 v1.10。

```sh
shasum -a 256 -c VoltScope-v1.10-macOS-arm64.zip.sha256
```

## 资料

- [官方资料中心](https://www.openedv.com/docs/tool/USB/C2.html) 和 [中文用户手册 V1.6](https://www.openedv.com/ATK-Prod/ATK-C/C2/update/windows_x86/download/C2%20User%20Manual%20V1.6%20zh_CN.pdf)
- [Techtest / Charge-Test，通信协议第 7 节](https://charge-test.com/tts-free-logging-software-for-usb-testers-electronic-loads-and-power-supplies/) 与 [Křižík 协议笔记](https://github.com/multiflexi/krizik/blob/main/USB_PROTOCOLS.md) 用于核对包格式，结合真机观察独立实现。
- 采样命令和帧分组参考 [c-power 设备协议](https://github.com/bruno-ntmr/c-power/blob/main/c-power-cli/src/protocols/alientek.ts)。相关项目有 [c-power](https://github.com/bruno-ntmr/c-power)、[atk-c2](https://github.com/bruno-ntmr/atk-c2) 和 [C2 Link](https://github.com/benchan777/c2-link)。
- [libusb](https://github.com/libusb/libusb) 为动态链接依赖，许可证随应用置于 Contents/Resources/libusb-COPYING.txt。

## v1.5 · 表内记录与规则

「历史记录 → 导入表内记录」通过 USB 读取两个槽位。先停止仪表自身的记录，读取时实时流会暂停，成功后写入独立 CSV，时间按槽位间隔重建，电流为表内保存的幅值。不会清空仪表。协议参考 [C2 Link](https://github.com/benchan777/c2-link) 和 [c-power](https://github.com/bruno-ntmr/c-power)，需在目标固件上验证。

在「记录规则」设置阈值和持续时间，保存并等待后自动录制一次。告警仅在窗口中显示，并保留最近 100 条事件。它不会关闭电源，也不能用作硬件保护。

## v1.6 · 蓝牙与设备管理

支持 CoreBluetooth 只读采集。在「设备管理」断开 USB，再搜索并选择 C2、ATK 或 BLE03 设备。仅在点击搜索后申请权限。蓝牙按回复速度取每帧最新值，最高轮询 20 次/秒，不支持 USB 调档、表内记录导入及主动控制。协议参考 [atk-c2](https://github.com/bruno-ntmr/atk-c2)。新增连接方式时，实现 [MeterTransport](Sources/MeterCore/Protocol.swift)，在 Monitor 的构造器注入连接工厂。各连接方式自行解码成 MeterEvent，默认应按硬件能力决定是否提供主动扫描。USB 的 VID/PID、端点、收发和发送前检查集中在 [C2USB.swift](Sources/MeterCore/C2USB.swift)。

## v1.7 · PD 分析

连接 USB 后点击「PD 分析 → 开始监听」。只监听当前 CC 通信，不会自动触发协商。若接入前已经协商完毕，无法追溯此前报文。解析 BMC、4b5b、SOP、报文头及 CRC，显示最近 5000 条报文和最近收到的供电档位，点击查看原始字。抓包时间按表端报告的采样率和接收样本数估算，丢帧会导致误差。参考 [c-power 协议资料](https://github.com/bruno-ntmr/c-power/tree/main/c-power-cli/src/protocols)。

## v1.8 · 对比报告

选择 1 至 4 条记录及共同的测量通道，按相对起点叠加显示。可导出含图表与全程统计的单页 PDF。电量和能量为有符号梯形积分，覆盖文件中所有相邻点，包括间断，长时间缺测会影响估算。缺少功率列时可由电压和电流计算能量。

## v1.9 · 工具

从最近一次 PD 抓包中的 Discover Identity 应答解析 E-Marker 线缆声明及电源厂商（含 Apple VID）。参考 [USB PD 身份字段](https://github.com/torvalds/linux/blob/master/include/linux/usb/pd_vdo.h)。Apple 充电器还可读取 Mac 当前电源适配器的系统信息，或选择 C2 屏幕照片由 Vision 在本地识别 SN 等文字，需人工核对。线阻采用两组电压、电流均值估算，扣除参考回路可估算额外阻抗。上述工具不通过 USB 遥控 C2 的专用读码或负载开关。

## v1.10 · 纹波与 PD 固定档

- 「纹波」显示电压的交流分量、峰峰值、分段峰峰值、交流 RMS 和 Hann 窗幅度谱。可冻结或读取含 `elapsed_s`、`VBUS_V` 的 VoltScope CSV。根据选定窗口使用末尾 16 至 8192 个连续点，取不超过可用点数的最大二次幂。频率根据时间戳估算，显示至估计采样率的一半。普通 USB 流最高 1000 SPS，无法读取仪表专用 2 MSa/s 波形，不能据此判断高频开关纹波。采样抖动、缺测和混叠都会影响结果。
- **手动调压前必须拔掉全部受电设备，详见上方高压风险。**「协议检测」中可选择 PD 固定 5、9、12、15 或 20 V，只适用于 USB 连接的 ATK-C2 Pro。二次确认后查询仪表支持的档位，收到支持回复后再次要求 3 秒连续 4 至 5.5 V、绝对电流低于 5 mA，才会发送一次选档命令。超时或回复不符时务必核对仪表和实际电压。未提供手动 PPS、EPR 或 QC 调压。指令参考 [Charge-Test 第 7 节](https://charge-test.com/tts-free-logging-software-for-usb-testers-electronic-loads-and-power-supplies/)。
- 新增功能通过模拟数据和文件测试。硬件兼容性仍需逐项用目标固件核验。布局回归测试覆盖七个工作页、空数据和采集中告警、两种窗口尺寸及高压提示的显示与隐藏。
