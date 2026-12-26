package io.ksuadblock.skip;

import android.accessibilityservice.AccessibilityService;
import android.accessibilityservice.GestureDescription;
import android.content.Context;
import android.content.Intent;
import android.graphics.Path;
import android.graphics.Rect;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.system.StructStat;
import android.util.Log;
import android.view.accessibility.AccessibilityEvent;
import android.view.accessibility.AccessibilityNodeInfo;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileReader;
import java.io.FileInputStream;
import java.io.InputStreamReader;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * 只做「找到跳过类按钮并点掉」的无障碍服务。
 *
 * 规则来源：净网 · 去广告模块写到本应用外部目录的 skip_rules.txt
 *   /sdcard/Android/data/io.ksuadblock.skip/files/skip_rules.txt
 * 格式（与模块一致）：
 *   包名|关键词
 *   包名|@0.90,0.06
 *
 * 安全约束：
 *  - 关键词黑名单：支付/购买/删除/卸载/注销等一律不点
 *  - 同一控件 2 秒内不重复点；同一包 5 秒内最多 3 次
 *  - 模块可通过 skip_off 文件立刻停用本服务
 *  - 不读取 EditText 内容，不上传任何数据
 */
public class SkipService extends AccessibilityService {

    private static final String TAG = "KsuSkip";
    /** 危险动作词：命中就绝不点击，防止误点支付/删除 */
    private static final String[] BLOCK = {
        "支付", "付款", "购买", "充值", "开通", "订购", "确认订单", "提交订单",
        "删除", "卸载", "注销", "退出登录", "清除数据", "重置", "格式化", "恢复出厂",
        "安装", "允许", "同意", "授权", "确定", "确认", "下一步", "立即升级",
        // 非广告的「跳过」类按钮，误触高发，一律不点
        "跳过更新", "跳过实名", "跳过绑定", "跳过登录", "跳过引导", "跳过教程",
        "跳过新手", "跳过任务", "跳过签到", "跳过领取", "跳过验证", "跳过认证",
        "跳过完善", "跳过设置", "不再提醒", "暂不", "稍后", "下次再说", "我知道了",
        "立即体验", "立即开始", "开始使用", "去开启", "去设置", "去登录", "去绑定"
    };

    /** 极宽泛的关键词：单字命中率太高，日常正常界面到处是这些字，导入规则时直接丢弃 */
    private static final Set<String> WIDE_WORDS = new HashSet<>(java.util.Arrays.asList(
        "广告", "关闭", "更多", "取消", "设置", "通知", "消息", "确定", "知道了",
        "关闭按钮", "不感兴趣", "关闭此条广告", "close", "skip", "跳过", "下载", "立即", "前往"
    ));

    private Map<String, List<String>> kwCache = new HashMap<>();
    private Map<String, String> coordCache = new HashMap<>();
    // 「跳过」虽然不能作为任意子串匹配，但应保留包名以启用安全的跳过按钮识别。
    private Set<String> skipPackages = new HashSet<>();
    private Map<String, List<PairRule>> pairRules = new HashMap<>();
    private RulesReloader<RuleStamp, RuleSnapshot> rulesReloader;
    private static final long RULES_RETRY_MS = 1000;
    private File rulesFile;
    private File offFile;
    /** 点击记录：追加写，用户可据此确认「无障碍跳过真的在干活」（logcat 会被轮转清掉） */
    private File hitsFile;

    private long lastTapAt = 0;
    private String lastTapTag = "";
    private final Map<String, long[]> pkgCounter = new HashMap<>();

    /** 只在应用切到前台后的这段时间内动手。
     *  导入的第三方规则（李跳跳/GKD）里有很多「广告」「更多」「关闭」这种宽泛词，
     *  如果全程常驻监听，日常刷列表时很可能点到不该点的东西。
     *  限制在观察到前台包切换后的 8 秒内；并非应用真实启动时间。 */
    private static final long ACT_WINDOW_MS = 8000;
    private String fgPkg = "";
    private long fgSince = 0;

    @Override
    protected void onServiceConnected() {
        super.onServiceConnected();
        File ext = getExternalFilesDir(null);
        if (ext == null) ext = new File("/sdcard/Android/data/io.ksuadblock.skip/files");
        rulesFile = new File(ext, "skip_rules.txt");
        offFile = new File(ext, "skip_off");
        hitsFile = new File(ext, "skip_hits.log");
        ProcessStatus.connected(this);
        Log.i(TAG, "服务已连接，规则文件=" + rulesFile);
    }

