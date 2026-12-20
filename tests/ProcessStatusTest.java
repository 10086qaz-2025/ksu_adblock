package io.ksuadblock.skip;

public final class ProcessStatusTest {
    private static void ok(boolean condition) { if (!condition) throw new AssertionError(); }
    public static void main(String[] args) throws Exception {
        Object a = new Object(), b = new Object();
        final int[] calls = {0};
        Runnable observer = () -> calls[0]++;
        ok(!ProcessStatus.connected() && ProcessStatus.load() == ProcessStatus.Load.UNKNOWN);
        ProcessStatus.listen(observer);
        ProcessStatus.connected(a);
        ok(ProcessStatus.connected() && calls[0] == 1);
        ProcessStatus.result(a, ProcessStatus.Load.SUCCESS);
        ok(ProcessStatus.load() == ProcessStatus.Load.SUCCESS);
        ProcessStatus.result(a, ProcessStatus.Load.FAILURE);
        ok(ProcessStatus.load() == ProcessStatus.Load.FAILURE);
        ok(StatusText.load(ProcessStatus.load()).contains("保留"));
        ProcessStatus.verifiedUnchanged(a);
        ok(ProcessStatus.load() == ProcessStatus.Load.FAILURE_VERIFIED);
        ok(StatusText.load(ProcessStatus.load()).contains("失败"));
        ProcessStatus.result(a, ProcessStatus.Load.MISSING_PENDING);
        ProcessStatus.verifiedUnchanged(a);
        ok(ProcessStatus.load() == ProcessStatus.Load.MISSING_VERIFIED);
        ProcessStatus.connected(b);
        ProcessStatus.disconnected(a);
        ProcessStatus.result(a, ProcessStatus.Load.SUCCESS);
        ok(ProcessStatus.connected() && ProcessStatus.load() == ProcessStatus.Load.UNKNOWN);
        ProcessStatus.unlisten(observer);
        int before = calls[0];
        ProcessStatus.disconnected(b);
        ok(!ProcessStatus.connected() && ProcessStatus.load() == ProcessStatus.Load.UNKNOWN);
        ok(calls[0] == before);
        ok(StatusText.connection(false).contains("未知"));
        ok(StatusText.load(ProcessStatus.Load.SUCCESS).contains("不保证"));
        ProcessStatus.connected(a);
        ok(ProcessStatus.load() == ProcessStatus.Load.UNKNOWN);
        ProcessStatus.verifiedUnchanged(a);
        ok(ProcessStatus.load() == ProcessStatus.Load.VERIFIED_PREVIOUS);
        ok(StatusText.load(ProcessStatus.load()).contains("本次未重新读取"));
        ProcessStatus.disconnected(a);
        final boolean[] missing = {false}, fail = {false};
        RulesReloader.Source<String> source = new RulesReloader.Source<String>() {
            public String stat() throws Exception {
                if (fail[0]) throw new java.io.IOException();
                return missing[0] ? null : "stamp";
            }
            public RulesReloader.Opened<String> open() {
                return new RulesReloader.Opened<String>() {
                    public String stat() { return "stamp"; }
                    public java.io.BufferedReader reader() {
                        return new java.io.BufferedReader(new java.io.StringReader("rules"));
                    }
                    public void verifyComplete() {}
                    public void close() {}
                };
            }
        };
        RulesReloader<String, String> r = new RulesReloader<>(source,
                reader -> reader.readLine(), String::equals, () -> "empty", 10);
        ProcessStatus.connected(a);
        ok(r.check(0) == RulesReloader.Result.LOADED && r.snapshot().equals("rules"));
        ProcessStatus.result(a, ProcessStatus.Load.SUCCESS);
        ProcessStatus.disconnected(a);
        ProcessStatus.connected(a);
        ok(r.check(1) == RulesReloader.Result.THROTTLED);
        ok(ProcessStatus.load() == ProcessStatus.Load.UNKNOWN);
        ok(r.check(10) == RulesReloader.Result.UNCHANGED);
        ProcessStatus.verifiedUnchanged(a);
        ok(ProcessStatus.load() == ProcessStatus.Load.VERIFIED_PREVIOUS);
        fail[0] = true;
        try { r.check(20); throw new AssertionError(); } catch (java.io.IOException expected) {}
        ok(r.snapshot().equals("rules"));
        fail[0] = false;
        ok(r.check(30) == RulesReloader.Result.UNCHANGED);
        missing[0] = true;
        ok(r.check(40) == RulesReloader.Result.MISSING_PENDING && r.snapshot().equals("rules"));
        missing[0] = false;
        ok(r.check(50) == RulesReloader.Result.UNCHANGED);
        missing[0] = true;
        ok(r.check(60) == RulesReloader.Result.MISSING_PENDING);
        ok(r.check(70) == RulesReloader.Result.MISSING_CLEARED && r.snapshot().equals("empty"));
        System.out.println("Process status lifecycle and observations passed");
    }
}
