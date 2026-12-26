#!/system/bin/sh
# 组件上传拦截（移植自「隐私护盾 v1.7」作者 明月清心）
#   v1.6 起默认改「端口模式」：只拦云端上报用的端口（80/443/8080/8443），
#   不再把目标组件的公网出站整条掐死 —— 小米互传/电脑管家互联走随机端口或局域网 443，
#   旧的全拦模式会把它们一起误伤（用户实测「模块开着就联不上」）。
#   v1.7：共享系统 UID（<10000，如高通 SystemHelper 与 system 共用 1000）直接跳过，
#         按 UID 拦等于把整个 system 出口掐了。默认目标也去掉高通那个。
#   历史方案还叠加 appops 限制；旧状态归属未确认，当前不能保证完整撤销。
#   原模块的 hosts 文件没有带过来（会和本模块的 hosts 冲突）。
# 现有规则缺少可验证的归属，禁止自动修改或清除；尤其不能加载可能
# 包含任意 shell 代码的旧配置。冻结发生在任何配置读取和外部命令之前。
case "$1" in
  enable|disable|apply|clear|guard)
    echo 'safety-blocked: 防火墙规则归属不可确认；现有规则和备份已保留，请人工核查。' >&2
    echo 'risk: 按 UID 拦截可能影响共享 UID 的其他应用，并可能中断网络；冻结不代表已有规则已移除。' >&2
    exit 1 ;;
  uninstall-restore)
    # 仅供卸载恢复：只按已验证的旧备份还原 appops 与组件启用状态。
    # 不 source firewall.conf，不猜 iptables/nft 规则归属，不修改冻结的普通命令。
    _bak=${ADB_DATA:-/data/adb/ksu_adblock}/firewall_bak
    if [ ! -d "$_bak" ] || [ -L "$_bak" ] || [ ! -f "$_bak/.done" ] || [ ! -s "$_bak/pkgs.txt" ]; then
      echo 'no-verified-backup'
      exit 0
    fi
    _fail=0
    while IFS= read -r _pkg; do
      [ -n "$_pkg" ] || continue
      case "$_pkg" in *[!A-Za-z0-9_.]*) _fail=1; continue ;; esac
      _f=$_bak/appops.$_pkg
      if [ -s "$_f" ] && [ ! -L "$_f" ]; then
        _parsed=0
        while IFS=': ' read -r _op _mode _rest; do
          case "$_op" in ''|*[!A-Za-z0-9_]*) continue ;; esac
          case "$_mode" in
            allow*) _mode=allow ;;
            ignore*) _mode=ignore ;;
            deny*) _mode=deny ;;
            default*) _mode=default ;;
            *) continue ;;
          esac
          _parsed=1
          cmd appops set "$_pkg" "$_op" "$_mode" >/dev/null 2>&1 || _fail=1
        done < "$_f"
        [ "$_parsed" = 1 ] || _fail=1
      else
        _fail=1
      fi
      if [ -f "$_bak/changed.disable.$_pkg" ] && [ "$(cat "$_bak/state.$_pkg" 2>/dev/null)" = enabled ]; then
        pm enable --user 0 "$_pkg" >/dev/null 2>&1 || _fail=1
      fi
    done < "$_bak/pkgs.txt"
    if [ "$_fail" = 0 ]; then
      rm -f "${ADB_DATA:-/data/adb/ksu_adblock}/firewall.enable"
      echo restored
      exit 0
    fi
    echo 'fail:appops-or-component-restore'
    exit 1 ;;
  status)
    echo 'safety=blocked'
    echo 'backend=unknown'
    echo 'enabled=unknown'
    echo 'rules=unknown'
    echo 'marker=unknown'
    echo 'risk_shared_uid=unknown'
    echo 'risk_network_interruption=unknown'
    echo 'existing_rules_removed=unknown'
    exit 0 ;;
  config)
    echo 'safety=blocked'
    echo 'config=unknown'
    exit 0 ;;
  diagnose)
    # Presence only: these legacy artifacts are not proof of rule ownership,
    # effective rules, or successful restoration. Never open/source them.
    _data=${ADB_DATA:-/data/adb/ksu_adblock}
    echo 'safety=blocked'
    echo 'diagnosis=presence-only'
    if [ -d "$_data" ] && [ -r "$_data" ] && [ -x "$_data" ]; then
      for _item in firewall.enable firewall.conf firewall_bak; do
        case "$_item" in
          firewall.enable) _key=legacy_marker ;;
          firewall.conf) _key=legacy_config ;;
          firewall_bak) _key=legacy_backup ;;
        esac
        if [ -e "$_data/$_item" ] || [ -L "$_data/$_item" ]; then
          echo "$_key=present"
        else
          echo "$_key=not-observed"
        fi
      done
    else
      echo 'legacy_marker=unknown'
      echo 'legacy_config=unknown'
      echo 'legacy_backup=unknown'
    fi
    echo 'effective_rules=unknown'
    echo 'rule_ownership=unknown'
    echo 'restoration=unknown'
    exit 0 ;;
  *) echo 'usage: firewall.sh enable|disable|apply|clear|guard|status|config|diagnose'; exit 1 ;;