    @Override public boolean onUnbind(Intent intent) {
        ProcessStatus.disconnected(this);
        return super.onUnbind(intent);
    }

    @Override public void onDestroy() {
        ProcessStatus.disconnected(this);
        super.onDestroy();
    }

    @Override
    public void onAccessibilityEvent(AccessibilityEvent event) {
        if (event == null) return;
        if (offFile != null && offFile.exists()) return;       // 模块停用了本服务

        CharSequence pn = event.getPackageName();
        if (pn == null) return;
        String pkg = pn.toString();
        if (pkg.equals(getPackageName())) return;               // 不处理自己

        AccessibilityNodeInfo root = getRootInActiveWindow();
        if (root == null) return;
        try {
            CharSequence rootPkg = root.getPackageName();
            if (rootPkg == null || !pkg.contentEquals(rootPkg)) return;
            // 只用与活动窗口一致的事件更新前台计时，避免后台事件反复重置窗口。
            long now0 = SystemClock.elapsedRealtime();
            if (!pkg.equals(fgPkg)) { fgPkg = pkg; fgSince = now0; }
            reloadIfStale();
            if (now0 - fgSince > ACT_WINDOW_MS) return;
            List<String> kws = kwCache.get(pkg);
            String coord = coordCache.get(pkg);
            List<PairRule> prules = pairRules.get(pkg);
            if ((kws == null || kws.isEmpty()) && coord == null && !skipPackages.contains(pkg)
                    && (prules == null || prules.isEmpty())) return;
            // 配对规则不能因页面上出现任意“跳过广告”就绕开其触发条件。
            Hit hit = useUnpairedRules(kws != null && !kws.isEmpty(), coord != null,
                    skipPackages.contains(pkg)) ? find(root, pkg, kws) : null;
            List<PairRule> rules = prules;
            if (hit == null && rules != null) hit = findPair(root, pkg, rules);
            if (hit != null) {
                try {
                    if (allowed(pkg, hit) && tap(hit)) {
                        Log.i(TAG, "已点击 " + pkg + " " + hit.label);
                        noteHit(pkg, hit.label);
                    }
                } finally { hit.node.recycle(); }
            }
        } catch (Throwable t) {
            Log.w(TAG, "处理失败: " + t);
        } finally {
            try { root.recycle(); } catch (Throwable ignored) {}
        }
    }

    /** 成对规则：先出现 marker（条件控件），再点击 target（动作控件）。 */
    static final class PairRule {
        final String pkg, marker, target;
        PairRule(String pkg, String marker, String target) {
            this.pkg = pkg; this.marker = marker; this.target = target;
        }
    }
    private static final java.util.regex.Pattern PAIR_NAME =
            java.util.regex.Pattern.compile("^[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z][A-Za-z0-9_]*)+$");

    /** 解析 #PAIRv1|包名|条件文字或@resourceId|动作文字或@resourceId。 */
    static PairRule parsePairRule(String line) {
        String[] fields = line.split("\\|", -1);
        if (fields.length != 4 || !fields[0].equals("#PAIRv1") || !PAIR_NAME.matcher(fields[1]).matches())
            return null;
        String marker = fields[2].trim(), target = fields[3].trim();
        if (marker.isEmpty() || target.isEmpty() || marker.length() > 48 || target.length() > 48)
            return null;
        if (marker.contains("|") || target.contains("|") || marker.contains("&") || target.contains("&"))
            return null;
        for (String b : BLOCK)
            if (marker.contains(b) || target.contains(b)) return null;
        String ml = marker.toLowerCase(), tl = target.toLowerCase();
        boolean adMarker = ml.contains("广告") || ml.contains("廣告") || ml.contains("开屏")
                || ml.contains("splash") || ml.contains("ad_") || ml.equals("ad");
        if (WIDE_WORDS.contains(ml) && !adMarker) return null;
        if (WIDE_WORDS.contains(tl) && !(tl.equals("关闭") || tl.equals("close") || tl.equals("取消")
                || tl.equals("跳过") || tl.equals("跳過"))) return null;
        // 条件文字同样是裸「跳过/skip」时没有触发语义，拒绝。
        if (marker.equalsIgnoreCase("skip") || marker.equals("跳过") || marker.equals("跳過")) return null;
        if (target.equalsIgnoreCase("skip") || target.equals("跳过")) {
            if (!(marker.equals("开屏广告") || marker.contains("广告")
                    || marker.toLowerCase().contains("splash") || marker.toLowerCase().contains("ad_")))
                return null;
        }
        return new PairRule(fields[1], marker, target);
    }
    /** Compatibility wrapper for older callers/tests; only recognizes the original literal pair. */
    static String parsePair(String line) {
        PairRule r = parsePairRule(line);
        return r != null && r.marker.equals("开屏广告") && r.target.equals("跳过") ? r.pkg : null;
    }

