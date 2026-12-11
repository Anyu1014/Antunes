package com.antunes.app;

import java.util.ArrayDeque;
import java.util.Deque;
import java.util.LinkedHashSet;
import java.util.function.ToLongFunction;

/** A station supplies batches; only the one selected item is handed to the player. */
final class RadioBuffer<T> {
    private final ToLongFunction<T> id;
    private final Deque<T> pending = new ArrayDeque<>();
    private final LinkedHashSet<Long> recent = new LinkedHashSet<>();
    private final LinkedHashSet<Long> rejected = new LinkedHashSet<>();
    private long current;

    RadioBuffer(ToLongFunction<T> id) { this.id = id; }

    boolean accepts(T item, boolean allowRepeat) {
        long key = id.applyAsLong(item);
        if (key <= 0 || key == current || rejected.contains(key) || (!allowRepeat && recent.contains(key))) return false;
        for (T queued : pending) if (id.applyAsLong(queued) == key) return false;
        return true;
    }

    void offer(T item, boolean allowRepeat) {
        if (pending.size() < 30 && accepts(item, allowRepeat)) pending.addLast(item);
    }

    T next() {
        T item = pending.pollFirst();
        if (item != null) {
            current = id.applyAsLong(item);
            remember(recent, current, 64);
        }
        return item;
    }

    void rejectCurrent() { if (current > 0) remember(rejected, current, 256); }

    private static void remember(LinkedHashSet<Long> values, long key, int limit) {
        values.remove(key);
        values.add(key);
        if (values.size() > limit) values.remove(values.iterator().next());
    }
}