esac
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
EN=$DATA/firewall.enable
COUNT=$DATA/firewall.count
CONF=$DATA/firewall.conf
BAK=$DATA/firewall_bak

# ---- 默认配置（可被 $DATA/firewall.conf 覆盖）----
TARGET_PACKAGES="
com.miui.guardprovider
com.mobiletools.systemhelper
"
GUARD_INTERVAL=60
BLOCK_MODE=port
BLOCK_PORTS="80 443 8080 8443"
APPOPS_OPS="READ_PHONE_STATE"
LAN_ALLOW=1
RESTRICT_APPOPS=1
RESTRICT_LOCATION=1
HARD_DISABLE=0
[ -f "$CONF" ] && . "$CONF"
# 老配置可能残留高通 SystemHelper（与 system 共用 uid 1000）。运行时直接剔除，
# 避免「注释里说别加、实际还在拦」——用户实机就是 1/3 组件且 system 出口被掐。
# 默认剔除共享系统 UID 的包；若用户明确设置 ALLOW_SHARED_UID=1（知道会掐掉整个 system 出口），
# 则保留其在列表里（ps_block_uid 仍会因 uid<10000 而跳过，双保险）。
if [ "${ALLOW_SHARED_UID:-0}" != "1" ]; then
  _FILTERED=""; _had_bad=0
  for _p in $TARGET_PACKAGES; do
    [ "$_p" = "com.qualcomm.qti.services.systemhelper" ] && { _had_bad=1; continue; }
    _FILTERED="$_FILTERED $_p"
  done
  TARGET_PACKAGES="$_FILTERED"
fi
# 老用户的 firewall.conf 是 v1.4 时期写的（没有 BLOCK_MODE / APPOPS_OPS），补默认值
[ -z "$BLOCK_MODE" ] && BLOCK_MODE=port
[ -z "$BLOCK_PORTS" ] && BLOCK_PORTS="80 443 8080 8443"
[ -z "$APPOPS_OPS" ] && APPOPS_OPS="READ_PHONE_STATE"

PS_NFT_TABLE="ps_filter"
LAN_NETS="10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16 224.0.0.0/4"
LAN_NETS6="fe80::/10 fd00::/8 ff00::/8"
# v1.5 时期设过这两个 appops 的用户：v1.6 起不再限制（互联类功能被误伤的常见原因），开机迁移一次
MIG_FLAG=$DATA/firewall.mig16

log() { /system/bin/log -t AdBlockShield "$1" 2>/dev/null; }

ps_get_uid() {
  pkg=$1; uid=""
  line=$(dumpsys package "$pkg" 2>/dev/null | grep -m1 "userId=")
  [ -n "$line" ] && uid=$(echo "$line" | sed 's/.*userId=\([0-9]*\).*/\1/')
  if [ -z "$uid" ]; then
    p=$(pm list packages -U "$pkg" 2>/dev/null | head -1)
    [ -n "$p" ] && uid=$(echo "$p" | sed 's/.*uid://')
  fi
  if [ -z "$uid" ] && [ -d "/data/data/$pkg" ]; then
    uid=$(stat -c %u "/data/data/$pkg" 2>/dev/null)
  fi
  echo "$uid"
}

# 仅在应用范围内、UID 可确认且没有其他包共享时操作。目标本身可以是预装系统包；
# 该功能默认就是保护组件网络拦截，不能简单跳过全部系统包。
ps_safe_package() {
  _safe_pkg=$1; _safe_uid=$2
  case "$_safe_uid" in ''|*[!0-9]*) return 1 ;; esac
  [ "$_safe_uid" -ge 10000 ] 2>/dev/null || return 1
  _uids=$(pm list packages -U --user 0 2>/dev/null) || return 1
  _matches=$(printf '%s\n' "$_uids" | awk -v uid="$_safe_uid" '$NF == "uid:" uid {n++} END {print n+0}')
  [ "$_matches" = 1 ] || return 1
  printf '%s\n' "$_uids" | grep -Fxq "package:$_safe_pkg uid:$_safe_uid"
}