    static boolean pairDecision(int markers, int candidates, boolean safe, boolean local) {
        return markers == 1 && candidates == 1 && safe && local;
    }

    static boolean useUnpairedRules(boolean keywords, boolean coordinates, boolean skipPackage) {
        return keywords || coordinates || skipPackage;
    }

    private Hit findPair(AccessibilityNodeInfo root, String pkg, List<PairRule> rules) {
        for (PairRule rule : rules) {
            PairScan scan = new PairScan(rule);
            scanPair(root, pkg, scan);
            boolean local = scan.markers == 1 && scan.candidates == 1 && scan.candidate != null
                    && scan.marker != null && sharesLocalAncestor(scan.marker, scan.candidate.node);
            if (scan.marker != null) scan.marker.recycle();
            if (pairDecision(scan.markers, scan.candidates, scan.candidate != null, local)) return scan.candidate;
            if (scan.candidate != null) scan.candidate.node.recycle();
        }
        return null;
    }

    private static final class PairScan {
        final PairRule rule; int markers, candidates; Hit candidate; AccessibilityNodeInfo marker;
        PairScan(PairRule rule) { this.rule = rule; }
    }

    private static boolean pairField(String text, String desc, String id, String target) {
        String want = target.startsWith("@") ? target.substring(1) : target;
        if (target.startsWith("@"))
            return id != null && (id.equals(want) || id.endsWith("/" + want));
        if ((text != null && text.trim().equalsIgnoreCase(want))
                || (desc != null && desc.trim().equalsIgnoreCase(want))) return true;
        // 李跳跳常把 id/action 写成资源 ID（如 iv_close / close_btn），也允许按后缀匹配。
        return id != null && !want.contains(" ") && (id.equals(want) || id.endsWith("/" + want));
    }

    private void scanPair(AccessibilityNodeInfo node, String pkg, PairScan scan) {
        CharSequence owner = node.getPackageName();
        if (owner == null || !pkg.contentEquals(owner)) return;
        boolean visible = node.isVisibleToUser() && !node.isEditable();
        String text = visible ? s(node.getText()) : "";
        String desc = visible ? s(node.getContentDescription()) : "";
        String id = visible ? s(node.getViewIdResourceName()) : "";
        if (visible && pairField(text, desc, id, scan.rule.marker) && !hasUnsafeAncestor(node, pkg)) {
            boolean safe = true;
            for (String b : BLOCK) if (text.contains(b) || desc.contains(b)) safe = false;
            if (safe) {
                scan.markers++;
                if (scan.marker == null) scan.marker = AccessibilityNodeInfo.obtain(node);
            }
        }
        int count = node.getChildCount();
        if (visible && node.isClickable() && count == 0
                && pairField(text, desc, id, scan.rule.target)) {
            // Count even unsafe or disabled matches: ambiguity must fail closed.
            scan.candidates++;
            boolean safe = node.isEnabled() && !hasUnsafeAncestor(node, pkg);
            for (String b : BLOCK) if (text.contains(b) || desc.contains(b)) safe = false;
            Rect r = new Rect();
            node.getBoundsInScreen(r);
            if (r.width() <= 0 || r.height() <= 0
                    || r.height() > getResources().getDisplayMetrics().heightPixels / 4) safe = false;
            if (safe && scan.candidate == null) {
                Hit h = new Hit();
                h.node = AccessibilityNodeInfo.obtain(node);
                h.label = text.isEmpty() ? desc : text;
                h.area = r.width() * r.height(); h.cx = r.centerX(); h.cy = r.centerY();
                scan.candidate = h;
            }
        }
        for (int i = 0; i < count; i++) {
            AccessibilityNodeInfo child = node.getChild(i);
            if (child == null) continue;
            try { scanPair(child, pkg, scan); } finally { child.recycle(); }
        }
    }

