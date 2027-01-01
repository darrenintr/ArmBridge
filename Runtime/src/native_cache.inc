/* ------------------------------------------------ native-target cache
 *
 * A guest branch to an address outside guest code is classified by
 * run_loop (trap, guest code, a native entry of a guest function, a
 * shared-cache redirect) and then by native_step (its bridge plan, bound on
 * the first call of a bare address). For an ordinary native function the
 * answer depends on the address only: the native target (the address, or
 * where a shared-cache stub or island leads), the x1 a redirected
 * objc_msgSend stub sets, and the plan. Each thread checks a direct-mapped table
 * first, then a four-way set holding displaced targets.
 *
 * Validity. An entry carries the generation (hao_ncache_gen) its
 * classification started in and is used only while the generation is
 * unchanged. Everything that can change the answer bumps it once the change
 * is visible: image registration and release (macho.c: guest code ranges,
 * the shared cache's loaded images) and plan replacements. First binds
 * advance only hao_binding_gen because this cache never holds a missing
 * or unsettled plan. A classification that raced a generation bump
 * is stored under the older generation, which no later probe accepts. What
 * is remembered is only what the slow path would compute again: a trap, a
 * guest function's entry, an address the shared-cache redirect looked at
 * without a result, an address in hao's code cache or a Swift island, and a
 * plan whose lookup still has side effects (no plan yet, an ObjC probe plan
 * with probes left) are never stored; the shared-cache redirect table never
 * forgets an entry. The per-call checks after the plan (ObjC selector
 * recheck, interposer redirect, REFUSED, counting, Swift value and witness
 * hooks, argument scan) run on every call, as before.
 *
 * Concurrency. Only the owning thread reads or writes its table, so there is
 * no sharing; but a guest signal handler may run on top of a probe or a
 * store on the same thread and use the table itself. A store owns the
 * thread's table for its whole duration (ncache_owner: its segment depth,
 * set and cleared by single stores, so a handler sees either no owner or
 * the real one) and counts itself (ncache_wseq) when done: a handler that interrupts a store misses on every probe and skips
 * its own stores, so no entry is ever written by two stores at once; a
 * probe that a handler's completed store interrupted sees the count change
 * and misses. Either way the slow path runs instead. A handler that leaves
 * by a nonlocal jump (a guest siglongjmp, or a pc it moved) re-enters some
 * segment's hao_run and abandons every frame above it there: a store running
 * at that segment's depth or deeper never finishes, so the re-entry clears
 * its ownership; so does an exception that unwinds through it (unwind.c: the
 * NATIVE guard's landing, and leaving a segment). A jump or an exception
 * into a handler above the store leaves the suspended store's ownership
 * alone. Nothing here allocates or locks. The fork child invalidates every
 * table (fork_child): a plan published just before the fork may not have
 * bumped the generation yet. */


static inline uint64_t ncache_hash(uint64_t pc)
{
    return pc * 0x9E3779B97F4A7C15ull;   /* native entries can be byte aligned */
}

_Static_assert(HAO_NCACHE_SLOTS == 256 && HAO_NCACHE_SETS == 32, "native cache hash bits");
static inline unsigned ncache_set(uint64_t hash) { return (hash >> 51) & (HAO_NCACHE_SETS - 1); }

static inline bool ncache_read(hao_thread *t, const hao_native_entry *e, uint32_t seq, uint64_t pc,
                               uint64_t *target, uint64_t *x1, const hao_plan **plan)
{
    uint64_t gen = e->gen;
    *target = e->target;
    *x1 = e->x1;
    *plan = e->plan;
    __atomic_signal_fence(__ATOMIC_SEQ_CST);
    return __atomic_load_n(&t->ncache_wseq, __ATOMIC_RELAXED) == seq && !__atomic_load_n(&t->ncache_owner, __ATOMIC_RELAXED) &&
           __atomic_load_n(&e->pc, __ATOMIC_RELAXED) == pc && gen == __atomic_load_n(&hao_ncache_gen, __ATOMIC_ACQUIRE);
}