ps_fw_detect() {
  if command -v iptables >/dev/null 2>&1 && iptables -L OUTPUT -n >/dev/null 2>&1; then
    PS_FW="iptables"
  elif command -v nft >/dev/null 2>&1; then
    PS_FW="nft"
  else
    PS_FW="none"
  fi
}

ps_nft_init() {
  nft list table inet "$PS_NFT_TABLE" >/dev/null 2>&1 && return 0
  nft add table inet "$PS_NFT_TABLE" 2>/dev/null || return 1
  nft add chain inet "$PS_NFT_TABLE" output '{ type filter hook output priority 0; policy accept; }' 2>/dev/null || return 1
}

ps_block_uid() {
  uid=$1; added=0
  [ -z "$uid" ] && return 1
  case "$uid" in ''|*[!0-9]*) return 1 ;; esac
  # 共享系统 UID（1000 system 等）不拦：按 UID 拦会把整个 system 的出口掐掉
  # （高通 SystemHelper 与 system 共用 1000，v1.4 里拦了它，互联/系统服务一起遭殃）
  if [ "$uid" -lt 10000 ]; then return 3; fi
  [ -z "$BLOCK_MODE" ] && BLOCK_MODE=port
  case "$PS_FW" in
    iptables)
      if [ "$LAN_ALLOW" = "1" ]; then
        for net in $LAN_NETS; do
          if ! iptables -C OUTPUT -m owner --uid-owner "$uid" -d "$net" -j ACCEPT 2>/dev/null; then
            iptables -I OUTPUT -m owner --uid-owner "$uid" -d "$net" -j ACCEPT 2>/dev/null || return 1
            added=1
          fi
        done
      fi
      if [ "$BLOCK_MODE" = "port" ]; then
        for proto in tcp udp; do
          for port in $BLOCK_PORTS; do
            if ! iptables -C OUTPUT -m owner --uid-owner "$uid" -p "$proto" --dport "$port" -j REJECT 2>/dev/null; then
              iptables -A OUTPUT -m owner --uid-owner "$uid" -p "$proto" --dport "$port" -j REJECT 2>/dev/null || return 1
              added=1
            fi
          done
        done
      elif ! iptables -C OUTPUT -m owner --uid-owner "$uid" -j REJECT 2>/dev/null; then
        iptables -A OUTPUT -m owner --uid-owner "$uid" -j REJECT 2>/dev/null || return 1
        added=1
      fi
      if command -v ip6tables >/dev/null 2>&1; then
        if [ "$LAN_ALLOW" = "1" ]; then
          for net in $LAN_NETS6; do
            if ! ip6tables -C OUTPUT -m owner --uid-owner "$uid" -d "$net" -j ACCEPT 2>/dev/null; then
              ip6tables -I OUTPUT -m owner --uid-owner "$uid" -d "$net" -j ACCEPT 2>/dev/null || return 1
              added=1
            fi
          done
        fi
        if [ "$BLOCK_MODE" = "port" ]; then
          for proto in tcp udp; do
            for port in $BLOCK_PORTS; do
              if ! ip6tables -C OUTPUT -m owner --uid-owner "$uid" -p "$proto" --dport "$port" -j REJECT 2>/dev/null; then
                ip6tables -A OUTPUT -m owner --uid-owner "$uid" -p "$proto" --dport "$port" -j REJECT 2>/dev/null || return 1
                added=1
              fi
            done
          done
        elif ! ip6tables -C OUTPUT -m owner --uid-owner "$uid" -j REJECT 2>/dev/null; then
          ip6tables -A OUTPUT -m owner --uid-owner "$uid" -j REJECT 2>/dev/null || return 1
          added=1
        fi
      fi
      ;;
    nft)
      ps_nft_init || return 1
      if [ "$LAN_ALLOW" = "1" ]; then
        for net in $LAN_NETS; do
          if ! nft list chain inet "$PS_NFT_TABLE" output 2>/dev/null | grep -q "skuid $uid ip daddr $net accept"; then
            nft add rule inet "$PS_NFT_TABLE" output skuid "$uid" ip daddr "$net" accept 2>/dev/null || return 1
            added=1
          fi
        done
        for net in $LAN_NETS6; do
          if ! nft list chain inet "$PS_NFT_TABLE" output 2>/dev/null | grep -q "skuid $uid ip6 daddr $net accept"; then
            nft add rule inet "$PS_NFT_TABLE" output skuid "$uid" ip6 daddr "$net" accept 2>/dev/null || return 1
            added=1
          fi
        done
      fi
      if [ "$BLOCK_MODE" = "port" ]; then
        for proto in tcp udp; do
          for port in $BLOCK_PORTS; do
            if ! nft list chain inet "$PS_NFT_TABLE" output 2>/dev/null | grep -q "skuid $uid $proto dport $port reject"; then
              nft add rule inet "$PS_NFT_TABLE" output skuid "$uid" "$proto" dport "$port" reject 2>/dev/null || return 1
              added=1
            fi
          done
        done
      elif ! nft list chain inet "$PS_NFT_TABLE" output 2>/dev/null | grep -q "skuid $uid reject"; then
        nft add rule inet "$PS_NFT_TABLE" output skuid "$uid" reject 2>/dev/null || return 1
        added=1
      fi
      ;;
    *) return 1 ;;
  esac
  [ "$added" = "1" ] && return 0
  return 2
}