    /** Require a small, non-root common container no more than four edges away. */
    private boolean sharesLocalAncestor(AccessibilityNodeInfo marker, AccessibilityNodeInfo target) {
        AccessibilityNodeInfo a = marker.getParent();
        try {
            for (int i = 0; a != null && i < 4; i++) {
                AccessibilityNodeInfo b = target.getParent();
                try {
                    for (int j = 0; b != null && j < 4; j++) {
                        if (a.equals(b)) {
                            AccessibilityNodeInfo above = a.getParent();
                            if (above == null) return false;
                            above.recycle();
                            Rect r = new Rect();
                            a.getBoundsInScreen(r);
                            int w = getResources().getDisplayMetrics().widthPixels;
                            int h = getResources().getDisplayMetrics().heightPixels;
                            return r.width() > 0 && r.height() > 0 && w > 0 && h > 0
                                    && (long) r.width() * r.height() <= (long) w * h / 2;
                        }
                        AccessibilityNodeInfo next = b.getParent();
                        b.recycle(); b = next;
                    }
                } finally { if (b != null) b.recycle(); }
                AccessibilityNodeInfo next = a.getParent();
                a.recycle(); a = next;
            }
            return false;
        } finally { if (a != null) a.recycle(); }
    }

    /** 深度优先找「面积最小且文字含关键词」的叶子控件 */
    private Hit find(AccessibilityNodeInfo node, String pkg, List<String> kws) {
        if (node == null) return null;
        CharSequence cp = node.getPackageName();
        if (cp != null && !pkg.equals(cp.toString())) return null;

        Hit best = null;
        int count = node.getChildCount();
        for (int i = 0; i < count; i++) {
            AccessibilityNodeInfo ch = node.getChild(i);
            if (ch == null) continue;
            Hit h = find(ch, pkg, kws);
            if (h != null) {
                if (best == null || h.area < best.area) {
                    if (best != null) best.node.recycle();
                    best = h;
                } else h.node.recycle();
            }
            try { ch.recycle(); } catch (Throwable ignored) {}
        }
        if (best != null) return best;

        // 自己也算候选
        String text = s(node.getText());
        String desc = s(node.getContentDescription());
        String rid = s(node.getViewIdResourceName());
        if (count != 0 || !node.isVisibleToUser() || node.isEditable() || !node.isClickable()
                || text.length() > 24 || desc.length() > 24) return null;
        if (!matchesAdButton(text, desc, kws) || hasUnsafeAncestor(node, pkg)) return null;

        Rect r = new Rect();
        node.getBoundsInScreen(r);
        if (r.width() <= 0 || r.height() <= 0) return null;
        int screenH = getResources().getDisplayMetrics().heightPixels;
        if (r.height() > screenH / 4) return null;                    // 太大是容器，不是按钮

        Hit h = new Hit();
        h.node = AccessibilityNodeInfo.obtain(node);
        h.label = text.isEmpty() ? (desc.isEmpty() ? rid : desc) : text;
        h.area = r.width() * r.height();
        h.cx = r.centerX();
        h.cy = r.centerY();
        return h;
    }

    /** 仅匹配控件自身明确的广告操作；资源 ID 和裸「跳过」不能证明是广告。 */
    private static boolean matchesAdButton(String text, String desc, List<String> kws) {
        for (String b : BLOCK) if (text.contains(b) || desc.contains(b)) return false;
        String[] labels = {text.trim().toLowerCase(java.util.Locale.ROOT),
                desc.trim().toLowerCase(java.util.Locale.ROOT)};
        for (String label : labels) {
            if (label.matches("(?:跳过广告|跳過廣告|skip ad|skip ads|ad skip)(?:\\s*[0-9]+\\s*[s秒]?)?")) return true;
            if (!(label.contains("广告") || label.contains("廣告")
                    || label.matches(".*\\bads?\\b.*"))) continue;
            if (kws != null) for (String k : kws) {
                if (k != null && label.equals(k.trim().toLowerCase(java.util.Locale.ROOT))) return true;
            }
        }
        return false;
    }

    private static boolean hasUnsafeAncestor(AccessibilityNodeInfo node, String pkg) {
        AccessibilityNodeInfo parent = node.getParent();
        try {
            while (parent != null) {
                CharSequence owner = parent.getPackageName();
                if ((owner != null && !pkg.contentEquals(owner)) || parent.isEditable()) return true;
                String text = s(parent.getText()), desc = s(parent.getContentDescription());
                for (String b : BLOCK) if (text.contains(b) || desc.contains(b)) return true;
                AccessibilityNodeInfo next = parent.getParent();
                parent.recycle();
                parent = next;
            }
            return false;
        } finally {
            if (parent != null) parent.recycle();
        }
    }

