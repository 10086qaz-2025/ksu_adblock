package io.ksuadblock.skip;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;

public final class RulesReloaderTest {
    static final class Source implements RulesReloader.Source<String> {
        String stamp = "inode1:mtime1", text = "old";
        String failure = "";
        int opens, stats;
        public String stat() throws Exception {
            stats++;
            if (failure.equals("stat")) throw new IOException("injected stat");
            return stamp;
        }
        public RulesReloader.Opened<String> open() throws Exception {
            opens++;
            if (failure.equals("open")) throw new IOException("injected open");
            final String openedStamp = stamp, contents = text;
            final byte[] bytes = contents.getBytes(StandardCharsets.UTF_8);
            InputStream raw = new InputStream() {
                int calls;
                int pos;
                public int read() throws IOException {
                    if (failure.equals("read") && calls++ > 0) throw new IOException("injected read");
                    if (failure.equals("short") && pos >= 2) return -1;
                    return pos < bytes.length ? bytes[pos++] & 255 : -1;
                }
            };
            final RulesReloader.CountingInputStream counted = new RulesReloader.CountingInputStream(raw);
            final BufferedReader reader = new BufferedReader(new InputStreamReader(counted, StandardCharsets.UTF_8));
            return new RulesReloader.Opened<String>() {
                int fstats;
                public String stat() {
                    fstats++;
                    return failure.equals("changed") || (failure.equals("during") && fstats == 2)
                            ? "changed" : openedStamp;
                }
                public BufferedReader reader() { return reader; }
                public void verifyComplete() throws Exception { counted.verifyComplete(bytes.length); }
                public void close() throws Exception {
                    reader.close();
                    if (failure.equals("close")) throw new IOException("injected close");
                    if (failure.equals("after")) stamp = "replaced-after-close";
                }
            };
        }
    }
    static void eq(Object a, Object b) { if (!a.equals(b)) throw new AssertionError(a + " != " + b); }
    public static void main(String[] args) throws Exception {
        Source s = new Source();
        RulesReloader<String,String> r = new RulesReloader<>(s, reader -> {
            StringBuilder b = new StringBuilder(); int c;
            while ((c = reader.read()) != -1) b.append((char)c);
            return b.toString();
        }, String::equals, () -> "", 1000);
        r.check(0); eq(r.snapshot(), "old");
        s.stamp = "inode2:mtime1"; s.text = "new"; // same mtime, different identity
        r.check(999); eq(r.snapshot(), "old"); eq(s.opens, 1);
        long t = 1000;
        for (String failure : new String[]{"stat", "open", "read", "close", "changed", "during", "after", "short"}) {
            s.failure = failure;
            try { r.check(t); throw new AssertionError("expected " + failure); }
            catch (IOException expected) { }
            eq(r.snapshot(), "old");
            int opens = s.opens; r.check(t + 999); eq(s.opens, opens); t += 1000;
            s.stamp = "inode2:mtime1";
        }
        s.failure = ""; r.check(t); eq(r.snapshot(), "new"); t += 1000;
        // A monotonic-clock reset must not block checks until the old time catches up.
        s.stamp = "clock-reset"; s.text = "reset"; r.check(1); eq(r.snapshot(), "reset");
        s.stamp = "inode3:mtime1"; s.text = ""; r.check(t); eq(r.snapshot(), ""); t += 1000;
        s.stamp = "inode4:mtime1"; s.text = "restored"; r.check(t); eq(r.snapshot(), "restored"); t += 1000;
        s.stamp = null; r.check(t); eq(r.snapshot(), "restored");
        r.check(t + 999); eq(r.snapshot(), "restored");
        r.check(t + 1000); eq(r.snapshot(), "");
        System.out.println("RulesReloader fault, retry, identity, empty, deletion and throttle cases passed");
    }
}
