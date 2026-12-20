package io.ksuadblock.skip;

import android.app.Activity;
import android.content.ComponentName;
import android.content.Intent;
import android.graphics.Color;
import android.os.Bundle;
import android.provider.Settings;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.io.File;

/** 极简状态页：只展示可观察的设置和文件，不推断服务连接或规则生效。 */
public class MainActivity extends Activity {

    private TextView status;
    private final Runnable statusListener = this::refresh;

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);

        int pad = (int) (16 * getResources().getDisplayMetrics().density);
        ScrollView sv = new ScrollView(this);
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(pad, pad, pad, pad);
        root.setBackgroundColor(Color.parseColor("#0d1117"));

        TextView title = new TextView(this);
        title.setText("净网 · 开屏跳过");
        title.setTextSize(20);
        title.setTextColor(Color.parseColor("#eef2ff"));
        root.addView(title);

        TextView tip = new TextView(this);
        tip.setText("只做一件事：应用出现「跳过」类按钮时帮你点掉。\n"
            + "规则由「净网 · 去广告」模块生成，本应用不联网、不上传数据、不读输入框。");
        tip.setTextSize(13);
        tip.setTextColor(Color.parseColor("#a1a1aa"));
        tip.setPadding(0, pad / 2, 0, pad);
        root.addView(tip);

        status = new TextView(this);
        status.setTextSize(14);
        status.setTextColor(Color.parseColor("#eef2ff"));
        status.setPadding(0, 0, 0, pad);
        root.addView(status);

        Button open = new Button(this);
        open.setText("去开启无障碍服务");
        open.setOnClickListener(new View.OnClickListener() {
            public void onClick(View v) {
                try {
                    startActivity(new Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS));
                } catch (Throwable ignored) {}
            }
        });
        root.addView(open);

        TextView hint = new TextView(this);
        hint.setText("\n开启后回到本页可看到状态。\n"
            + "如果已安装 GKD / 李跳跳，建议只保留一个，避免同一按钮被点两次。");
        hint.setTextSize(12);
        hint.setTextColor(Color.parseColor("#7c7c85"));
        root.addView(hint);

        sv.addView(root);
        setContentView(sv);
    }

    @Override
    protected void onResume() {
        super.onResume();
        ProcessStatus.listen(statusListener);
        refresh();
    }

    @Override protected void onPause() {
        ProcessStatus.unlisten(statusListener);
        super.onPause();
    }

    private void refresh() {
        if (status == null) return;
        Boolean on = isServiceEnabledInSettings();
        File ext = getExternalFilesDir(null);
        if (ext == null) ext = new File("/sdcard/Android/data/io.ksuadblock.skip/files");
        File rf = new File(ext, "skip_rules.txt");
        File off = new File(ext, "skip_off");
        StringBuilder sb = new StringBuilder();
        sb.append("无障碍设置：").append(StatusText.service(on)).append('\n');
        sb.append("服务连接：").append(StatusText.connection(ProcessStatus.connected())).append('\n');
        sb.append("规则加载：").append(StatusText.load(ProcessStatus.load())).append('\n');
        sb.append("规则文件：").append(StatusText.rules(filePresent(rf))).append('\n');
        sb.append("停用标记：").append(StatusText.off(filePresent(off))).append('\n');
        sb.append("规则路径：").append(rf.getAbsolutePath());
        status.setText(sb.toString());
    }

    private Boolean isServiceEnabledInSettings() {
        try {
            String s = Settings.Secure.getString(getContentResolver(),
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES);
            if (s == null) return null;
            ComponentName target = new ComponentName(this, SkipService.class);
            for (String entry : s.split(":")) {
                if (target.equals(ComponentName.unflattenFromString(entry))) return true;
            }
            return false;
        } catch (RuntimeException t) { return null; }
    }

    private Boolean filePresent(File file) {
        try { return file.exists() ? Boolean.TRUE : null; }
        catch (SecurityException e) { return null; }
    }
}