    /** 安全闸：危险词不点 + 频率限制 */
    private boolean allowed(String pkg, Hit h) {
        String lab = h.label == null ? "" : h.label;
        for (String b : BLOCK) {
            if (lab.contains(b)) {
                Log.i(TAG, "跳过危险控件: " + lab);
                return false;
            }
        }
        String tag = pkg + "|" + h.cx + "," + h.cy + "|" + lab;
        long now = System.currentTimeMillis();
        if (tag.equals(lastTapTag) && now - lastTapAt < 2000) return false;

        long[] c = pkgCounter.get(pkg);
        if (c == null) { c = new long[]{0, 0}; pkgCounter.put(pkg, c); }
        if (now - c[0] > 5000) { c[0] = now; c[1] = 0; }
        if (c[1] >= 3) return false;

        lastTapTag = tag; lastTapAt = now; c[1]++;
        return true;
    }

    /** 记一次点击：追加一行到 skip_hits.log（最多留最近 200 行），失败不影响点击 */
    private void noteHit(String pkg, String label) {
        if (hitsFile == null) return;
        try {
            String line = new java.text.SimpleDateFormat("MM-dd HH:mm:ss", java.util.Locale.US)
                    .format(new java.util.Date()) + " " + pkg + " " + label;
            java.util.List<String> lines = new java.util.ArrayList<>();
            if (hitsFile.exists()) {
                java.io.BufferedReader br = new java.io.BufferedReader(new java.io.FileReader(hitsFile));
                String l;
                while ((l = br.readLine()) != null) { if (!l.isEmpty()) lines.add(l); }
                br.close();
            }
            lines.add(line);
            if (lines.size() > 200) lines = lines.subList(lines.size() - 200, lines.size());
            java.io.PrintWriter pw = new java.io.PrintWriter(new java.io.FileWriter(hitsFile, false));
            for (String l : lines) pw.println(l);
            pw.close();
        } catch (Throwable ignored) {}
    }

