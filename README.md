# 小米快充解锁 (Xiaomi Charge Boost) v1.1

面向小米 HyperOS / xm_power 充电平台的 KernelSU / Magisk 模块。针对 M261DB（小米 18 / venice）实测的节点编写，其他使用 `/sys/class/xm_power/charger/charger_thermal/` 的小米机型可直接尝试。

> 最新模块下载：见本仓库 [Releases](https://github.com/aweiyry/xiaomi_charge_boost/releases/latest)。模块源码在 `module/` 目录。

| 组成 | 说明 |
|---|---|
| `module/` | KernelSU / Magisk 模块源码（打包成 zip 刷入） |
| `README.md` | 原理、安装、配置、日志说明与排查 |

## 为什么充不快（这台机器的实测）

- 充电器、线、PD/PPS 握手都正常（`real_type=PD_PPS`、`power_max=100`、`quick_charge_type=4`）。
- 电池温度到 37–39°C 后，小米热控把 `wired_ctrl_limit` 往上抬（0/4/6/10/12），`ibat` 被压到 2000mA 档（屏幕亮着时整机约 7–10W）。
- 熄屏后 CPU 降下来、电池略降温，热控松手，输入功率可到 46W 左右。
- 所以瓶颈不是充电器，是 HyperOS 的充电热控档位 + 温区温度上报。

## 模块做了什么

1. 充电时轮询 `wired_ctrl_limit`（默认每秒），一旦被写高就立即写回 0（0 = 不限流）。60 秒实测：系统不会主动覆盖这个值，但热控触发时会写，所以必须持续守着。
2. 充电时向 8 个充电相关温区写 `emul_temp=FAKE_TEMP`（默认 28000 = 28°C），让 `mi_thermald` / thermal HAL 看到的是低温，不再继续降档：
   `battery`、`batt_temp`、`batt_therm`、`charger_therm`、`shell-thermal`、`vbat_sub_therm`、`conn_therm`、`conn_therm2`
3. 充电时把 `wired_thermal_remove` 置 1，把 `wired_chg_curr` / `wired_chg_curr2` / `wired_chg_curr_35deg` 维持在 `MAX_WIRED_CURR`（默认 18400000，该机实测 22000000 会被驱动钳回 18400000）。
4. 电池温度保险：读取真实 `/sys/class/power_supply/battery/temp`（不受 emul_temp 影响），达到 `TEMP_GUARD_C` 时临时撤销伪装、放松限流，回落后自动恢复。默认 480 = 48.0°C；设 0 可关闭。
5. 拔线 / 关闭总开关 / 进程退出 / 卸载时，所有温区写 `emul_temp=0` 恢复真实温度，`wired_thermal_remove` 复位 0。
6. 配置热重载：改 `config.prop` 后最多 `SAMPLE_INTERVAL` 秒生效，不用重启。
7. 充电日志（v1.1 起为 Y700 模块风格的中文报告）：`/sdcard/XiaomiChargeLogs/YYYY.MM.DD.HH.MM.SS.log`，充电中每 30 秒刷新一次统计，结束时生成含 0%、5%…95% 分阶段详情与峰值/均值的完整报告。

## 安装

1. 从 [Releases](https://github.com/aweiyry/xiaomi_charge_boost/releases/latest) 下载 `xiaomi_charge_boost_v1.1.zip`（或把 `module/` 目录自行打包成 zip）。
2. KernelSU / Magisk 管理器里模块 → 从本地安装 → 选 zip → 重启。
3. 重启后插上原装 100W 充电器，几秒内生效。

确认模块在跑：

```sh
su -c 'cat /data/local/tmp/xiaomi_charge_boost/runtime.log'
su -c 'cat /sys/class/xm_power/charger/charger_thermal/wired_ctrl_limit'
su -c 'cat /sys/class/power_supply/usb/current_now'   # µA
su -c 'cat /sys/class/power_supply/usb/voltage_now'   # µV
```

亮屏 / 熄屏各测 1–2 分钟看日志里的“电池功率”“输入功率”和 `ctrl_limit` 是否保持 0。

## 配置（`/data/adb/modules/xiaomi_charge_boost/config.prop`）

| 键 | 默认 | 说明 |
|---|---|---|
| ENABLE_BOOST | 1 | 总开关 |
| ENABLE_CHARGE_LOG | 1 | 充电日志 |
| SAMPLE_INTERVAL | 5 | 日志采样 / 配置重载间隔（秒） |
| POLL_INTERVAL | 1 | 轮询热控节点间隔（秒） |
| FORCE_CTRL_LIMIT | 1 | 持续把 wired_ctrl_limit 写 0 |
| SET_THERMAL_REMOVE | 1 | 充电时 wired_thermal_remove=1，退出复位 0 |
| FORCE_MAX_CURR | 1 | 维持快充电流上限 |
| MAX_WIRED_CURR | 18400000 | 电流上限值（该机实测硬件上限） |
| USE_FAKE_TEMP | 1 | 温区温度伪装 |
| FAKE_TEMP | 28000 | 伪装温度（毫摄氏度） |
| FAKE_TEMP_ON_UNPLUG | 0 | 1 = 拔线后保留伪装温度 |
| TEMP_GUARD_C | 480 | 电池温度保险（0.1°C），0 = 关闭 |
| KILL_MI_THERMALD | 0 | 1 = 每 60 秒杀 mi_thermald |
| LOG_KEEP_COUNT | 20 | 日志保留份数 |

改完保存即热重载：

```sh
su -c 'sed -i "s/^TEMP_GUARD_C=.*/TEMP_GUARD_C=0/" /data/adb/modules/xiaomi_charge_boost/config.prop'
```

## 排查

| 现象 | 检查 |
|---|---|
| ctrl_limit 仍被抬高 | 看 runtime.log 里有没有 `ctrl_limit x -> y`；写失败说明权限/SELinux 不允许，检查 KernelSU root |
| 温度伪装没生效 | log 里 `fake_temp FAILED`；`cat /sys/class/thermal/thermal_zone60/temp` 是否等于 FAKE_TEMP |
| 充到 48°C 后掉速 | 温度保险触发，正常；要更激进把 TEMP_GUARD_C 调大或设 0 |
| 开机没跑 | `ls /data/adb/modules/xiaomi_charge_boost`；`cat /data/local/tmp/xiaomi_charge_boost/runtime.log` |
| 想彻底还原 | 管理器里卸载模块并重启；或手动：`for z in /sys/class/thermal/thermal_zone*; do echo 0 > $z/emul_temp; done; echo 0 > /sys/class/xm_power/charger/charger_thermal/wired_thermal_remove` |

## 已知边界

- 改装的是热控策略，不是充电协议；电量 80% 以上进入涓流、电池本身温度高到硬件保护阈值时仍会降功率/停充。
- 长时间高温快充对电池循环寿命有影响；温度保险默认开着，介意速度可调到 50°C 以上或关掉。
- 只针对 `/sys/class/xm_power/charger/charger_thermal/` 节点；非 xm_power 平台的小米机型需改 `service.sh` 顶部路径。

## 已知读数限制

- 原装 100W（PD/PPS 高压）下，输入电流 IIO 节点 `in_current_pmih010x_iin_input` 会读到 0，日志里 `Iin`、`Win` 两列因此失真（显示 0.0–0.1W）。
- 判断实际充电速度以 `W` 列（电池侧 Vbat×Ibat）为准；该列在本次 28%→60% 测试中平均 48.5W、峰值 68.0W。

## 充电日志怎么看

日志在 `/sdcard/XiaomiChargeLogs/YYYY.MM.DD.HH.MM.SS.log`，一次充电一个文件，内容是可读的中文报告，不再是原始数据列。

- **【充电进行中】**（充电时每 30 秒刷新）：模块版本 / 设备 / 系统 / 充电协议 / 开始屏幕 / 开始时间 / 当前时间 / 已充时长 / 开始电量→当前电量 / 温控限流 `wired_ctrl_limit`（含模块累计压回次数）/ 电流上限 `wired/curr2/35deg` / 功率统计 / 温度统计。
- **【基本信息】**（充电结束后的完整报告）：开始/结束时间、充电时长、电量变化、温控限流与累计压回次数、电流上限。
- **【功率统计】**：电池峰值功率、电池平均功率、电池峰值电流、输入功率（PD/PPS 高压下平台不提供输入电流，会显示“不可读”）、输入电压峰值（PPS 档位）。
- **【温度统计】**：峰值温度 / 平均温度 / 温度保险（默认 48.0°C）命中次数 / 伪装温度（默认 28.0°C）。
- **【分阶段详情】**：按电量 30%、35%、40% … 每 5% 一段，列出该段采样数、功率峰值/均值、温度峰值/均值，直接看出哪一段掉速。
- 末尾 `采样: N 次 / 5 秒`。

看快充效果只盯三个数：**电池峰值功率**、**电池平均功率**、**峰值温度**。输入功率显示 0 或“不可读”是 PPS 快充下采集节点的已知限制，不代表没有快充；真实进电池的功率是 `Vbat × Ibat`（电池峰值/平均功率）。

示例（节选）：

```
【功率统计】
  电池峰值功率: 68.0W
  电池平均功率: 48.5W
  电池峰值电流: 16.04A
  输入功率:   不可读(PPS快充下平台不提供输入电流)
  输入电压峰值: 18.67V (PPS档位)

【温度统计】
  峰值温度:   45.6C
  平均温度:   30.1C
  温度保险:   48.0C (命中 0 次)
  伪装温度:   28.0C

【分阶段详情】
  30% | 采样=12 | 峰值=68.0W 均值=52.1W | 峰温=32.6C 均温=31.8C
  35% | 采样=12 | 峰值=55.2W 均值=49.8W | 峰温=39.9C 均温=37.2C
```

旧的 `DATA,...` 原始行不再写入；v1.0 的旧日志文件仍保留在目录中，只是不参与新的统计。
