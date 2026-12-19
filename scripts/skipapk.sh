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
APKVER=10
RULES=$DATA/skip_rules.txt
# 走真实挂载点：/sdcard 与 /storage/emulated/0 是 FUSE 视图，
# root 在个别 ROM 上写 FUSE 会失败或权限异常；/data/media/0 是底层真实路径
# （splash.sh 的 @sdcard: 已按同样方式处理）。
EXT=${ADB_EXT:-/data/media/0/Android/data/$PKG/files}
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
# ⚠ 语义（v3.9.96 改）：
#   规则行自带包名（包名|关键词），本身就是「对哪个应用生效」的完整声明，
#   所以同步时**原样照抄**，不再按应用选择裁剪。
#
#   以前按 skip_apps.txt 裁剪是为了让兜底路径和 APK 判断一致，但那造成一个
#   严重问题：用户导入规则后如果一个应用都没勾，同步出去就是空文件，
#   规则看起来完全没生效。现在两条路径彻底分开：
#     兜底（skip.sh）：看 skip_apps.txt 选中的应用
#     APK（本函数）：看规则文件自己的包名
sync() {
  mkdir -p "$EXT" || { echo 'sync-fail: mkdir' >&2; return 1; }
  # Stage on the destination filesystem. Never copy over the live file as a
  # fallback: a failed copy could truncate the only good external version.
  _stage="$EXT/.skiprules-sync.$$"
  mkdir "$_stage" || { echo 'sync-fail: staging directory' >&2; return 1; }
  if [ -e "$RULES" ]; then
    cp "$RULES" "$_stage/rules" || { rm -rf "$_stage"; echo 'sync-fail: copy' >&2; return 1; }
  else
    : > "$_stage/rules" || { rm -rf "$_stage"; echo 'sync-fail: empty rules' >&2; return 1; }
  fi
  # Android's stat/chown support numeric uid:gid. Match the app directory,
  # including for empty rules, before publishing so failure leaves old data.
  _owner=$(stat -c '%u:%g' "$EXT") || { rm -rf "$_stage"; echo 'sync-fail: stat' >&2; return 1; }
  case "$_owner" in *[!0-9:]*|:*|*:|*:*:*|'') rm -rf "$_stage"; echo 'sync-fail: invalid owner' >&2; return 1 ;; *:*) ;; *) rm -rf "$_stage"; echo 'sync-fail: invalid owner' >&2; return 1 ;; esac
  chown "$_owner" "$_stage/rules" || { rm -rf "$_stage"; echo 'sync-fail: chown' >&2; return 1; }
  chmod 660 "$_stage/rules" || { rm -rf "$_stage"; echo 'sync-fail: chmod' >&2; return 1; }
  mv -f "$_stage/rules" "$EXT/skip_rules.txt" || { rm -rf "$_stage"; echo 'sync-fail: publish' >&2; return 1; }
  rmdir "$_stage" 2>/dev/null || echo "sync-warning: staging directory retained at $_stage" >&2
  return 0
}

