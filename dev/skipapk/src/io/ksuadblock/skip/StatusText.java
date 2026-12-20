package io.ksuadblock.skip;

/** Only report what was actually observed; absent and inaccessible are indistinguishable. */
final class StatusText {
    private StatusText() {}

    static String connection(boolean connected) {
        return connected ? "本进程收到服务连接回调（不保证持续工作）" : "未知（本进程未观察到有效连接）";
    }

    static String load(ProcessStatus.Load load) {
        if (load == null) return "未知";
        switch (load) {
            case VERIFIED_PREVIOUS: return "与之前加载版本的元数据一致；本次未重新读取（不保证持续工作）";
            case SUCCESS: return "最近一次加载成功（不保证持续工作或规则仍为最新）";
            case FAILURE: return "最近一次加载检查失败，保留之前的规则快照（可能为空）";
            case FAILURE_VERIFIED: return "上次加载检查失败；之后文件元信息与已加载版本一致，未重新加载（不保证持续工作）";
            case MISSING_PENDING: return "暂未找到规则文件，保留之前的规则快照（可能为空）";
            case MISSING_VERIFIED: return "此前未找到文件；之后文件元信息与已加载版本一致，未重新加载（不保证持续工作）";
            case MISSING_CLEARED: return "规则文件持续缺失，已清空规则快照";
            default: return "未知（本次连接尚未观察到加载结果）";
        }
    }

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