ps_restrict_appops() {
  pkg=$1; _fail=0
  for op in $APPOPS_OPS; do
    ps_set_appop "$pkg" "$op" || _fail=1
  done
  if [ "$RESTRICT_LOCATION" = "1" ]; then
    ps_set_appop "$pkg" FINE_LOCATION || _fail=1
    ps_set_appop "$pkg" COARSE_LOCATION || _fail=1
  fi
  [ "$_fail" = 0 ]
}

# Only change an operation whose explicit original mode was recorded. Persist
# intent first, so an interrupted command can still be safely rolled back.
ps_set_appop() {
  _op_pkg=$1; _op_name=$2
  case "$_op_name" in ''|*[!A-Za-z0-9_]*) return 1 ;; esac
  [ -f "$BAK/.done" ] && grep -Fxq "$_op_pkg" "$BAK/pkgs.txt" || return 1
  _old=$(awk -v op="$_op_name" '$1 == op ":" {print $2; exit}' "$BAK/appops.$_op_pkg")
  case "$_old" in allow|ignore|deny|default) ;; *) return 1 ;; esac
  [ "$_old" = ignore ] && return 0
  : > "$BAK/changed.appop.$_op_pkg.$_op_name" || return 1
  cmd appops set "$_op_pkg" "$_op_name" ignore 2>/dev/null
}

ps_clear_appops() {
  pkg=$1; _fail=0
  for op in $APPOPS_OPS QUERY_ALL_PACKAGES GET_USAGE_STATS FINE_LOCATION COARSE_LOCATION; do
    cmd appops set "$pkg" "$op" default 2>/dev/null || _fail=1
  done
  [ "$_fail" = 0 ]
}

rules_present() {   # 0 = 所有已安装目标的 IPv4 / IPv6 必需规则均存在
  _missing=0
  _found=0
  for pkg in $TARGET_PACKAGES; do
    pm path "$pkg" >/dev/null 2>&1 || continue
    uid=$(ps_get_uid "$pkg")
    case "$uid" in ''|*[!0-9]*) _missing=1; continue ;; esac
    # 共享系统 uid 按设计跳过，不把它算成「必须有规则」的目标。
    [ "$uid" -lt 10000 ] 2>/dev/null && continue
    _found=1
    case "$PS_FW" in
      iptables)
        if [ "$BLOCK_MODE" = "port" ]; then
          for proto in tcp udp; do
            for port in $BLOCK_PORTS; do
              iptables -C OUTPUT -m owner --uid-owner "$uid" -p "$proto" --dport "$port" -j REJECT 2>/dev/null || _missing=1
              if command -v ip6tables >/dev/null 2>&1; then
                ip6tables -C OUTPUT -m owner --uid-owner "$uid" -p "$proto" --dport "$port" -j REJECT 2>/dev/null || _missing=1
              fi
            done
          done
        else
          iptables -C OUTPUT -m owner --uid-owner "$uid" -j REJECT 2>/dev/null || _missing=1
          if command -v ip6tables >/dev/null 2>&1; then
            ip6tables -C OUTPUT -m owner --uid-owner "$uid" -j REJECT 2>/dev/null || _missing=1
          fi
        fi ;;
      nft)
        _chain=$(nft list chain inet "$PS_NFT_TABLE" output 2>/dev/null) || return 1
        if [ "$BLOCK_MODE" = "port" ]; then
          for proto in tcp udp; do
            for port in $BLOCK_PORTS; do
              printf '%s\\n' "$_chain" | grep -q "skuid $uid $proto dport $port reject" || _missing=1
            done
          done
        else
          printf '%s\\n' "$_chain" | grep -q "skuid $uid reject" || _missing=1
        fi ;;
      *) return 1 ;;
    esac
  done
  [ "$_found" = 1 ] || return 1
  [ "$_missing" = 0 ]
}

