package io.ksuadblock.skip;

/** Only report what was actually observed; absent and inaccessible are indistinguishable. */
final class StatusText {
    private StatusText() {}

    static String service(Boolean enabled) {
        if (enabled == null) return "未知（无法读取设置；连接状态未知）";
        return enabled ? "已启用（不代表服务已连接）" : "未启用（连接状态未知）";
    }

    static String rules(Boolean present) {
        return Boolean.TRUE.equals(present) ? "存在（不代表已加载或生效）" : "未知（未发现或无法访问）";
    }

    static String off(Boolean present) {
        return Boolean.TRUE.equals(present) ? "存在（不代表服务已响应）" : "未知（未发现或无法访问；不代表模块正常）";
    }
}
