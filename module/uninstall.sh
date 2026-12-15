#!/system/bin/sh
# 卸载时恢复真实温度与热控标志
for z in /sys/class/thermal/thermal_zone*; do
    t=$(cat "$z/type" 2>/dev/null)
    case "$t" in
        battery|batt_temp|batt_therm|charger_therm|shell-thermal|vbat_sub_therm|conn_therm|conn_therm2)
            echo 0 > "$z/emul_temp" 2>/dev/null ;;
    esac
done
T=/sys/class/xm_power/charger/charger_thermal
[ -e "$T/wired_thermal_remove" ] && echo 0 > "$T/wired_thermal_remove" 2>/dev/null
[ -e "$T/wired_ctrl_limit" ] && echo 0 > "$T/wired_ctrl_limit" 2>/dev/null
for p in /proc/[0-9]*; do
    grep -qa "xiaomi_charge_boost/service.sh" "$p/cmdline" 2>/dev/null && kill "${p##*/}" 2>/dev/null
done
rm -f /data/local/tmp/xiaomi_charge_boost/service.pid
exit 0
