#!/system/bin/sh
# 仅恢复可确认归属的夸克登记项；不扫描规则、应用目录或猜测权限。
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
PKG=com.quark.browser
FAILED=0

# pathlock 的登记只有路径，没有对象身份或原权限；新旧记录无法区分。
# 其 unlock 会按模式猜测 chmod，因此不能安全地代为调用。
if [ -f "$DATA/pathlock_done.txt" ] &&
   grep -qE '^/data/(data/com\.quark\.browser/|user/[0-9]+/com\.quark\.browser/|user_de/[0-9]+/com\.quark\.browser/|media/[0-9]+/Android/data/com\.quark\.browser/)' "$DATA/pathlock_done.txt"; then
  echo 'pathlock 登记缺少对象身份和原权限，保留记录，请人工核查。' >&2
  FAILED=1
fi
if [ -e "$DATA/pathlock.pending" ]; then
  echo 'pathlock 存在未完成事务，保留记录，请人工核查。' >&2
  FAILED=1
fi

# splash 新格式含类型和设备号:inode。旧格式不能自动恢复，即使它仍带 immutable。
# 锁外筛选仅用于发现候选；unlock-owned 在锁内重新核验唯一性与归属。
if [ -f "$DATA/splash_locked.list" ]; then
  if [ ! -r "$DATA/splash_locked.list" ]; then
    echo '无法读取 splash 登记，请人工核查。' >&2
    FAILED=1
  else
    records=$(awk -v p="$PKG" '$1 == p { print }' "$DATA/splash_locked.list") || exit 1
    if [ -n "$records" ]; then
      while IFS= read -r line; do
        [ -n "$line" ] || continue
        set -f
        set -- $line
        set +f
        if [ "$#" -ne 4 ] || { [ "$3" != S ] && [ "$3" != W ]; } ||
           ! printf '%s\n' "$4" | grep -qE '^[0-9]+:[0-9]+$'; then
          echo 'splash 旧版或无效登记，保留记录，请人工核查。' >&2
          FAILED=1
          continue
        fi
        count=$(awk -v p="$PKG" -v r="$2" '$1 == p && $2 == r {n++} END {print n+0}' "$DATA/splash_locked.list") || exit 1
        if [ "$count" != 1 ]; then
          echo 'splash 重复登记，保留记录，请人工核查。' >&2
          FAILED=1
          continue
        fi
        if [ ! -f "$MODDIR/scripts/splash.sh" ] || ! sh "$MODDIR/scripts/splash.sh" unlock-owned "$PKG" "$2"; then
          echo 'splash 解锁失败，保留登记，请检查锁冲突或对象身份。' >&2
          FAILED=1
        fi
      done <<EOF
$records
EOF
    fi
  fi
fi
if [ "$FAILED" -ne 0 ]; then
  echo '恢复未完成；未自动处理归属不明的记录。' >&2
  exit 1
fi
echo '已处理可确认归属的夸克登记；未扫描其他文件。'
