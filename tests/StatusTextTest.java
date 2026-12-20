package io.ksuadblock.skip;

public class StatusTextTest {
    private static void check(boolean value) {
        if (!value) throw new AssertionError();
    }
    public static void main(String[] args) {
        check(StatusText.rules(true).contains("不代表已加载或生效"));
        check(StatusText.rules(false).contains("未知"));
        check(StatusText.rules(null).contains("未知"));
        check(StatusText.off(true).contains("不代表服务已响应"));
        check(StatusText.off(false).contains("不代表模块正常"));
        check(StatusText.off(null).contains("未知"));
        check(StatusText.service(true).contains("不代表服务已连接"));
        check(StatusText.service(false).contains("连接状态未知"));
        check(StatusText.service(null).contains("未知"));
        System.out.println("StatusTextTest passed");
    }
}