add_count() {
  # 界面把它显示成「已拦截 N 次」，所以只给「这次真的新装上了规则」的情况加 1：
  # 看门狗每轮都会调用 apply_once，以前每 60 秒就 +1，数字很快变成几十上百，完全不是拦截次数
  [ "${1:-1}" = "1" ] || return 0
  c=$(cat "$COUNT" 2>/dev/null); case "$c" in ''|*[!0-9]*) c=0 ;; esac
  echo $((c + 1)) > "$COUNT"
}

apply_once() {
  ps_fw_detect
  _fail=0; _eligible=0
  for pkg in $TARGET_PACKAGES; do
    pm path "$pkg" >/dev/null 2>&1 || continue
    uid=$(ps_get_uid "$pkg")
    case "$uid" in ''|*[!0-9]*) _fail=1; continue ;; esac
    [ "$uid" -ge 10000 ] 2>/dev/null || { log "跳过共享系统 UID：$pkg (uid=$uid)"; continue; }
    ps_safe_package "$pkg" "$uid" || { _fail=1; continue; }
    _eligible=$((_eligible+1))
    if [ "$PS_FW" != "none" ]; then
      ps_block_uid "$uid"; rc=$?
      [ "$rc" = "0" ] && add_count 1
      [ "$rc" = "2" ] && add_count 0
      [ "$rc" = "3" ] && { log "跳过共享系统 UID：$pkg (uid=$uid)"; continue; }
      [ "$rc" = "0" ] || [ "$rc" = "2" ] || _fail=1
    else _fail=1
    fi
    if [ "$RESTRICT_APPOPS" = "1" ]; then ps_restrict_appops "$pkg" || _fail=1; fi
    if [ "$HARD_DISABLE" = "1" ]; then
      if [ "$(cat "$BAK/state.$pkg" 2>/dev/null)" = enabled ] && grep -Fxq "$pkg" "$BAK/pkgs.txt" 2>/dev/null; then
        if [ ! -f "$BAK/changed.disable.$pkg" ]; then
          _currently_enabled=$(pm list packages -e --user 0 2>/dev/null) || { _fail=1; continue; }
          if printf '%s\n' "$_currently_enabled" | grep -Fxq "package:$pkg"; then
            if : > "$BAK/changed.disable.$pkg"; then
              if ! pm disable-user --user 0 "$pkg" >/dev/null 2>&1; then
                rm -f "$BAK/changed.disable.$pkg"; _fail=1
              fi
            else _fail=1; fi
          fi
        fi
      elif [ "$(cat "$BAK/state.$pkg" 2>/dev/null)" != disabled ]; then _fail=1; fi
    fi
  done
  [ "$_eligible" -gt 0 ] || _fail=1
  [ "$_fail" = 0 ]
}

