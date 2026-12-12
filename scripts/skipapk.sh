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
# 包内 APK 的版本号。每次替换 APK 必须 +1，install 靠它判断要不要重装。
# 1.1 = 2（加了「只在切前台 8 秒内动手」的时间窗）
APKVER=2
RULES=$DATA/skip_rules.txt
# 走真实挂载点：/sdcard 与 /storage/emulated/0 是 FUSE 视图，
# root 在个别 ROM 上写 FUSE 会失败或权限异常；/data/media/0 是底层真实路径
# （splash.sh 的 @sdcard: 已按同样方式处理）。
EXT=/data/media/0/Android/data/$PKG/files
mkdir -p "$DATA"

# 已知会抢「跳过」的第三方无障碍应用。
# 只放「能确认包名」的：li.songe.gkd = GKD（官网/uptodown 均可核）。
# ⚠ 以前这里还写了 me.weishu.kernelsu.manager（KernelSU 管理器自己的包名）——
#   那不是跳过类应用，导致所有 KernelSU 用户永远被判 conflict=1（审计指出）。
#   另 com.ma.account / com.byyoung.setting / com.gkd 查不到可靠来源，一并删掉。
KNOWN_APPS="li.songe.gkd"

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

# 检测会不会和别的无障碍服务抢点击。
# 两个来源，任一命中就提示：
#   ① 已启用的无障碍服务里有别人的（这个最准：真的在跑才会抢点击）
#   ② 装了已知包名的（GKD）
detect() {
  _me="$PKG/"
  _cur=$(settings get secure enabled_accessibility_services 2>/dev/null)
  case "$_cur" in
    ''|null) ;;
    *)
      echo "$_cur" | tr ':' '\n' | while IFS= read -r _x; do
        [ -n "$_x" ] || continue
        case "$_x" in
          "$_me"*) ;;                                  # 自己，跳过
          *) echo "${_x%%/*}" ;;                        # 输出包名
        esac
      done
      ;;
  esac
  # 装了但没启用的已知应用也算（用户可能随时打开）
  for p in $KNOWN_APPS; do
    pm list packages 2>/dev/null | grep -qx "package:$p" && echo "$p"
  done
}

# 把模块规则同步到 APK 能读的位置（应用自己的外部目录）
#
# ⚠ 必须按「应用选择」过滤：
#   兜底路径（skip.sh）只看 skip_apps.txt 里选中的 App；
#   而 APK 原来的逻辑只看规则文件里有没有这个包的关键词。
#   结果两边语义不一致：没选中的应用只要有自定义规则，APK 照样会去点。
#   这里在同步时按 skip_apps.txt 裁剪，让两边判断一致。
sync() {
  [ -s "$RULES" ] || return 1
  mkdir -p "$EXT" 2>/dev/null
  _apps=$DATA/skip_apps.txt
  if [ -s "$_apps" ]; then
    # 只保留「选中的应用」那几行
    : > "$EXT/skip_rules.txt.tmp" 2>/dev/null
    while IFS= read -r _p; do
      [ -n "$_p" ] || continue
      awk -F'|' -v p="$_p" '$1==p' "$RULES" 2>/dev/null >> "$EXT/skip_rules.txt.tmp"
    done < "$_apps"
    if [ -s "$EXT/skip_rules.txt.tmp" ]; then
      mv -f "$EXT/skip_rules.txt.tmp" "$EXT/skip_rules.txt" 2>/dev/null || \
        { cp -f "$EXT/skip_rules.txt.tmp" "$EXT/skip_rules.txt" 2>/dev/null; rm -f "$EXT/skip_rules.txt.tmp"; }
    else
      # 选了应用但一条规则都没有 → 写空文件，APK 就不会乱点
      : > "$EXT/skip_rules.txt"
      rm -f "$EXT/skip_rules.txt.tmp"
    fi
  else
    # 一个应用都没选：APK 应该完全不动手
    : > "$EXT/skip_rules.txt"
  fi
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
    [ -f "$APK" ] || { echo "noapk"; exit 1; }
    _old=$(cat "$DATA/skipapk.ver" 2>/dev/null); _old=${_old:-0}
    if is_installed && [ "$_old" = "$APKVER" ]; then echo already; exit 0; fi

    _r=$(pm install -r -d "$APK" 2>&1)
    case "$_r" in
      *Success*) echo "$APKVER" > "$DATA/skipapk.ver" 2>/dev/null; echo installed; exit 0 ;;
    esac
    # 签名不一致（换过密钥）时 pm 会报 UPDATE_INCOMPATIBLE，只能先卸再装。
    # 代价：无障碍授权会掉，用户需要重新开一次 —— 必须明确告诉他，不能静默丢权限。
    case "$_r" in
      *INCOMPATIBLE*|*signatures*|*Signature*)
        pm uninstall "$PKG" >/dev/null 2>&1
        _r2=$(pm install -r -d "$APK" 2>&1)
        case "$_r2" in
          *Success*) echo "$APKVER" > "$DATA/skipapk.ver" 2>/dev/null
                     echo "reinstalled（签名变了，已重装；无障碍需要重新开启）" ;;
          *) echo "fail:$_r2" ;;
        esac ;;
      *) echo "fail:$_r" ;;
    esac ;;

  remove)
    is_installed || { echo gone; exit 0; }
    disable >/dev/null 2>&1
    rm -f "$DATA/skipapk.ver" 2>/dev/null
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
    # 包内清单是二进制的，unzip -p 读出来也是 aapt 压缩过的，这里不再瞎猜版本，
    # 只报「包里有没有 APK」和文件大小，够定位问题
    if [ -f "$APK" ]; then echo apk=1; echo apksize=$(stat -c %s "$APK" 2>/dev/null); else echo apk=0; fi
    echo apkver=$(cat "$DATA/skipapk.ver" 2>/dev/null || echo 0) ;;

  apkver)
    echo "$APKVER" ;;

  *) echo "usage: skipapk.sh install|remove|enable|disable|sync|detect|status" ;;
esac