    private boolean tap(Hit h) {
        try {
            AccessibilityNodeInfo n = h.node;
            if (n.isVisibleToUser() && !n.isEditable() && n.isClickable()
                    && n.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return true;
        } catch (Throwable ignored) {}
        return false; // 不以坐标手势替代失败的节点点击，避免点到窗口变化后的其他内容。
    }

    @SuppressWarnings("deprecation")
    private boolean tapCoord(String coord) {
        try {
            String[] xy = coord.split(",");
            float rx = Float.parseFloat(xy[0].trim());
            float ry = Float.parseFloat(xy[1].trim());
            int w = getResources().getDisplayMetrics().widthPixels;
            int h = getResources().getDisplayMetrics().heightPixels;
            return tapXY((int) (w * rx), (int) (h * ry));
        } catch (Throwable t) { return false; }
    }

    private boolean tapXY(int x, int y) {
        if (Build.VERSION.SDK_INT < 24) return false;
        try {
            Path p = new Path();
            p.moveTo(x, y);
            GestureDescription.StrokeDescription st =
                new GestureDescription.StrokeDescription(p, 0, 40);
            GestureDescription gd = new GestureDescription.Builder().addStroke(st).build();
            return dispatchGesture(gd, null, null);
        } catch (Throwable t) { return false; }
    }

    // Compare identity as well as metadata: a rename can replace a file while preserving mtime.
    private static boolean sameRulesFile(StructStat a, StructStat b) {
        return a != null && b != null && a.st_dev == b.st_dev && a.st_ino == b.st_ino
                && a.st_size == b.st_size && a.st_mtime == b.st_mtime
                && a.st_ctime == b.st_ctime;
    }

    private static final class RuleStamp {
        final StructStat stat;
        final long millis;
        RuleStamp(StructStat stat, long millis) { this.stat = stat; this.millis = millis; }
    }

    private static final class RuleSnapshot {
        final Map<String, List<String>> keywords = new HashMap<>();
        final Map<String, String> coordinates = new HashMap<>();
        final Set<String> skips = new HashSet<>();
        final Map<String, List<PairRule>> pairs = new HashMap<>();
    }

    private RuleSnapshot parseRules(BufferedReader br) throws java.io.IOException {
        RuleSnapshot result = new RuleSnapshot();
        Map<String, List<String>> keywords = result.keywords;
        Map<String, String> coordinates = result.coordinates;
        Set<String> skips = result.skips;
        Map<String, List<PairRule>> pairs = result.pairs;
            String line;
            while ((line = br.readLine()) != null) {
                line = line.trim();
                if (line.isEmpty()) continue;
                if (line.startsWith("#")) {
                    PairRule pair = parsePairRule(line);
                    if (pair != null) {
                        List<PairRule> list = pairs.get(pair.pkg);
                        if (list == null) { list = new ArrayList<>(); pairs.put(pair.pkg, list); }
                        list.add(pair);
                    }
                    continue;
                }
                int i = line.indexOf('|');
                if (i <= 0 || i >= line.length() - 1) continue;
                String pkg = line.substring(0, i).trim();
                String val = line.substring(i + 1).trim();
                if (pkg.isEmpty() || val.isEmpty()) continue;
                if (val.startsWith("@")) coordinates.put(pkg, val.substring(1));
                else {
                    // 过滤过短（<2 字）与纯宽泛词，减少「广告/关闭/更多」这类词造成的误触
                    String kw = val.trim();
                    if (kw.length() < 2) continue;
                    if (kw.equalsIgnoreCase("skip") || kw.equals("跳过") || kw.equals("跳過")) {
                        skips.add(pkg);
                        continue;
                    }
                    if (WIDE_WORDS.contains(kw.toLowerCase())) continue;
                    List<String> l = keywords.get(pkg);
                    if (l == null) { l = new ArrayList<>(); keywords.put(pkg, l); }
                    l.add(val);
                }
            }
        return result;
    }

    private void reloadIfStale() {
        if (rulesFile == null) return;
        if (rulesReloader == null) {
            rulesReloader = new RulesReloader<>(new RulesReloader.Source<RuleStamp>() {
                public RuleStamp stat() throws Exception {
                    try {
                        StructStat stat = Os.stat(rulesFile.getAbsolutePath());
                        return new RuleStamp(stat, rulesFile.lastModified());
                    } catch (ErrnoException e) {
                        if (e.errno == OsConstants.ENOENT) return null;
                        throw e;
                    }
                }
                public RulesReloader.Opened<RuleStamp> open() throws Exception {
                    final FileInputStream in = new FileInputStream(rulesFile);
                    final RulesReloader.CountingInputStream counted = new RulesReloader.CountingInputStream(in);
                    final BufferedReader reader = new BufferedReader(new InputStreamReader(counted));
                    return new RulesReloader.Opened<RuleStamp>() {
                        public RuleStamp stat() throws Exception {
                            // The path millis is independently checked again after closing.
                            return new RuleStamp(Os.fstat(in.getFD()), rulesFile.lastModified());
                        }
                        public BufferedReader reader() { return reader; }
                        public void verifyComplete() throws Exception {
                            counted.verifyComplete(Os.fstat(in.getFD()).st_size);
                        }
                        public void close() throws Exception { reader.close(); }
                    };
                }
            }, this::parseRules,
            (a, b) -> a != null && b != null && sameRulesFile(a.stat, b.stat) && a.millis == b.millis,
            RuleSnapshot::new, RULES_RETRY_MS);
        }
        try {
            RulesReloader.Result result = rulesReloader.check(SystemClock.elapsedRealtime());
            RuleSnapshot snapshot = rulesReloader.snapshot();
            kwCache = snapshot.keywords; coordCache = snapshot.coordinates;
            skipPackages = snapshot.skips; pairRules = snapshot.pairs;
            if (result == RulesReloader.Result.LOADED)
                ProcessStatus.result(this, ProcessStatus.Load.SUCCESS);
            else if (result == RulesReloader.Result.UNCHANGED)
                ProcessStatus.verifiedUnchanged(this);
            else if (result == RulesReloader.Result.MISSING_PENDING)
                ProcessStatus.result(this, ProcessStatus.Load.MISSING_PENDING);
            else if (result == RulesReloader.Result.MISSING_CLEARED)
                ProcessStatus.result(this, ProcessStatus.Load.MISSING_CLEARED);
        } catch (Exception e) {
            ProcessStatus.result(this, ProcessStatus.Load.FAILURE);
            Log.w(TAG, "读规则失败: " + e);
        }
    }

    private static String s(CharSequence c) { return c == null ? "" : c.toString(); }

    @Override public void onInterrupt() {}

    private static class Hit {
        AccessibilityNodeInfo node;
        String label;
        int area, cx, cy;
    }
}
