package io.ksuadblock.skip;

import java.io.BufferedReader;

/** Transactional reload coordinator; the service supplies Android file operations. */
final class RulesReloader<S, T> {
    enum Result { THROTTLED, UNCHANGED, LOADED, MISSING_PENDING, MISSING_CLEARED }
    interface Source<S> {
        // null means confirmed ENOENT; all other failures must throw.
        S stat() throws Exception;
        Opened<S> open() throws Exception;
    }
    interface Opened<S> extends AutoCloseable {
        S stat() throws Exception;
        BufferedReader reader();
        void verifyComplete() throws Exception;
        void close() throws Exception;
    }
    interface Parser<T> { T parse(BufferedReader reader) throws Exception; }
    interface Same<S> { boolean same(S a, S b); }
    interface Empty<T> { T create(); }

    private final Source<S> source;
    private final Parser<T> parser;
    private final Same<S> same;
    private final Empty<T> empty;
    private final long interval;
    private S stamp;
    private T snapshot;
    private long checked = -1, missingSince = -1;
    private boolean missing;

    RulesReloader(Source<S> source, Parser<T> parser, Same<S> same, Empty<T> empty, long interval) {
        this.source = source; this.parser = parser; this.same = same;
        this.empty = empty; this.interval = interval; this.snapshot = empty.create();
    }
    T snapshot() { return snapshot; }

    Result check(long now) throws Exception {
        if (checked >= 0 && now >= checked && now - checked < interval) return Result.THROTTLED;
        checked = now;
        try {
            S before = source.stat();
            if (before == null) {
                if (missingSince < 0 || now < missingSince) missingSince = now;
                if (now - missingSince >= interval) {
                    snapshot = empty.create(); stamp = null; missing = true;
                    return Result.MISSING_CLEARED;
                }
                return Result.MISSING_PENDING;
            }
            missingSince = -1;
            if (!missing && stamp != null && same.same(before, stamp)) return Result.UNCHANGED;
            T next;
            try (Opened<S> in = source.open()) {
                if (!same.same(before, in.stat())) throw new java.io.IOException("file changed on open");
                next = parser.parse(in.reader());
                in.verifyComplete();
                if (!same.same(before, in.stat())) throw new java.io.IOException("file changed during read");
            }
            S after = source.stat();
            if (after == null || !same.same(before, after)) throw new java.io.IOException("file replaced after read");
            snapshot = next; stamp = before; missing = false;
            return Result.LOADED;
        } catch (Exception e) {
            missingSince = -1;
            throw e;
        }
    }

    static final class CountingInputStream extends java.io.FilterInputStream {
        private long count;
        CountingInputStream(java.io.InputStream in) { super(in); }
        public int read() throws java.io.IOException {
            int b = in.read(); if (b != -1) count++; return b;
        }
        public int read(byte[] b, int off, int len) throws java.io.IOException {
            int n = in.read(b, off, len); if (n > 0) count += n; return n;
        }
        void verifyComplete(long expected) throws java.io.IOException {
            if (count != expected) throw new java.io.IOException("incomplete rules read");
        }
    }
}
