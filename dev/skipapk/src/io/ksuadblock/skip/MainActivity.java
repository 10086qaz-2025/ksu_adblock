package io.ksuadblock.skip;

import android.app.Activity;
import android.content.Intent;
import android.graphics.Color;
import android.os.Bundle;
import android.provider.Settings;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.io.File;

/** 极简状态页：看服务有没有开、规则有没有读到、一键去开启。不联网、无权限。 */
public class MainActivity extends Activity {

    private TextView status;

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
        refresh();
    }

    private void refresh() {
        boolean on = isServiceOn();
        File ext = getExternalFilesDir(null);
        File rf = new File(ext, "skip_rules.txt");
        File off = new File(ext, "skip_off");
        StringBuilder sb = new StringBuilder();
        sb.append("无障碍服务：").append(on ? "已开启 ✓" : "未开启 ✗").append('\n');
        sb.append("规则文件：").append(rf.exists() ? ("已就绪（" + rf.length() + " 字节）") : "未找到").append('\n');
        sb.append("模块状态：").append(off.exists() ? "已停用（模块暂停中）" : "正常").append('\n');
        sb.append("规则路径：").append(rf.getAbsolutePath());
        status.setText(sb.toString());
    }

    private boolean isServiceOn() {
        try {
            String s = Settings.Secure.getString(getContentResolver(),
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES);
            if (TextUtils.isEmpty(s)) return false;
            return s.contains(getPackageName() + "/" + SkipService.class.getName());
        } catch (Throwable t) { return false; }
    }
}
