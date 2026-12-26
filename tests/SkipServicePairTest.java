import java.lang.reflect.Method;

public class SkipServicePairTest {
    public static void main(String[] args) throws Exception {
        Class<?> cls = Class.forName("io.ksuadblock.skip.SkipService");
        Method parse = cls.getDeclaredMethod("parsePair", String.class);
        Method parseRule = cls.getDeclaredMethod("parsePairRule", String.class);
        Method decide = cls.getDeclaredMethod("pairDecision", int.class, int.class, boolean.class, boolean.class);
        Method legacy = cls.getDeclaredMethod("useUnpairedRules", boolean.class, boolean.class, boolean.class);
        parse.setAccessible(true); parseRule.setAccessible(true); decide.setAccessible(true); legacy.setAccessible(true);
        String pkg = "com.jingdong.app.mall";
        check(pkg.equals(parse.invoke(null, "#PAIRv1|" + pkg + "|开屏广告|跳过")));
        for (String s : new String[] {
                "#PAIRv2|" + pkg + "|开屏广告|跳过",
                "#PAIRv1|" + pkg + "|开屏广告|取消",
                "#PAIRv1|" + pkg + "|开屏广告|拒绝",
                "#PAIRv1|" + pkg + "|=广告|跳过",
                "#PAIRv1|" + pkg + "|开屏广告|跳过|extra",
                "#PAIRv1|invalid|开屏广告|跳过",
                pkg + "|跳过" }) check(parse.invoke(null, s) == null);

        // 李跳跳常见成对规则：id 条件可为文字或资源 ID，动作可为中文、英文资源 ID。
        for (String line : new String[] {
                "#PAIRv1|" + pkg + "|广告|跳过",
                "#PAIRv1|" + pkg + "|推荐广告|关闭",
                "#PAIRv1|" + pkg + "|iv_ad|close",
                "#PAIRv1|" + pkg + "|开屏广告|跳过",
                "#PAIRv1|" + pkg + "|开屏广告|iv_close",
                "#PAIRv1|" + pkg + "|@splash_skip|@skip_btn" })
            check(parseRule.invoke(null, line) != null);
        // 条件/动作带危险词、裸条件、裸跳过条件或宽泛动作不能进入配对。
        for (String line : new String[] {
                "#PAIRv1|" + pkg + "|开屏广告|跳过登录",
                "#PAIRv1|" + pkg + "|立即删除|跳过",
                "#PAIRv1|" + pkg + "|跳过|跳过",
                "#PAIRv1|" + pkg + "|skip|close",
                "#PAIRv1|" + pkg + "|广告|更多",
                "#PAIRv1|" + pkg + "|隐私|跳过",
                "#PAIRv1|" + pkg + "|a&b|关闭" })
            check(parseRule.invoke(null, line) == null);

        check((Boolean) decide.invoke(null, 1, 1, true, true));
        check(!(Boolean) decide.invoke(null, 0, 1, true, true));
        check(!(Boolean) decide.invoke(null, 1, 0, true, true));
        check(!(Boolean) decide.invoke(null, 1, 2, true, true));
        check(!(Boolean) decide.invoke(null, 2, 1, true, true));
        check(!(Boolean) decide.invoke(null, 1, 1, false, true));
        check(!(Boolean) decide.invoke(null, 1, 1, true, false));
        check(!(Boolean) legacy.invoke(null, false, false, false));
        check((Boolean) legacy.invoke(null, true, false, false));
        check((Boolean) legacy.invoke(null, false, true, false));
        check((Boolean) legacy.invoke(null, false, false, true));
        System.out.println("pair parser and decision cases passed");
    }
    private static void check(boolean ok) { if (!ok) throw new AssertionError(); }
}
