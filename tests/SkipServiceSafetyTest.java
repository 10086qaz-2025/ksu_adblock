import java.lang.reflect.Method;
import java.util.Arrays;
import java.util.Collections;

public class SkipServiceSafetyTest {
    public static void main(String[] args) throws Exception {
        Class<?> service = Class.forName("io.ksuadblock.skip.SkipService");
        Method match = service.getDeclaredMethod("matchesAdButton", String.class, String.class, java.util.List.class);
        match.setAccessible(true);
        check(match, true, "跳过广告", "", new String[0]);
        check(match, true, "", "Skip Ad 5s", new String[0]);
        check(match, true, "关闭广告", "", new String[]{"关闭广告"});
        check(match, false, "跳过", "", new String[0]);
        check(match, false, "跳过", "", new String[]{"跳过"}); // 微博图中的可见文字
        check(match, false, "3 跳过", "", new String[]{"跳过"}); // 另一张图中的可见文字
        check(match, false, "", "", new String[0]); // 包括仅有 skip 资源 ID
        check(match, false, "跳过登录", "", new String[]{"跳过登录"});
        check(match, false, "跳过广告并支付", "", new String[]{"跳过广告并支付"});
        check(match, false, "跳过广告", "确认购买", new String[0]);
        check(match, false, "点击跳过广告领取奖励", "", new String[0]);
        check(match, false, "关闭广告并领取", "", new String[]{"关闭广告"});
        check(match, false, "跳过设置", "", new String[0]);
        System.out.println("13 safety cases passed");
    }
    private static void check(Method m, boolean expected, String text, String desc, String[] rules) throws Exception {
        boolean actual = (Boolean)m.invoke(null, text, desc, Arrays.asList(rules));
        if (actual != expected) throw new AssertionError(text + "/" + desc + " expected " + expected);
    }
}
