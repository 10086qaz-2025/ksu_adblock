import java.lang.reflect.Method;

public class SkipServicePairTest {
    public static void main(String[] args) throws Exception {
        Class<?> cls = Class.forName("io.ksuadblock.skip.SkipService");
        Method parse = cls.getDeclaredMethod("parsePair", String.class);
        Method decide = cls.getDeclaredMethod("pairDecision", int.class, int.class, boolean.class, boolean.class);
        Method legacy = cls.getDeclaredMethod("useUnpairedRules", boolean.class, boolean.class, boolean.class);
        parse.setAccessible(true); decide.setAccessible(true); legacy.setAccessible(true);
        String pkg = "com.jingdong.app.mall";
        check(pkg.equals(parse.invoke(null, "#PAIRv1|" + pkg + "|开屏广告|跳过")));
        for (String s : new String[] {
                "#PAIRv2|" + pkg + "|开屏广告|跳过",
                "#PAIRv1|" + pkg + "|开屏广告|取消",
                "#PAIRv1|" + pkg + "|开屏广告|拒绝",
                "#PAIRv1|" + pkg + "|ad_id|跳过",
                "#PAIRv1|" + pkg + "|开屏广告|跳过|extra",
                "#PAIRv1|invalid|开屏广告|跳过",
                pkg + "|跳过" }) check(parse.invoke(null, s) == null);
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
