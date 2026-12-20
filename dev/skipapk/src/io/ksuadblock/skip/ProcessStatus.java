package io.ksuadblock.skip;

/** Ephemeral observations only. Lifecycle and listeners run on the Android main thread. */
final class ProcessStatus {
    enum Load { UNKNOWN, VERIFIED_PREVIOUS, SUCCESS, FAILURE, FAILURE_VERIFIED, MISSING_PENDING, MISSING_VERIFIED, MISSING_CLEARED }
    private static Object owner;
    private static Load load = Load.UNKNOWN;
    private static Runnable listener;

    static void connected(Object service) {
        owner = service;
        load = Load.UNKNOWN;
        changed();
    }
    static void disconnected(Object service) {
        if (owner != service) return;
        owner = null;
        load = Load.UNKNOWN;
        changed();
    }
    static void result(Object service, Load result) {
        if (owner != service) return;
        load = result;
        changed();
    }
    static void verifiedUnchanged(Object service) {
        if (owner != service) return;
        if (load == Load.UNKNOWN) result(service, Load.VERIFIED_PREVIOUS);
        else if (load == Load.FAILURE) result(service, Load.FAILURE_VERIFIED);
        else if (load == Load.MISSING_PENDING) result(service, Load.MISSING_VERIFIED);
    }
    static boolean connected() { return owner != null; }
    static Load load() { return load; }
    static void listen(Runnable callback) { listener = callback; }
    static void unlisten(Runnable callback) { if (listener == callback) listener = null; }
    private static void changed() {
        if (listener != null) {
            try { listener.run(); } catch (RuntimeException ignored) { /* UI must not disrupt service. */ }
        }
    }
}
