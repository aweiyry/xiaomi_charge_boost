#!/system/bin/sh
# Xiaomi Charge Boost v1.0
# 适用: 小米 HyperOS (xm_power 平台，如 M261DB / venice)
# 作用: 充电时持续放开 wired_ctrl_limit 热控档位、伪装充电相关温区、
#       维持快充电流上限，并记录充电功率日志。
# 关闭/拔出/卸载时恢复真实温度与 thermal_remove 标志。

MODDIR=${MODDIR:-${0%/*}}
[ -f "$MODDIR/disable" ] && exit 0

T_DIR=/sys/class/xm_power/charger/charger_thermal
C_DIR=/sys/class/xm_power/charger/charger_common
CTRL="$T_DIR/wired_ctrl_limit"
TREMOVE="$T_DIR/wired_thermal_remove"
CURR1="$T_DIR/wired_chg_curr"
CURR2="$T_DIR/wired_chg_curr2"
CURR35="$T_DIR/wired_chg_curr_35deg"

BATT=/sys/class/power_supply/battery
STATUS_P="$BATT/status"
TEMP_P="$BATT/temp"
VOLT_P="$BATT/voltage_now"
CURR_P="$BATT/current_now"
CAP_P="$BATT/capacity"
USB=/sys/class/power_supply/usb
USB_V_P="$USB/voltage_now"
USB_I_P="$USB/current_now"
REAL_TYPE="$C_DIR/real_type"

STATE_DIR=/data/local/tmp/xiaomi_charge_boost
PID_FILE="$STATE_DIR/service.pid"
RUNTIME_LOG="$STATE_DIR/runtime.log"
LOG_DIR=/sdcard/XiaomiChargeLogs

set_defaults() {
    ENABLE_BOOST=1
    ENABLE_CHARGE_LOG=1
    SAMPLE_INTERVAL=5
    POLL_INTERVAL=1
    FORCE_CTRL_LIMIT=1
    SET_THERMAL_REMOVE=1
    FORCE_MAX_CURR=1
    MAX_WIRED_CURR=18400000
    USE_FAKE_TEMP=1
    FAKE_TEMP=28000
    FAKE_TEMP_ON_UNPLUG=0
    TEMP_GUARD_C=480
    KILL_MI_THERMALD=0
    LOG_KEEP_COUNT=20
}

load_config() {
    [ -f "$MODDIR/config.prop" ] || return 1
    while IFS= read -r _line || [ -n "$_line" ]; do
        _line=$(printf '%s' "$_line" | tr -d '\r')
        case "$_line" in ''|\#*) continue ;; esac
        _k=${_line%%=*}
        _v=${_line#*=}
        case "$_k" in
            ENABLE_BOOST|ENABLE_CHARGE_LOG|SAMPLE_INTERVAL|POLL_INTERVAL|FORCE_CTRL_LIMIT|SET_THERMAL_REMOVE|FORCE_MAX_CURR|MAX_WIRED_CURR|USE_FAKE_TEMP|FAKE_TEMP|FAKE_TEMP_ON_UNPLUG|TEMP_GUARD_C|KILL_MI_THERMALD|LOG_KEEP_COUNT)
                eval "$_k=\$_v"
                ;;
        esac
    done < "$MODDIR/config.prop"
    return 0
}

validate_config() {
    case "$ENABLE_BOOST" in 0|1) ;; *) ENABLE_BOOST=1 ;; esac
    case "$ENABLE_CHARGE_LOG" in 0|1) ;; *) ENABLE_CHARGE_LOG=1 ;; esac
    case "$FORCE_CTRL_LIMIT" in 0|1) ;; *) FORCE_CTRL_LIMIT=1 ;; esac
    case "$SET_THERMAL_REMOVE" in 0|1) ;; *) SET_THERMAL_REMOVE=1 ;; esac
    case "$FORCE_MAX_CURR" in 0|1) ;; *) FORCE_MAX_CURR=1 ;; esac
    case "$USE_FAKE_TEMP" in 0|1) ;; *) USE_FAKE_TEMP=1 ;; esac
    case "$FAKE_TEMP_ON_UNPLUG" in 0|1) ;; *) FAKE_TEMP_ON_UNPLUG=0 ;; esac
    case "$KILL_MI_THERMALD" in 0|1) ;; *) KILL_MI_THERMALD=0 ;; esac
    case "$SAMPLE_INTERVAL" in ''|*[!0-9]*) SAMPLE_INTERVAL=5 ;; esac
    [ "$SAMPLE_INTERVAL" -lt 1 ] 2>/dev/null && SAMPLE_INTERVAL=5
    case "$POLL_INTERVAL" in ''|*[!0-9]*) POLL_INTERVAL=1 ;; esac
    [ "$POLL_INTERVAL" -lt 1 ] 2>/dev/null && POLL_INTERVAL=1
    [ "$POLL_INTERVAL" -gt 60 ] 2>/dev/null && POLL_INTERVAL=60
    case "$MAX_WIRED_CURR" in ''|*[!0-9]*) MAX_WIRED_CURR=18400000 ;; esac
    case "$TEMP_GUARD_C" in ''|*[!0-9]*) TEMP_GUARD_C=480 ;; esac
    case "$FAKE_TEMP" in ''|*[!0-9]*) FAKE_TEMP=28000 ;; esac
    [ "$FAKE_TEMP" -lt 0 ] 2>/dev/null && FAKE_TEMP=28000
    case "$LOG_KEEP_COUNT" in ''|*[!0-9]*) LOG_KEEP_COUNT=20 ;; esac
}

rt() {
    echo "$(date '+%m-%d %H:%M:%S') $*" >> "$RUNTIME_LOG" 2>/dev/null
    _n=$(wc -l < "$RUNTIME_LOG" 2>/dev/null | tr -d ' ')
    if [ -n "$_n" ] && [ "$_n" -gt 400 ] 2>/dev/null; then
        tail -n 200 "$RUNTIME_LOG" > "$RUNTIME_LOG.tmp" 2>/dev/null && mv "$RUNTIME_LOG.tmp" "$RUNTIME_LOG" 2>/dev/null
    fi
}

reload_config() {
    set_defaults
    load_config
    validate_config
    _cfg="$ENABLE_BOOST|$FORCE_CTRL_LIMIT|$SET_THERMAL_REMOVE|$FORCE_MAX_CURR|$USE_FAKE_TEMP|$FAKE_TEMP|$TEMP_GUARD_C|$KILL_MI_THERMALD|$SAMPLE_INTERVAL|$POLL_INTERVAL|$ENABLE_CHARGE_LOG|$MAX_WIRED_CURR|$FAKE_TEMP_ON_UNPLUG|$LOG_KEEP_COUNT"
    if [ "$_cfg" != "$_LAST_CFG" ]; then
        _LAST_CFG="$_cfg"
        rt "config: boost=$ENABLE_BOOST ctrl=$FORCE_CTRL_LIMIT therm_remove=$SET_THERMAL_REMOVE max_curr=$FORCE_MAX_CURR/$MAX_WIRED_CURR fake=$USE_FAKE_TEMP/$FAKE_TEMP keep=$FAKE_TEMP_ON_UNPLUG guard=$TEMP_GUARD_C kill=$KILL_MI_THERMALD poll=${POLL_INTERVAL}s sample=${SAMPLE_INTERVAL}s log=$ENABLE_CHARGE_LOG keep_logs=$LOG_KEEP_COUNT"
    fi
}

resolve_iin_node() {
    IIN_NODE=""
    for f in $(find /sys/devices/platform/soc -maxdepth 8 -name "in_current_*_iin_input" 2>/dev/null); do
        case "$f" in *pmih010x_iin*) IIN_NODE="$f"; return 0 ;; esac
    done
    for f in $(find /sys/devices/platform/soc -maxdepth 8 -name "in_current_*_iin_input" 2>/dev/null); do
        if [ -n "$(cat "$f" 2>/dev/null)" ]; then IIN_NODE="$f"; return 0; fi
    done
    return 1
}

read_input_current() {
    if [ -n "$IIN_NODE" ]; then
        v=$(cat "$IIN_NODE" 2>/dev/null)
        if [ -n "$v" ] && [ "$v" != "0" ]; then echo "$v"; return 0; fi
    fi
    cat "$USB_I_P" 2>/dev/null
}

get_protocol() {
    rt=$(cat "$REAL_TYPE" 2>/dev/null)
    case "$rt" in
        PD_PPS) echo "PD/PPS" ;;
        PD_DRP|PD) echo "PD" ;;
        SDP) echo "SDP" ;;
        CDP) echo "CDP" ;;
        DCP) echo "DCP" ;;
        SCP) echo "SCP" ;;
        VOOC|SUPERVOOC) echo "VOOC" ;;
        ''|Unknown|unknown) echo "未识别" ;;
        *) echo "$rt" ;;
    esac
}

get_screen_state() {
    _ws=$(dumpsys power 2>/dev/null | grep -m1 'mWakefulness=' | sed 's/.*mWakefulness=//' | awk '{print $1}')
    case "$_ws" in
        Awake) echo "亮屏" ;;
        Asleep) echo "息屏" ;;
        Dozing) echo "休眠" ;;
        *) echo "未知" ;;
    esac
}

calc_w() {
    awk "BEGIN { printf \"%.1f\", ($1 * $2) / 1000000000000 }"
}

apply_fake_temps() {
    [ "$USE_FAKE_TEMP" = "1" ] || return 0
    [ -n "$ZONES" ] || return 0
    for z in $ZONES; do
        cur=$(cat "$z/temp" 2>/dev/null)
        if [ -n "$cur" ] && [ "$cur" -ge $((FAKE_TEMP - 500)) ] 2>/dev/null && [ "$cur" -le $((FAKE_TEMP + 500)) ] 2>/dev/null; then
            continue
        fi
        t=$(cat "$z/type" 2>/dev/null)
        echo "$FAKE_TEMP" > "$z/emul_temp" 2>/dev/null
        now=$(cat "$z/temp" 2>/dev/null)
        if [ "$now" = "$FAKE_TEMP" ]; then
            rt "fake_temp $t: $cur -> $now"
        else
            rt "fake_temp FAILED $t: want $FAKE_TEMP got $now"
        fi
    done
    FAKE_ACTIVE=1
}

clear_fake_temps() {
    [ -n "$ZONES" ] || { FAKE_ACTIVE=0; return 0; }
    for z in $ZONES; do
        echo 0 > "$z/emul_temp" 2>/dev/null
    done
    if [ "$FAKE_ACTIVE" = "1" ]; then
        rt "fake temps cleared (real temps restored)"
    fi
    FAKE_ACTIVE=0
}

enforce_limits() {
    if [ "$FORCE_CTRL_LIMIT" = "1" ] && [ -e "$CTRL" ]; then
        v=$(cat "$CTRL" 2>/dev/null)
        if [ -n "$v" ] && [ "$v" != "0" ]; then
            echo 0 > "$CTRL" 2>/dev/null
            nv=$(cat "$CTRL" 2>/dev/null)
            CTRL_WRITES=$((CTRL_WRITES + 1))
            rt "ctrl_limit $v -> $nv (count=$CTRL_WRITES)"
        fi
    fi
    if [ "$SET_THERMAL_REMOVE" = "1" ] && [ -e "$TREMOVE" ]; then
        v=$(cat "$TREMOVE" 2>/dev/null)
        if [ "$v" != "1" ]; then
            echo 1 > "$TREMOVE" 2>/dev/null
            rt "wired_thermal_remove $v -> $(cat "$TREMOVE" 2>/dev/null)"
        fi
    fi
    if [ "$FORCE_MAX_CURR" = "1" ]; then
        for f in "$CURR1" "$CURR2" "$CURR35"; do
            [ -e "$f" ] || continue
            v=$(cat "$f" 2>/dev/null)
            case "$v" in ''|*[!0-9]*) continue ;; esac
            if [ "$v" -lt "$MAX_WIRED_CURR" ] 2>/dev/null; then
                echo "$MAX_WIRED_CURR" > "$f" 2>/dev/null
                nv=$(cat "$f" 2>/dev/null)
                rt "curr $(basename $f) $v -> $nv"
            fi
        done
    fi
}

kill_mi_thermald() {
    for p in /proc/[0-9]*; do
        [ -r "$p/cmdline" ] || continue
        _c=$(tr '\0' ' ' < "$p/cmdline" 2>/dev/null)
        case "$_c" in
            *mi_thermald*)
                if kill "${p##*/}" 2>/dev/null; then rt "killed mi_thermald pid ${p##*/}"; fi
                ;;
        esac
    done
}

prune_logs() {
    [ "$LOG_KEEP_COUNT" -gt 0 ] 2>/dev/null || return 0
    [ -d "$LOG_DIR" ] || return 0
    ls -1t "$LOG_DIR"/*.log 2>/dev/null | tail -n +$((LOG_KEEP_COUNT + 1)) | while read -r f; do
        rm -f "$f" 2>/dev/null
    done
}

# ---------- 充电日志（Y700 风格报告） ----------
MODULE_VERSION=$(grep '^version=' "$MODDIR/module.prop" 2>/dev/null | head -n1 | cut -d= -f2)
[ -n "$MODULE_VERSION" ] || MODULE_VERSION="v1.1"
DEVICE_LABEL="$(getprop ro.product.model 2>/dev/null) / $(getprop ro.product.device 2>/dev/null)"
SYS_LABEL="HyperOS $(getprop ro.mi.os.version.name 2>/dev/null) / Android $(getprop ro.build.version.release 2>/dev/null)"

fmt1() { echo "$1" | awk '{printf "%.1f", $1}'; }
fmt2() { echo "$1" | awk '{printf "%.2f", $1}'; }
fmt_ua() { echo "$1" | awk '{printf "%.2fA", $1/1000000}'; }
fmt_uv() { echo "$1" | awk '{printf "%.2f", $1/1000000}'; }
temp_c() { echo "$1" | awk '{printf "%.1f", $1/10}'; }
fake_c() { echo "$1" | awk '{printf "%.1f", $1/1000}'; }
fmt_curr() {
    _v=$(cat "$1" 2>/dev/null)
    if [ -z "$_v" ]; then echo "?"; return 0; fi
    fmt_ua "$_v"
}

CHARGING_START_TIME=""
CHARGING_START_TS=0
CHARGING_START_CAP=0
SESSION_FILE=""
CHARGE_PROTOCOL="未识别"
SCREEN_AT_START="未知"
POWER_SUM=0
POWER_COUNT=0
POWER_PEAK=0
TEMP_SUM=0
TEMP_COUNT=0
TEMP_PEAK=0
IN_SUM=0
IN_COUNT=0
IN_PEAK=0
IN_V_PEAK=0
CURR_PEAK=0
GUARD_HITS=0
STAGE_DIR="$STATE_DIR/stages"
mkdir -p "$STATE_DIR" "$STAGE_DIR" "$LOG_DIR" 2>/dev/null

flush_charging_log() {
    final=$1
    [ -n "$final" ] || final=0
    [ -z "$SESSION_FILE" ] && return 0
    now_s=$(date +%s)
    elapsed=$((now_s - CHARGING_START_TS))
    [ "$elapsed" -lt 0 ] && elapsed=0
    emin=$((elapsed / 60))
    esec=$((elapsed % 60))
    cap=$(cat "$CAP_P" 2>/dev/null); [ -z "$cap" ] && cap=0
    charged=$((cap - CHARGING_START_CAP)); [ "$charged" -lt 0 ] && charged=0
    if [ "$POWER_COUNT" -eq 0 ] 2>/dev/null; then
        if [ "$final" = "1" ]; then return 0; fi
        {
            echo "=========================================="
            echo "       小米快充解锁 充电日志"
            echo "=========================================="
            echo ""
            echo "【充电进行中】"
            echo "  模块版本:   $MODULE_VERSION"
            echo "  设备:       $DEVICE_LABEL"
            echo "  系统:       $SYS_LABEL"
            echo "  充电协议:   $CHARGE_PROTOCOL"
            echo "  开始屏幕:   $SCREEN_AT_START"
            echo "  开始时间:   $CHARGING_START_TIME"
            echo "  开始电量:   $CHARGING_START_CAP%"
            echo "  当前电量:   $cap%"
            echo ""
            echo "  (充电结束后将更新完整统计)"
            echo "=========================================="
        } > "$SESSION_FILE"
        return 0
    fi
    avg_p=$(echo "$POWER_SUM $POWER_COUNT" | awk '{printf "%.1f", $1/$2}')
    avg_t=0
    [ "$TEMP_COUNT" -gt 0 ] 2>/dev/null && avg_t=$(echo "$TEMP_SUM $TEMP_COUNT" | awk '{printf "%.1f", $1/$2/10}')
    peak_t=$(echo "$TEMP_PEAK" | awk '{printf "%.1f", $1/10}')
    {
        echo "=========================================="
        echo "       小米快充解锁 充电日志"
        echo "=========================================="
        echo ""
        if [ "$final" = "1" ]; then echo "【基本信息】"; else echo "【充电进行中】"; fi
        echo "  模块版本:   $MODULE_VERSION"
        echo "  设备:       $DEVICE_LABEL"
        echo "  系统:       $SYS_LABEL"
        echo "  充电协议:   $CHARGE_PROTOCOL"
        echo "  开始屏幕:   $SCREEN_AT_START"
        echo "  开始时间:   $CHARGING_START_TIME"
        if [ "$final" = "1" ]; then
            echo "  结束时间:   $(date '+%Y-%m-%d %H:%M:%S')"
            echo "  充电时长:   约 $emin分$esec秒"
        else
            echo "  当前时间:   $(date '+%Y-%m-%d %H:%M:%S')"
            echo "  已充时长:   约 $emin分$esec秒"
        fi
        echo ""
        echo "  开始电量:   $CHARGING_START_CAP%"
        echo "  当前电量:   $cap%"
        echo "  已充入:     $charged%"
        echo "  温控限流:   wired_ctrl_limit=$(cat "$CTRL" 2>/dev/null) (累计压回 $CTRL_WRITES 次)"
        echo "  电流上限:   $(fmt_curr "$CURR1") / $(fmt_curr "$CURR2") / $(fmt_curr "$CURR35") (wired/curr2/35deg)"
        echo ""
        echo "【功率统计】"
        echo "  电池峰值功率: $(fmt1 "$POWER_PEAK")W"
        echo "  电池平均功率: $(fmt1 "$avg_p")W"
        echo "  电池峰值电流: $(fmt_ua "$CURR_PEAK")"
        if [ "$IN_COUNT" -gt 0 ] 2>/dev/null; then
            in_avg=$(echo "$IN_SUM $IN_COUNT" | awk '{printf "%.1f", $1/$2}')
            echo "  输入峰值功率: $(fmt1 "$IN_PEAK")W"
            echo "  输入平均功率: $(fmt1 "$in_avg")W"
        else
            echo "  输入功率:   不可读(PPS快充下平台不提供输入电流)"
            [ "$IN_V_PEAK" -gt 0 ] 2>/dev/null && echo "  输入电压峰值: $(fmt_uv "$IN_V_PEAK")V (PPS档位)"
        fi
        echo ""
        echo "【温度统计】"
        echo "  峰值温度:   $(fmt1 "$peak_t")C"
        echo "  平均温度:   $(fmt1 "$avg_t")C"
        echo "  温度保险:   $(temp_c "$TEMP_GUARD_C")C (命中 $GUARD_HITS 次)"
        echo "  伪装温度:   $(fake_c "$FAKE_TEMP")C"
        if [ "$final" = "1" ]; then
            echo ""
            echo "【分阶段详情】"
            echo "----------------------------------------"
            for STAGE in 0 5 10 15 20 25 30 35 40 45 50 55 60 65 70 75 80 85 90 95; do
                RAWF="$STAGE_DIR/s$STAGE.raw"
                [ -f "$RAWF" ] || continue
                SS=0; PSUM=0; PPEAK=0; TSUM=0; TPEAK=0
                while IFS='|' read -r TS PW TC; do
                    [ -n "$TS" ] || continue
                    SS=$((SS + 1))
                    if [ -n "$PW" ] && [ "$PW" != "0.0" ]; then
                        PSUM=$(echo "$PSUM $PW" | awk '{printf "%.1f", $1+$2}')
                        [ "$(echo "$PW $PPEAK" | awk '{print ($1>$2)}')" = "1" ] && PPEAK=$PW
                    fi
                    if [ -n "$TC" ] && [ "$TC" -gt 0 ] 2>/dev/null && [ "$TC" -lt 1000 ] 2>/dev/null; then
                        TSUM=$((TSUM + TC))
                        [ "$TC" -gt "$TPEAK" ] && TPEAK=$TC
                    fi
                done < "$RAWF"
                [ "$SS" -eq 0 ] && continue
                PAVG=$(echo "$PSUM $SS" | awk '{printf "%.1f", $1/$2}')
                TAVG=$(echo "$TSUM $SS" | awk '{printf "%.1f", $1/$2/10}')
                echo "  $STAGE% | 采样=$SS | 峰值=$(fmt1 "$PPEAK")W 均值=$(fmt1 "$PAVG")W | 峰温=$(temp_c "$TPEAK")C 均温=$(fmt1 "$TAVG")C"
            done
        fi
        echo ""
        echo "=========================================="
        echo "  采样: $POWER_COUNT 次 / $SAMPLE_INTERVAL 秒"
        echo "=========================================="
    } > "$SESSION_FILE"
}

start_session() {
    _cap=$(cat "$CAP_P" 2>/dev/null)
    [ -z "$_cap" ] && _cap=0
    CHARGING_START_CAP=$_cap
    CHARGING_START_TS=$(date +%s)
    CHARGING_START_TIME=$(date '+%Y-%m-%d %H:%M:%S')
    SCREEN_AT_START=$(get_screen_state)
    CHARGE_PROTOCOL=$(get_protocol)
    POWER_SUM=0; POWER_COUNT=0; POWER_PEAK=0
    TEMP_SUM=0; TEMP_COUNT=0; TEMP_PEAK=0
    IN_SUM=0; IN_COUNT=0; IN_PEAK=0; IN_V_PEAK=0
    CURR_PEAK=0
    GUARD_HITS=0
    rm -f "$STAGE_DIR"/* 2>/dev/null
    SESSION_FILE=""
    if [ "$ENABLE_CHARGE_LOG" = "1" ]; then
        SESSION_FILE="$LOG_DIR/$(date '+%Y.%m.%d.%H.%M.%S').log"
        flush_charging_log 0
    fi
    rt "charging start cap=$_cap% protocol=$CHARGE_PROTOCOL screen=$SCREEN_AT_START log=$SESSION_FILE"
}

sample_charge() {
    [ "$ENABLE_CHARGE_LOG" = "1" ] || return 0
    [ -n "$SESSION_FILE" ] || return 0
    _cap=$(cat "$CAP_P" 2>/dev/null); [ -z "$_cap" ] && _cap=0
    _traw=$(cat "$TEMP_P" 2>/dev/null); [ -z "$_traw" ] && _traw=0
    _v=$(cat "$VOLT_P" 2>/dev/null); [ -z "$_v" ] && _v=0
    _i=$(cat "$CURR_P" 2>/dev/null); [ -z "$_i" ] && _i=0
    _i=$(echo "$_i" | tr -d '-')
    _uv=$(cat "$USB_V_P" 2>/dev/null); [ -z "$_uv" ] && _uv=0
    _ui=$(read_input_current); [ -z "$_ui" ] && _ui=0
    _ui=$(echo "$_ui" | tr -d '-')
    _p=$(get_protocol)
    if [ -n "$_p" ] && [ "$_p" != "未识别" ]; then CHARGE_PROTOCOL=$_p; fi
    _pb=$(calc_w "$_v" "$_i")
    _pi=$(calc_w "$_uv" "$_ui")
    if [ -n "$_pb" ] && [ "$_pb" != "0.0" ]; then
        POWER_SUM=$(echo "$POWER_SUM $_pb" | awk '{printf "%.1f", $1+$2}')
        POWER_COUNT=$((POWER_COUNT + 1))
        POWER_PEAK=$(echo "$_pb $POWER_PEAK" | awk '{print ($1>$2)?$1:$2}')
    fi
    [ "$_i" -gt "$CURR_PEAK" ] 2>/dev/null && CURR_PEAK=$_i
    IN_OK=0
    if [ -n "$_pi" ] && [ "$_pi" != "0.0" ]; then
        case "$CHARGE_PROTOCOL" in
            *PPS*|PD*) IN_OK=$(echo "$_pi $_pb" | awk '{print ($1 >= $2 * 0.5)?1:0}') ;;
            *) IN_OK=1 ;;
        esac
    fi
    if [ "$IN_OK" = "1" ]; then
        IN_SUM=$(echo "$IN_SUM $_pi" | awk '{printf "%.1f", $1+$2}')
        IN_COUNT=$((IN_COUNT + 1))
        IN_PEAK=$(echo "$_pi $IN_PEAK" | awk '{print ($1>$2)?$1:$2}')
    fi
    [ "$_uv" -gt "$IN_V_PEAK" ] 2>/dev/null && IN_V_PEAK=$_uv
    if [ "$_traw" -gt 0 ] 2>/dev/null && [ "$_traw" -lt 1000 ] 2>/dev/null; then
        TEMP_SUM=$((TEMP_SUM + _traw))
        TEMP_COUNT=$((TEMP_COUNT + 1))
        [ "$_traw" -gt "$TEMP_PEAK" ] && TEMP_PEAK=$_traw
    fi
    STAGE=$((_cap / 5 * 5))
    echo "$(date '+%H:%M:%S')|$_pb|$_traw" >> "$STAGE_DIR/s$STAGE.raw"
    [ "$POWER_COUNT" -gt 0 ] 2>/dev/null && [ $((POWER_COUNT % 6)) -eq 0 ] && flush_charging_log 0
}

finalize_session() {
    [ -n "$SESSION_FILE" ] || return 0
    [ -f "$SESSION_FILE" ] || { SESSION_FILE=""; return 0; }
    flush_charging_log 1
    _end=$(date +%s)
    _dur=$((_end - CHARGING_START_TS))
    _cap=$(cat "$CAP_P" 2>/dev/null)
    rt "charging end: $CHARGING_START_CAP%->$_cap% duration="$_dur"s peak=$(fmt1 "$POWER_PEAK")W log=$SESSION_FILE"
    prune_logs
    SESSION_FILE=""
}

cleanup() {
    trap '' EXIT TERM INT
    clear_fake_temps
    if [ -e "$TREMOVE" ] && [ "$(cat "$TREMOVE" 2>/dev/null)" = "1" ]; then
        echo 0 > "$TREMOVE" 2>/dev/null
    fi
    rm -f "$PID_FILE"
    rt "service stopped, thermal restored"
    exit 0
}

# ---------- 启动 ----------
mkdir -p "$STATE_DIR" "$LOG_DIR" 2>/dev/null

_i=0
while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ]; do
    sleep 1
    _i=$((_i + 1))
    [ "$_i" -gt 180 ] && break
done
sleep 5

if [ -f "$PID_FILE" ]; then
    _old=$(cat "$PID_FILE" 2>/dev/null)
    if [ -n "$_old" ] && [ -d "/proc/$_old" ] && grep -qa "xiaomi_charge_boost/service.sh" "/proc/$_old/cmdline" 2>/dev/null; then
        exit 0
    fi
fi
echo $$ > "$PID_FILE"
trap cleanup EXIT TERM INT

ZONES=""
for z in /sys/class/thermal/thermal_zone*; do
    [ -e "$z/emul_temp" ] || continue
    t=$(cat "$z/type" 2>/dev/null)
    case "$t" in
        battery|batt_temp|batt_therm|charger_therm|shell-thermal|vbat_sub_therm|conn_therm|conn_therm2)
            ZONES="$ZONES $z" ;;
    esac
done

resolve_iin_node
set_defaults
LAST_CFG=""
reload_config

LAST_RELOAD=0
LAST_KILL=0
CTRL_WRITES=0
CHARGING=0
BOOSTING=0
GUARDED=0
FAKE_ACTIVE=0

rt "service start pid=$$ model=$(getprop ro.product.model 2>/dev/null) device=$(getprop ro.product.device 2>/dev/null) zones=[$ZONES] iin=${IIN_NODE:-none}"

while true; do
    NOW_S=$(date +%s)
    SAMPLE_DUE=0
    _since=$((NOW_S - LAST_RELOAD))
    if [ "$_since" -ge "$SAMPLE_INTERVAL" ]; then
        reload_config
        LAST_RELOAD=$NOW_S
        SAMPLE_DUE=1
    fi

    STATUS=$(cat "$STATUS_P" 2>/dev/null)
    TEMP=$(cat "$TEMP_P" 2>/dev/null)
    case "$TEMP" in ''|*[!0-9-]*) TEMP=0 ;; esac

    if [ "$STATUS" = "Charging" ]; then
        if [ "$CHARGING" != "1" ]; then
            CHARGING=1
            start_session
        fi

        # 真实电池温度保险
        _guard_hit=0
        if [ "$TEMP_GUARD_C" -gt 0 ] 2>/dev/null && [ "$TEMP" -ge "$TEMP_GUARD_C" ] 2>/dev/null; then
            _guard_hit=1
        fi
        if [ "$_guard_hit" = "1" ] && [ "$GUARDED" != "1" ]; then
            GUARDED=1
            GUARD_HITS=$((GUARD_HITS + 1))
            if [ "$BOOSTING" = "1" ] || [ "$FAKE_ACTIVE" = "1" ]; then
                clear_fake_temps
                if [ "$(cat "$TREMOVE" 2>/dev/null)" = "1" ]; then echo 0 > "$TREMOVE" 2>/dev/null; fi
                BOOSTING=0
            fi
            rt "TEMP_GUARD ON: battery=${TEMP} (0.1C) >= ${TEMP_GUARD_C}; thermal control restored"
        elif [ "$GUARDED" = "1" ] && { [ "$TEMP_GUARD_C" -le 0 ] || [ "$TEMP" -le $((TEMP_GUARD_C - 20)) ]; }; then
            GUARDED=0
            rt "TEMP_GUARD OFF: battery=${TEMP} (0.1C); boost resuming"
        fi

        if [ "$ENABLE_BOOST" = "1" ] && [ "$GUARDED" != "1" ]; then
            if [ "$BOOSTING" != "1" ]; then
                BOOSTING=1
                if [ "$USE_FAKE_TEMP" = "1" ]; then apply_fake_temps; fi
                rt "boost ON: ctrl=$FORCE_CTRL_LIMIT remove=$SET_THERMAL_REMOVE max_curr=$FORCE_MAX_CURR/$MAX_WIRED_CURR fake=$USE_FAKE_TEMP/$FAKE_TEMP guard=$TEMP_GUARD_C"
            fi
            if [ "$SAMPLE_DUE" = "1" ]; then
                if [ "$USE_FAKE_TEMP" = "1" ]; then
                    apply_fake_temps
                elif [ "$FAKE_ACTIVE" = "1" ]; then
                    clear_fake_temps
                fi
            fi
            enforce_limits
            if [ "$KILL_MI_THERMALD" = "1" ]; then
                _since_kill=$((NOW_S - LAST_KILL))
                if [ "$_since_kill" -ge 60 ]; then kill_mi_thermald; LAST_KILL=$NOW_S; fi
            fi
        else
            if [ "$BOOSTING" = "1" ]; then
                clear_fake_temps
                if [ "$(cat "$TREMOVE" 2>/dev/null)" = "1" ]; then echo 0 > "$TREMOVE" 2>/dev/null; fi
                BOOSTING=0
                rt "boost OFF: enable=$ENABLE_BOOST guarded=$GUARDED"
            fi
        fi

        if [ "$SAMPLE_DUE" = "1" ]; then sample_charge; fi
    else
        if [ "$CHARGING" = "1" ]; then
            finalize_session
            CHARGING=0
        fi
        if [ "$BOOSTING" = "1" ] || [ "$GUARDED" = "1" ] || [ "$FAKE_ACTIVE" = "1" ]; then
            if [ "$FAKE_TEMP_ON_UNPLUG" != "1" ]; then clear_fake_temps; fi
            if [ "$(cat "$TREMOVE" 2>/dev/null)" = "1" ]; then echo 0 > "$TREMOVE" 2>/dev/null; fi
            BOOSTING=0
            GUARDED=0
            rt "not charging: boost restored (fake_keep=$FAKE_TEMP_ON_UNPLUG)"
        fi
    fi

    sleep "$POLL_INTERVAL"
done