static inline bool ncache_get(hao_thread *t, uint64_t pc, uint64_t *target, uint64_t *x1, const hao_plan **plan)
{
    uint64_t hash = ncache_hash(pc);
    const hao_native_entry *e = &t->ncache[hash >> 56];
    uint32_t seq = __atomic_load_n(&t->ncache_wseq, __ATOMIC_RELAXED);
    __atomic_signal_fence(__ATOMIC_SEQ_CST);
    if (__atomic_load_n(&t->ncache_owner, __ATOMIC_RELAXED) || !pc) return false;
    if (__builtin_expect(e->pc == pc, 1)) {
        /* A signal can change this replacement hint. It has no bearing
         * on validity and is independent of the entry payload. */
        __atomic_store_n(&t->ncache_used[hash >> 56], 1, __ATOMIC_RELAXED);
        return ncache_read(t, e, seq, pc, target, x1, plan);
    }
    if (!e->pc) return false;
    const hao_native_entry *v = t->ncache_victim[ncache_set(hash)];
    for (int k = 0; k < 4; k++) {
        if (v[k].pc != pc) continue;
        if (!ncache_read(t, &v[k], seq, pc, target, x1, plan)) return false;
        if (__builtin_expect(hao_opt.stats, 0)) t->ncache_victim_hits++;
        return true;
    }
    return false;
}

/* A nonlocal jump can abandon either write. Clear its key first. */
static inline void ncache_write(hao_native_entry *e, uint64_t gen, uint64_t pc, uint64_t target,
                                uint64_t x1, const hao_plan *plan)
{
    __atomic_store_n(&e->pc, 0, __ATOMIC_RELAXED);
    __atomic_signal_fence(__ATOMIC_SEQ_CST);
    e->gen = gen;
    e->target = target;
    e->x1 = x1;
    e->plan = plan;
    __atomic_signal_fence(__ATOMIC_SEQ_CST);
    __atomic_store_n(&e->pc, pc, __ATOMIC_RELAXED);
}

static void ncache_put(hao_thread *t, uint64_t gen, uint64_t pc, uint64_t target, uint64_t x1, const hao_plan *plan)
{
    if (!pc || !hao_bridge_plan_settled(plan) || gen != __atomic_load_n(&hao_ncache_gen, __ATOMIC_ACQUIRE)) return;
    if (__atomic_load_n(&t->ncache_owner, __ATOMIC_RELAXED)) return;
    __atomic_store_n(&t->ncache_owner, t->depth > 0 ? t->depth : 1, __ATOMIC_RELAXED);
    __atomic_signal_fence(__ATOMIC_SEQ_CST);
    unsigned slot = ncache_hash(pc) >> 56;
    hao_native_entry *e = &t->ncache[slot];
    if (e->pc && e->pc != pc && e->gen == gen) {
        /* Protect a hot primary against one-off calls. Without another
         * hit it will yield to the next conflict. */
        if (__atomic_load_n(&t->ncache_used[slot], __ATOMIC_RELAXED)) {
            __atomic_store_n(&t->ncache_used[slot], 0, __ATOMIC_RELAXED);
        } else {
            hao_native_entry old = *e;
            ncache_write(e, gen, pc, target, x1, plan);
            pc = old.pc;
            target = old.target;
            x1 = old.x1;
            plan = old.plan;
        }
        unsigned set = ncache_set(ncache_hash(pc));
        hao_native_entry *v = t->ncache_victim[set];
        unsigned way = 0;
        while (way < 4 && v[way].pc != pc) way++;
        if (way == 4) way = t->ncache_next[set]++ & 3;
        e = &v[way];
    } else __atomic_store_n(&t->ncache_used[slot], 0, __ATOMIC_RELAXED);
    ncache_write(e, gen, pc, target, x1, plan);
    __atomic_signal_fence(__ATOMIC_SEQ_CST);
    __atomic_store_n(&t->ncache_wseq, t->ncache_wseq + 1, __ATOMIC_RELAXED);
    __atomic_signal_fence(__ATOMIC_SEQ_CST);
    __atomic_store_n(&t->ncache_owner, 0, __ATOMIC_RELAXED);
}