# ---- appops 原状态备份（v1.5 起）：卸载时按备份逐条还原，而不是一律 reset ----
# 备份放在本模块数据目录下（$DATA 整个目录卸载时会删），所以卸载流程里要先还原再删目录
ps_backup_once() {
  if [ -f "$BAK/.done" ]; then
    [ -f "$BAK/.tracked-v2" ] && return 0
    echo 'fail：旧备份缺少变更记录，保留原备份供人工恢复' >&2
    return 1
  fi
  _tmp=$BAK.tmp.$$
  rm -rf "$_tmp" 2>/dev/null
  mkdir -p "$_tmp" 2>/dev/null || return 1
  : > "$_tmp/pkgs.txt" || { rm -rf "$_tmp"; return 1; }
  _fail=0; _seen=0
  for pkg in $TARGET_PACKAGES; do
    pm path "$pkg" >/dev/null 2>&1 || continue
    uid=$(ps_get_uid "$pkg")
    case "$uid" in ''|*[!0-9]*) _fail=1; continue ;; esac
    [ "$uid" -ge 10000 ] 2>/dev/null || continue
    ps_safe_package "$pkg" "$uid" || { _fail=1; continue; }
    _seen=$((_seen+1))
    if ! cmd appops get "$pkg" > "$_tmp/appops.$pkg" 2>/dev/null || [ ! -s "$_tmp/appops.$pkg" ]; then
      _fail=1; continue
    fi
    _disabled=$(pm list packages -d --user 0 2>/dev/null) || { _fail=1; continue; }
    _enabled=$(pm list packages -e --user 0 2>/dev/null) || { _fail=1; continue; }
    if printf '%s\n' "$_disabled" | grep -Fxq "package:$pkg"; then
      echo disabled > "$_tmp/state.$pkg" || _fail=1
    elif printf '%s\n' "$_enabled" | grep -Fxq "package:$pkg"; then
      echo enabled > "$_tmp/state.$pkg" || _fail=1
    else _fail=1; continue; fi
    printf '%s\n' "$pkg" >> "$_tmp/pkgs.txt" || _fail=1
  done
  [ "$_seen" -gt 0 ] || _fail=1
  [ "$_fail" = 0 ] || { rm -rf "$_tmp"; return 1; }
  : > "$_tmp/.tracked-v2" && date "+%Y-%m-%d %H:%M:%S" > "$_tmp/.done" || { rm -rf "$_tmp"; return 1; }
  rm -rf "$BAK.old" 2>/dev/null
  [ ! -d "$BAK" ] || mv "$BAK" "$BAK.old" 2>/dev/null || { rm -rf "$_tmp"; return 1; }
  if mv "$_tmp" "$BAK" 2>/dev/null; then
    rm -rf "$BAK.old" 2>/dev/null
    log "已备份 appops 原状态 -> $BAK"
    return 0
  fi
  [ ! -d "$BAK.old" ] || mv "$BAK.old" "$BAK" 2>/dev/null
  rm -rf "$_tmp" 2>/dev/null
  return 1
}
ps_restore_backup() {
  [ -f "$BAK/.tracked-v2" ] || { echo 'fail：旧备份缺少变更记录，已保留' >&2; return 1; }
  [ -s "$BAK/pkgs.txt" ] || return 1
  _fail=0
  while IFS= read -r pkg; do
    [ -n "$pkg" ] || continue
    uid=$(ps_get_uid "$pkg")
    ps_safe_package "$pkg" "$uid" || { _fail=1; continue; }
    f="$BAK/appops.$pkg"
    if [ -s "$f" ]; then
      _parsed=0
      # 逐条还原快照；格式不可识别不擅自 reset 整包权限，直接报告失败保留备份。
      while IFS=': ' read -r op mode rest; do
        case "$op" in ''|*[!A-Za-z0-9_]*) continue ;; esac
        case "$mode" in
          allow*) mode=allow ;;
          ignore*) mode=ignore ;;
          deny*) mode=deny ;;
          default*) mode=default ;;
          *) continue ;;
        esac
        _parsed=1
        if [ -f "$BAK/changed.appop.$pkg.$op" ]; then
          if cmd appops set "$pkg" "$op" "$mode" 2>/dev/null; then
            rm -f "$BAK/changed.appop.$pkg.$op" || _fail=1
          else _fail=1; fi
        fi
      done < "$f"
      [ "$_parsed" = 1 ] || _fail=1
    else
      _fail=1
    fi
    if [ -f "$BAK/changed.disable.$pkg" ]; then
      if [ "$(cat "$BAK/state.$pkg" 2>/dev/null)" = enabled ]; then
        if pm enable --user 0 "$pkg" >/dev/null 2>&1; then
          rm -f "$BAK/changed.disable.$pkg" || _fail=1
        else _fail=1; echo "fail=restore-enable:$pkg"; fi
      else _fail=1; fi
    fi
  done < "$BAK/pkgs.txt"
  # Never discard a journal containing an unhandled change, even if another
  # line in the snapshot parsed successfully or the package is no longer listed.
  for _marker in "$BAK"/changed.appop.* "$BAK"/changed.disable.*; do
    [ ! -e "$_marker" ] || _fail=1
  done
  [ "$_fail" = 0 ]
}

# v1.6 迁移：v1.4 时期限制过 QUERY_ALL_PACKAGES / GET_USAGE_STATS，
# 这两个会让互联/电脑管家这类跨设备功能发现不了对端，现在不再限制，开机放回 default 一次
ps_migrate_cleanup() {
  [ -f "$MIG_FLAG" ] && return 0
  _fail=0; _n=0
  for pkg in $TARGET_PACKAGES com.qualcomm.qti.services.systemhelper; do
    pm path "$pkg" >/dev/null 2>&1 || continue
    _n=$((_n+1))
    cmd appops set "$pkg" QUERY_ALL_PACKAGES default 2>/dev/null || _fail=1
    cmd appops set "$pkg" GET_USAGE_STATS default 2>/dev/null || _fail=1
  done
  # 有失败就不写完成标记：下次开机/开启拦截会再试一次。
  # 以前无条件写标记，一次失败就永久不再迁移，旧版限制的 appops 留着（互联功能坏但不报错）。
  if [ "$_fail" = 0 ]; then
    : > "$MIG_FLAG" 2>/dev/null
    log "已放开 QUERY_ALL_PACKAGES / GET_USAGE_STATS"
  else
    log "v1.6 appops 迁移未全部成功（$_n 个目标），下次重试"
    return 1
  fi
}

