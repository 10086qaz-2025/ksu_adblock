#!/system/bin/sh
# 无障碍跳过 APK 的管理：安装/启用/停用/同步规则/状态/冲突检测
#
# 设计原则：
#   1. APK 只做一件事——应用出现「跳过」类按钮时点掉。不联网、不读输入框。
#   2. 拒绝自动开启无障碍。这是最重的 Android 权限，必须用户自己点。
#   3. 检测到已装 GKD / 李跳跳 时不建议开启，避免同一按钮被点两次。
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
PKG=io.ksuadblock.skip
APK=$MODDIR/bin/skip/ksu-skip.apk
RULES=$DATA/skip_rules.txt
EXT=/storage/emulated/0/Android/data/$PKG/files
mkdir -p "$DATA"

# 已知会抢「跳过」的第三方无障碍应用
KNOWN_APPS="li.songe.gkd com.ma.account com.byyoung.setting me.weishu.kernelsu.manager com.gkd"

service_name() { echo "$PKG/io.ksuadblock.skip.SkipService"; }

is_installed() { pm list packages 2>/dev/null | grep -qx "package:$PKG"; }

is_enabled() {
  _cur=$(settings get secure enabled_accessibility_services 2>/dev/null)
  case "$_cur" in *"$(service_name)"*) return 0 ;; esac
  return 1
}

app_uid() {
  _u=$(dumpsys package $PKG 2>/dev/null | sed -n 's/.*userId=\([0-9]*\).*/\1/p' | head -1)
  [ -n "$_u" ] || _u=$(stat -c %u "/data/data/$PKG" 2>/dev/null)
  echo "$_u"
}

# 检测已装的同类无障碍应用，输出包名（每行一个）
detect() {
  for p in $KNOWN_APPS; do
    pm list packages 2>/dev/null | grep -qx "package:$p" && echo "$p"
  done
  # 李跳跳包名不止一个变体，按关键词兜一层
  pm list packages 2>/dev/null | sed 's/^package://' | grep -iE 'litiaotiao|jumpjump|ltskip' | head -3
}

# 把模块规则同步到 APK 能读的位置（应用自己的外部目录）
sync() {
  [ -s "$RULES" ] || return 1
  mkdir -p "$EXT" 2>/dev/null
  cp -f "$RULES" "$EXT/skip_rules.txt" 2>/dev/null || return 1
  _u=$(app_uid)
  if [ -n "$_u" ] && [ "$_u" != 0 ]; then
    chown "$_u:$_u" "$EXT" "$EXT/skip_rules.txt" 2>/dev/null
    chmod 770 "$EXT" 2>/dev/null
    chmod 660 "$EXT/skip_rules.txt" 2>/dev/null
  fi
  # 模块暂停/关闭时让 APK 也停手
  if [ -f "$DATA/disabled" ] || [ -f "$DATA/suspended" ]; then
    : > "$EXT/skip_off" 2>/dev/null
    [ -n "$_u" ] && [ "$_u" != 0 ] && chown "$_u:$_u" "$EXT/skip_off" 2>/dev/null
  else
    rm -f "$EXT/skip_off" 2>/dev/null
  fi
  echo ok
}

case "$1" in
  install)
    if is_installed; then echo already; exit 0; fi
    [ -f "$APK" ] || { echo "noapk"; exit 1; }
    _r=$(pm install -r -d "$APK" 2>&1)
    case "$_r" in
      *Success*) echo installed ;;
      *) echo "fail:$_r" ;;
    esac ;;

  remove)
    is_installed || { echo gone; exit 0; }
    disable >/dev/null 2>&1
    _r=$(pm uninstall $PKG 2>&1)
    case "$_r" in *Success*) echo removed ;; *) echo "fail:$_r" ;; esac ;;

  enable)
    is_installed || { echo "notinstalled"; exit 1; }
    _svc=$(service_name)
    _cur=$(settings get secure enabled_accessibility_services 2>/dev/null)
    case "$_cur" in
      null|"") _new="$_svc" ;;
      *"$_svc"*) echo already; exit 0 ;;
      *) _new="$_cur:$_svc" ;;
    esac
    settings put secure enabled_accessibility_services "$_new" 2>&1
    settings put secure accessibility_enabled 1 2>&1
    sleep 1
    if is_enabled; then echo enabled; else echo "fail:setting"; fi ;;

  disable)
    _svc=$(service_name)
    _cur=$(settings get secure enabled_accessibility_services 2>/dev/null)
    case "$_cur" in
      *"$_svc"*)
        _new=$(echo "$_cur" | tr ':' '\n' | grep -vxF "$_svc" | tr '\n' ':' | sed 's/:*$//')
        if [ -z "$_new" ]; then
          settings delete secure enabled_accessibility_services 2>/dev/null
        else
          settings put secure enabled_accessibility_services "$_new" 2>/dev/null
        fi
        echo disabled ;;
      *) echo notenabled ;;
    esac ;;

  sync) sync ;;

  detect)
    _d=$(detect)
    if [ -n "$_d" ]; then echo "conflict=1"; echo "$_d" | while read -r p; do [ -n "$p" ] && echo "app=$p"; done
    else echo "conflict=0"; fi ;;

  status)
    is_installed && echo installed=1 || echo installed=0
    is_enabled && echo enabled=1 || echo enabled=0
    [ -s "$RULES" ] && echo rules=$(grep -c '|' "$RULES" 2>/dev/null) || echo rules=0
    _d=$(detect)
    if [ -n "$_d" ]; then echo conflict=1; else echo conflict=0; fi
    [ -f "$EXT/skip_off" ] && echo moduleoff=1 || echo moduleoff=0
    echo apkver=$(unzip -p "$APK" AndroidManifest.xml 2>/dev/null | head -c 0; echo 1.0) ;;

  *) echo "usage: skipapk.sh install|remove|enable|disable|sync|detect|status" ;;
esac