case "$1" in
  install)
    _result=$(sh "$SELF" install-run 2>&1); _rc=$?
    if [ "$_rc" = 0 ]; then
      rm -f "$DATA/skipapk.install_error"
    else
      printf '%s\n' "$_result" | cut -c1-512 > "$DATA/skipapk.install_error"
      printf '%s install: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$_result" >> "$DATA/skipapk.errors.log"
    fi
    printf '%s\n' "$_result"
    exit "$_rc" ;;

  install-run)
    [ -f "$APK" ] || { echo "noapk"; exit 1; }
    _old=$(cat "$DATA/skipapk.ver" 2>/dev/null); _old=${_old:-0}
    if is_installed && [ "$_old" = "$APKVER" ]; then echo already; exit 0; fi

    _r=$(pm install -r -d "$APK" 2>&1)
    _rc=$?
    if [ "$_rc" = 0 ]; then
      case "$_r" in
        *Success*) echo "$APKVER" > "$DATA/skipapk.ver" 2>/dev/null || { echo 'fail:version-write'; exit 1; }
                   echo installed; exit 0 ;;
      esac
    fi
    # 签名不一致时保留旧应用及授权；卸载会删除应用数据，必须由用户自行确认处理。
    case "$_r" in
      *INCOMPATIBLE*|*signatures*|*Signature*)
        echo "fail:signature-incompatible（保留旧组件；请用户确认后手动处理，卸载会丢失应用数据和无障碍授权）:$_r"
        exit 1 ;;
      *) echo "fail:$_r"; exit 1 ;;
    esac ;;

  remove)
    is_installed || { echo gone; exit 0; }
    sh "$SELF" disable >/dev/null || { echo 'fail:disable'; exit 1; }
    _r=$(pm uninstall "$PKG" 2>&1) || { echo "fail:$_r"; exit 1; }
    case "$_r" in
      *Success*) rm -f "$DATA/skipapk.ver" || { echo 'fail:version-cleanup'; exit 1; }; echo removed ;;
      *) echo "fail:$_r"; exit 1 ;;
    esac ;;

  hide-launcher)
    _user=$(am get-current-user 2>&1)
    _rc=$?
    if [ "$_rc" != 0 ]; then echo 'fail:current-user'; exit 1; fi
    case "$_user" in ''|*[!0-9]*) echo 'fail:current-user'; exit 1 ;; esac
    _packages=$(pm list packages --user "$_user" "$PKG" 2>&1)
    _rc=$?
    if [ "$_rc" != 0 ]; then echo 'fail:package-query'; exit 1; fi
    printf '%s\n' "$_packages" | grep -qxF "package:$PKG" || { echo 'fail:not-installed-for-user'; exit 1; }
    _r=$(pm disable-user --user "$_user" "$PKG/.MainActivity" 2>&1)
    _rc=$?
    if [ "$_rc" != 0 ]; then echo "fail:hide-launcher:$_r"; exit 1; fi
    if printf '%s\n' "$_r" | grep -qxF "Component {$PKG/$PKG.MainActivity} new state: disabled-user" ||
       printf '%s\n' "$_r" | grep -qxF "Component {$PKG/.MainActivity} new state: disabled-user"; then
      echo hidden
    else
      echo "unknown:hide-launcher:$_r"; exit 1
    fi ;;

  open-settings)
    _r=$(am start -a android.settings.ACCESSIBILITY_SETTINGS 2>&1)
    _rc=$?
    if [ "$_rc" != 0 ]; then
      echo "fail:open-settings:$_r"
      exit 1
    fi
    case "$_r" in
      *Error*|*Exception*|*Permission\ Denial*) echo "fail:open-settings:$_r"; exit 1 ;;
    esac
    echo opened ;;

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
    _cur=$(settings get secure enabled_accessibility_services 2>/dev/null) || { echo 'fail:setting-read'; exit 1; }
    case "$_cur" in
      *"$_svc"*)
        _new=$(echo "$_cur" | tr ':' '\n' | grep -vxF "$_svc" | tr '\n' ':' | sed 's/:*$//')
        if [ -z "$_new" ]; then
          settings delete secure enabled_accessibility_services 2>/dev/null || { echo 'fail:setting-write'; exit 1; }
        else
          settings put secure enabled_accessibility_services "$_new" 2>/dev/null || { echo 'fail:setting-write'; exit 1; }
        fi
        _cur=$(settings get secure enabled_accessibility_services 2>/dev/null) || { echo 'fail:setting-read'; exit 1; }
        case "$_cur" in *"$_svc"*) echo 'fail:still-enabled'; exit 1 ;; esac
        echo disabled ;;
      *) echo notenabled ;;
    esac ;;

  sync)
    _result=$(sync 2>&1); _rc=$?
    if [ "$_rc" = 0 ]; then
      rm -f "$DATA/skipapk.sync_error"
    else
      printf '%s\n' "$_result" | cut -c1-512 > "$DATA/skipapk.sync_error"
      printf '%s sync: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$_result" >> "$DATA/skipapk.errors.log"
    fi
    [ -z "$_result" ] || printf '%s\n' "$_result" >&2
    exit "$_rc" ;;

  detect)
    _d=$(detect)
    if [ -n "$_d" ]; then echo "conflict=1"; echo "$_d" | while read -r p; do [ -n "$p" ] && echo "app=$p"; done
    else echo "conflict=0"; fi ;;

  status)
    is_installed && echo installed=1 || echo installed=0
    is_enabled && echo enabled=1 || echo enabled=0
    [ -f "$DATA/skipapk.install_error" ] && echo install_error=1 || echo install_error=0
    [ -f "$DATA/skipapk.sync_error" ] && echo sync_error=1 || echo sync_error=0
    [ -s "$RULES" ] && echo rules=$(grep -c '|' "$RULES" 2>/dev/null) || echo rules=0
    _d=$(detect)
    if [ -n "$_d" ]; then echo conflict=1; else echo conflict=0; fi
    [ -f "$EXT/skip_off" ] && echo moduleoff=1 || echo moduleoff=0
    # 包内清单是二进制的，unzip -p 读出来也是 aapt 压缩过的，这里不再瞎猜版本，
    # 只报「包里有没有 APK」和文件大小，够定位问题
    if [ -f "$APK" ]; then echo apk=1; echo apksize=$(stat -c %s "$APK" 2>/dev/null); else echo apk=0; fi
    echo apkver=$(cat "$DATA/skipapk.ver" 2>/dev/null || echo 0)
    # APK 点过多少次（skip_hits.log 行数），界面能直接看到「有没有在干活」
    if [ -s "$EXT/skip_hits.log" ]; then echo hits=$(wc -l < "$EXT/skip_hits.log" 2>/dev/null | tr -d ' '); else echo hits=0; fi ;;

  apkver)
    echo "$APKVER" ;;

  log)
    # 点击记录优先读 APK 写的 skip_hits.log（持久化，不会被 logcat 轮转清掉）；
    # 没有这个文件（旧 APK）就退回读 logcat 的 KsuSkip tag。
    if [ -s "$EXT/skip_hits.log" ]; then
      tail -n 40 "$EXT/skip_hits.log"
    else
      _o=$(logcat -d -t 300 -s KsuSkip:I 2>/dev/null)
      [ -n "$_o" ] || _o=$(logcat -d -t 300 2>/dev/null | grep -F KsuSkip | tail -n 40)
      [ -n "$_o" ] || _o=$(logcat -d 2>/dev/null | grep -F KsuSkip | tail -n 40)
      printf '%s\n' "$_o" | tail -n 40
    fi
    ;;

  setoff)
    # 模块关闭拦截 / 临时暂停时，让无障碍 APK 也停手。
    # APK 的 onAccessibilityEvent 里若 skip_off 文件存在就直接 return（不点击）。
    # 这里要写到 APK 自己的外部目录并 chown 给 app uid，否则 root 写出的文件 app 读不到。
    mkdir -p "$EXT" 2>/dev/null
    : > "$EXT/skip_off" 2>/dev/null
    _u=$(app_uid)
    [ -n "$_u" ] && [ "$_u" != 0 ] && chown "$_u:$_u" "$EXT/skip_off" 2>/dev/null
    echo ok ;;

  unsetoff)
    rm -f "$EXT/skip_off" 2>/dev/null
    echo ok ;;

  *) echo "usage: skipapk.sh install|remove|hide-launcher|open-settings|enable|disable|sync|detect|status|setoff|unsetoff|log" ;;
esac