clear_all() {
  ps_fw_detect
  _clear_fail=0
  for pkg in $TARGET_PACKAGES; do
    uid=$(ps_get_uid "$pkg")
    case "$uid" in ''|*[!0-9]*) _clear_fail=1; continue ;; esac
    [ "$uid" -ge 10000 ] 2>/dev/null || continue
    ps_safe_package "$pkg" "$uid" || { _clear_fail=1; continue; }
    if [ "$PS_FW" = "iptables" ]; then
      for proto in tcp udp; do
        for port in $BLOCK_PORTS; do
          _i=0
          while iptables -C OUTPUT -m owner --uid-owner "$uid" -p "$proto" --dport "$port" -j REJECT 2>/dev/null && [ "$_i" -lt 32 ]; do
            iptables -D OUTPUT -m owner --uid-owner "$uid" -p "$proto" --dport "$port" -j REJECT 2>/dev/null || break
            _i=$((_i+1))
          done
          iptables -C OUTPUT -m owner --uid-owner "$uid" -p "$proto" --dport "$port" -j REJECT 2>/dev/null && _clear_fail=1
        done
      done
      _i=0
      while iptables -C OUTPUT -m owner --uid-owner "$uid" -j REJECT 2>/dev/null && [ "$_i" -lt 32 ]; do
        iptables -D OUTPUT -m owner --uid-owner "$uid" -j REJECT 2>/dev/null || break
        _i=$((_i+1))
      done
      iptables -C OUTPUT -m owner --uid-owner "$uid" -j REJECT 2>/dev/null && _clear_fail=1
      for net in $LAN_NETS; do
        _i=0
        while iptables -C OUTPUT -m owner --uid-owner "$uid" -d "$net" -j ACCEPT 2>/dev/null && [ "$_i" -lt 32 ]; do
          iptables -D OUTPUT -m owner --uid-owner "$uid" -d "$net" -j ACCEPT 2>/dev/null || break
          _i=$((_i+1))
        done
        iptables -C OUTPUT -m owner --uid-owner "$uid" -d "$net" -j ACCEPT 2>/dev/null && _clear_fail=1
      done
      if command -v ip6tables >/dev/null 2>&1; then
        for proto in tcp udp; do
          for port in $BLOCK_PORTS; do
            _i=0
            while ip6tables -C OUTPUT -m owner --uid-owner "$uid" -p "$proto" --dport "$port" -j REJECT 2>/dev/null && [ "$_i" -lt 32 ]; do
              ip6tables -D OUTPUT -m owner --uid-owner "$uid" -p "$proto" --dport "$port" -j REJECT 2>/dev/null || break
              _i=$((_i+1))
            done
            ip6tables -C OUTPUT -m owner --uid-owner "$uid" -p "$proto" --dport "$port" -j REJECT 2>/dev/null && _clear_fail=1
          done
        done
        _i=0
        while ip6tables -C OUTPUT -m owner --uid-owner "$uid" -j REJECT 2>/dev/null && [ "$_i" -lt 32 ]; do
          ip6tables -D OUTPUT -m owner --uid-owner "$uid" -j REJECT 2>/dev/null || break
          _i=$((_i+1))
        done
        ip6tables -C OUTPUT -m owner --uid-owner "$uid" -j REJECT 2>/dev/null && _clear_fail=1
        for net in $LAN_NETS6; do
          _i=0
          while ip6tables -C OUTPUT -m owner --uid-owner "$uid" -d "$net" -j ACCEPT 2>/dev/null && [ "$_i" -lt 32 ]; do
            ip6tables -D OUTPUT -m owner --uid-owner "$uid" -d "$net" -j ACCEPT 2>/dev/null || break
            _i=$((_i+1))
          done
          ip6tables -C OUTPUT -m owner --uid-owner "$uid" -d "$net" -j ACCEPT 2>/dev/null && _clear_fail=1
        done
      fi
    elif [ "$PS_FW" = "nft" ]; then
      nft flush table inet "$PS_NFT_TABLE" 2>/dev/null
      nft delete table inet "$PS_NFT_TABLE" 2>/dev/null
      nft list table inet "$PS_NFT_TABLE" >/dev/null 2>&1 && _clear_fail=1
    fi
  done
  ps_restore_backup || _clear_fail=1
  if [ "$_clear_fail" = 1 ]; then
    echo "fail：有防火墙规则或 appops 没能完整清除/恢复"
    return 1
  fi
  rm -rf "$BAK" || return 1
  echo 0 > "$COUNT"
  echo ok
}

case "$1" in
  enable)
    ps_fw_detect
    if [ "$PS_FW" = "none" ]; then echo no-backend; exit 1; fi
    if ! ps_backup_once; then rm -f "$EN"; echo "fail：无法备份原 appops 状态，未开启"; exit 1; fi
    touch "$EN" || exit 1
    if apply_once && rules_present; then
      echo ok
    else
      rm -f "$EN"
      clear_all >/dev/null 2>&1
      echo "fail：规则或 appops 没有完整安装（$PS_FW）。已尝试清理本模块规则并恢复备份状态。"
      exit 1
    fi ;;
  disable)
    rm -f "$EN"; clear_all ;;
  apply)
    if ps_backup_once && apply_once && rules_present; then echo ok; else echo "fail：规则/appops 不完整"; exit 1; fi ;;
  clear)
    clear_all ;;
  guard)
    ps_fw_detect
    [ "$PS_FW" = "none" ] && { log "没有可用的防火墙后端"; exit 1; }
    # 规则只在三种情况下会丢：开机、网络切换、系统重置 iptables。
    # 所以不必每秒查：用「规则是否还在」做判断——还在就指数退避拉长间隔，丢了立刻重装。
    _iv=${GUARD_INTERVAL:-60}
    _ok=$_iv
    if ! ps_backup_once; then log "无法备份 appops 原状态，停止守护"; exit 1; fi
    if ! apply_once || ! rules_present; then log "首次安装防火墙规则失败，停止守护"; exit 1; fi
    while [ -f "$EN" ]; do
      sleep "$_iv"
      [ -f "$EN" ] || break
      if rules_present; then
        # 规则还在：逐步拉长检查间隔，最多 10 分钟一次
        [ "$_iv" -lt 600 ] && _iv=$((_iv * 2))
        [ "$_iv" -gt 600 ] && _iv=600
      else
        # 规则没了：立刻重装，并回到短间隔
        apply_once
        _iv=$_ok
      fi
    done ;;
  status)
    ps_fw_detect
    echo backend=$PS_FW
    # enabled 要看真实规则：标记文件在但规则丢了（网络切换/系统重置）不能谎报已开启
    if [ -f "$EN" ] && rules_present; then echo enabled=1
    elif [ -f "$EN" ]; then echo enabled=0; echo rules_lost=1
    else echo enabled=0; fi
    echo count=$(cat "$COUNT" 2>/dev/null || echo 0)
    echo mode=${BLOCK_MODE:-port}
    echo ports="${BLOCK_PORTS:-80 443 8080 8443}"
    echo interval=${GUARD_INTERVAL:-60}
    echo backoff=1
    echo lan_allow=$LAN_ALLOW
    n=0; hit=""
    for pkg in $TARGET_PACKAGES; do
      n=$((n+1))
      if pm path "$pkg" >/dev/null 2>&1; then hit="$hit $pkg"; fi
    done
    echo targets=$n
    echo present=$(echo $hit | wc -w | tr -d ' ')
    echo packages=$(echo $hit | tr ' ' ',' | sed 's/^,//')
    ;;
  config)
    echo "TARGET_PACKAGES=\"$TARGET_PACKAGES\""
    echo "BLOCK_MODE=$BLOCK_MODE"
    echo "BLOCK_PORTS=\"$BLOCK_PORTS\""
    echo "APPOPS_OPS=\"$APPOPS_OPS\""
    echo "GUARD_INTERVAL=$GUARD_INTERVAL"
    echo "LAN_ALLOW=$LAN_ALLOW"
    echo "RESTRICT_APPOPS=$RESTRICT_APPOPS"
    echo "RESTRICT_LOCATION=$RESTRICT_LOCATION"
    echo "HARD_DISABLE=$HARD_DISABLE" ;;
  *) echo "usage: firewall.sh enable|disable|apply|clear|guard|status|config" ;;
esac
