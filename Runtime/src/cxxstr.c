/*
 * hao — std::string parameters of native C++ functions outside libc++
 * (plan kind 'Z', hao/bridge.h; the table is src/cxxstr_gen.inc, whose generator
 * is not part of this repository).
 *
 * Apple arm64 libc++ uses the alternate string layout, x86_64 libc++ the
 * standard one (libc++ <string>, _LIBCPP_ABI_ALTERNATE_STRING_LAYOUT):
 *
 *   arm64   long  {data, size, cap | 1 << 63}     cap: the allocation's size
 *           short {chars[23]}, byte 23 = size (bit 7 clear)
 *   x86_64  long  {cap | 1, size, data}           cap: the allocation's size (even)
 *           short byte 0 = size << 1, chars from byte 1
 *
 * Guest code builds its strings inline (libc++'s inline members), so no
 * libc++ function sees them before a native library that is not libc++
 * does (LocationSupport, ProtocolBuffer, caulk: they carry ObjC and stay
 * native). For each std::string parameter the
 * plan names (by const reference, by value: a non-trivial class, passed by
 * address on both ABIs; by reference: written back) the call gets a native
 * string built by native libc++'s own exported members (__init, ~basic_string)
 * in place of the guest's, and destroys it afterwards. A string the callee
 * may write is copied back into the guest's string with libc++'s assign
 * semantics (its own buffer when it fits, else a new one from operator new,
 * which is native libc++abi's and the heap guest libc++ allocates from).
 * Native code that throws destroys the native strings on the way out
 * (cleanup; this file is built with -fexceptions); the guest string is then
 * left as it was.
 */
#include "hao/runtime.h"
#include "hao/gen_stamp.h"
#include "hao/bridge.h"
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <pthread.h>
#include <string.h>

typedef struct { const char *name, *enc, *why; } cxxstr_ent;
static const cxxstr_ent cxxstr_tab[] = {
#include "cxxstr_gen.inc"
};

void hao_cxxstr_names(hao_name_fn cb, void *ctx)
{
    for (size_t k = 0; k < sizeof cxxstr_tab / sizeof *cxxstr_tab; k++) cb(cxxstr_tab[k].name, ctx);
}

int hao_cxxstr_lookup(const char *name, const char **enc, const char **why)
{
    size_t lo = 0, hi = sizeof cxxstr_tab / sizeof *cxxstr_tab;
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        int r = strcmp(name, cxxstr_tab[mid].name);
        if (!r) {
            if (cxxstr_tab[mid].enc && hao_cxxstr_enc_ok(cxxstr_tab[mid].enc)) { *enc = cxxstr_tab[mid].enc; return 1; }
            *why = cxxstr_tab[mid].why;
            return -1;
        }
        if (r < 0) hi = mid; else lo = mid + 1;
    }
    return 0;
}

typedef char *(*demangle_fn)(const char *, char *, size_t *, int *);

static demangle_fn cxx_demangler(void)
{
    static demangle_fn dem;
    if (!dem) dem = (demangle_fn)dlsym(RTLD_DEFAULT, "__cxa_demangle");
    return dem;
}

/* The demangled signature names one of libc++'s string, function or string-stream templates. This
 * reads native libc++abi's spelling of the name (the qualification std::__1 can be a substitution in
 * the mangled form, which is not resolved here); hao_cxx_demangle_selfcheck pins that spelling. */
static bool divergent_text(const char *d)
{
    return strstr(d, "std::__1::basic_string<") || strstr(d, "std::__1::function<") || strstr(d, "stringstream<") ||
           strstr(d, "std::__1::basic_stringbuf<");
}

/* Fixed names and whether divergent_text holds for the demangler's spelling of each. */
static const struct { const char *sym; bool divergent; } spellings[] = {
    {"__ZN3hao1fERKNSt3__112basic_stringIcNS0_11char_traitsIcEENS0_9allocatorIcEEEE", true},
    {"__ZN3hao1fENSt3__18functionIFvvEEE", true},
    {"__ZN3hao1fERNSt3__118basic_stringstreamIcNS0_11char_traitsIcEENS0_9allocatorIcEEEE", true},
    {"__ZN3hao1fERNSt3__115basic_stringbufIcNS0_11char_traitsIcEENS0_9allocatorIcEEEE", true},
    {"__ZN3hao1fEPKc", false},
};

int hao_cxx_demangle_selfcheck(char *why, size_t n)
{
    demangle_fn dem = cxx_demangler();
    if (!dem) return -1;
    int bad = 0;
    why[0] = 0;
    for (size_t k = 0; k < sizeof spellings / sizeof *spellings; k++) {
        int st = 0;
        char *d = dem(spellings[k].sym + 1, NULL, NULL, &st);
        if (!d || st || divergent_text(d) != spellings[k].divergent)
            if (!bad++) snprintf(why, n, "__cxa_demangle(%s) = \"%s\": std::string parameters %s", spellings[k].sym + 1,
                                 d && !st ? d : "(fails)", spellings[k].divergent ? "not recognised" : "recognised wrongly");
        free(d);
    }
    return bad;
}

const char *hao_cxxstr_divergent(const char *name, const char *lib)
{
    if (strncmp(name, "__Z", 3)) return NULL;
    const char *enc = NULL, *why = NULL;
    int t = hao_cxxstr_lookup(name, &enc, &why);
    if (t > 0) return NULL;
    if (t < 0) return why;
    /* libc++ (guest normally; native only with HAO_NATIVE_LIBCXX, where its own interface is the
     * point) and libc++abi (no std::string in its interface) are not this class */
    const char *b = lib ? strrchr(lib, '/') : NULL;
    b = b ? b + 1 : lib;
    if (b && (!strncmp(b, "libc++.", 7) || !strncmp(b, "libc++abi", 9))) return NULL;
    /* cheap filter on the mangled name before demangling: every spelling names the template */
    if (!strstr(name, "12basic_stringI") && !strstr(name, "8functionI") && !strstr(name, "stringstreamI") &&
        !strstr(name, "15basic_stringbufI"))
        return NULL;
    demangle_fn dem = cxx_demangler();
    if (!dem) return NULL;
    int st = 0;
    char *d = dem(name + 1, NULL, NULL, &st);
    if (!d || st) { free(d); return NULL; }
    const char *r = NULL;
    if (divergent_text(d))
        r = "a std::string, std::function or string stream (layout differs between arm64 and x86_64) in a native C++ "
            "signature cxxstr_gen.inc does not type";
    free(d);
    return r;
}

/* ---------------------------------------------------------------- strings */

#define SSO 22                       /* chars a short string holds, both layouts */
#define ARM_LONG (1ull << 63)

typedef struct { uint64_t w[3]; } nstr;    /* an x86_64 libc++ std::string */

typedef void (*init_fn)(nstr *, const char *, size_t);
typedef void (*dtor_fn)(nstr *);
typedef void *(*new_fn)(size_t);
typedef void (*del_fn)(void *);
static init_fn n_init;
static dtor_fn n_dtor;
static new_fn n_new;
static del_fn n_del;

static void resolve(void)
{
    if (__atomic_load_n(&n_del, __ATOMIC_ACQUIRE)) return;
    n_init = (init_fn)dlsym(RTLD_DEFAULT, "_ZNSt3__112basic_stringIcNS_11char_traitsIcEENS_9allocatorIcEEE6__initEPKcm");
    n_dtor = (dtor_fn)dlsym(RTLD_DEFAULT, "_ZNSt3__112basic_stringIcNS_11char_traitsIcEENS_9allocatorIcEEED1Ev");
    n_new = (new_fn)dlsym(RTLD_DEFAULT, "_Znwm");
    del_fn d = (del_fn)dlsym(RTLD_DEFAULT, "_ZdlPv");
    if (!n_init || !n_dtor || !n_new || !d) {
        HAO_LOG(0, "cxxstr: native libc++ string members not found; cannot convert std::string arguments\n");
        abort();
    }
    __atomic_store_n(&n_del, d, __ATOMIC_RELEASE);
}

/* the guest string's characters and size (arm64 alternate layout) */
static const char *g_view(const uint64_t *g, size_t *n)
{
    if (g[2] & ARM_LONG) { *n = (size_t)g[1]; return (const char *)(uintptr_t)g[0]; }
    *n = ((const uint8_t *)g)[23] & 0x7f;
    return (const char *)g;
}

/* the native string's characters and size (x86_64 standard layout) */
static const char *n_view(const nstr *s, size_t *n)
{
    if (s->w[0] & 1) { *n = (size_t)s->w[1]; return (const char *)(uintptr_t)s->w[2]; }
    *n = ((const uint8_t *)s)[0] >> 1;
    return (const char *)s + 1;
}

/* guest string = (p, n), as basic_string::assign(const char *, size_t) does it */
static void g_assign(uint64_t *g, const char *p, size_t n)
{
    size_t cur;
    const char *old = g_view(g, &cur);
    if (cur == n && !memcmp(old, p, n)) return;
    bool lng = g[2] & ARM_LONG;
    size_t cap = lng ? (size_t)(g[2] & ~ARM_LONG) - 1 : SSO;
    if (n <= cap) {
        char *d = lng ? (char *)(uintptr_t)g[0] : (char *)g;
        memmove(d, p, n);
        d[n] = 0;
        if (lng) g[1] = n;
        else ((uint8_t *)g)[23] = (uint8_t)n;
        return;
    }
    size_t alloc = (n + 1 + 7) & ~(size_t)7;     /* libc++'s __recommend: n + 1 rounded to 8 */
    char *d = n_new(alloc);
    memcpy(d, p, n);
    d[n] = 0;
    if (lng) n_del((void *)(uintptr_t)g[0]);
    g[0] = (uint64_t)(uintptr_t)d;
    g[1] = n;
    g[2] = alloc | ARM_LONG;
}

typedef struct { nstr s[6]; uint8_t live[6]; } cxxstr_frame;

static void frame_cleanup(cxxstr_frame *f)
{
    for (int k = 0; k < 6; k++)
        if (f->live[k]) { f->live[k] = 0; n_dtor(&f->s[k]); }
}

void hao_cxxstr_call(hao_cpu *c, uint64_t pc, const char *enc)
{
    resolve();
    __attribute__((cleanup(frame_cleanup))) cxxstr_frame f;
    memset(f.live, 0, sizeof f.live);
    uint64_t g[6] = {0};
    const char *roles = enc + 1;
    int nr = (int)strlen(roles);
    for (int k = 0; k < nr && k < 6; k++) {
        if (roles[k] == '-') continue;
        g[k] = c->x[k];
        size_t n;
        const char *p = g_view((const uint64_t *)(uintptr_t)g[k], &n);
        n_init(&f.s[k], p, n);
        f.live[k] = 1;
        c->x[k] = (uint64_t)(uintptr_t)&f.s[k];
    }
    uint64_t self = c->x[0];
    hao_native_invoke(pc, c, 16);
    if (enc[0] == 'P') c->x[0] = self;
    for (int k = 0; k < nr && k < 6; k++) {
        if (roles[k] != 'w') continue;
        size_t n;
        const char *p = n_view(&f.s[k], &n);
        g_assign((uint64_t *)(uintptr_t)g[k], p, n);
    }
}

/*
 * When the ARM shared cache is absent, guest libc++ inline code still
 * uses the ARM string representation, while out-of-line methods are Intel.
 * Lend long allocations to the real host method for the duration of the
 * call. Short objects need their chars moved by one byte. Never expose a
 * temporary host pointer as a returned reference or iterator.
 */
enum string_op { MUTATE, DESTROY, FIND_CHAR, ASSIGN_STRING, CONSTRUCT, SUBSTRING,
                 INDIRECT, CONCAT, INSERT_ITER, READ_ARGUMENT, STREAM_STR };
#define STR "St3__112basic_stringIcNS_11char_traitsIcEENS_9allocatorIcEEE"
#define MEMBER(s) "__ZN" STR s
#define METHOD(s) {MEMBER(s), MUTATE}
static const struct { const char *name; enum string_op op; } members[] = {
    METHOD("6appendEPKcm"), METHOD("6appendEPKc"), METHOD("6appendEmc"),
    METHOD("6insertEmPKc"), METHOD("7replaceEmmPKc"),
    METHOD("6insertEmPKcm"), METHOD("6insertEmmc"), METHOD("6assignEPKcm"),
    METHOD("6assignEPKc"), METHOD("6assignEmc"), METHOD("5eraseEmm"),
    METHOD("7replaceEmmPKcm"), METHOD("7replaceEmmmc"), METHOD("7reserveEm"),
    METHOD("9push_backEc"), METHOD("6resizeEm"), METHOD("6resizeEmc"),
    METHOD("13shrink_to_fitEv"),
    {"__ZNK" STR "4copyEPcmm", FIND_CHAR},
    {"__ZNKSt3__115basic_stringbufIcNS_11char_traitsIcEENS_9allocatorIcEEE3strEv", STREAM_STR},
    {MEMBER("6insertENS_11__wrap_iterIPKcEEc"), INSERT_ITER},
    {MEMBER("D1Ev"), DESTROY}, {MEMBER("D2Ev"), DESTROY},
    {MEMBER("aSERKS5_"), ASSIGN_STRING},
    {MEMBER("C1ERKS5_mmRKS4_"), SUBSTRING}, {MEMBER("C2ERKS5_mmRKS4_"), SUBSTRING},
    {MEMBER("C1ERKS5_"), SUBSTRING}, {MEMBER("C2ERKS5_"), SUBSTRING},
    {MEMBER("6__initEPKcm"), CONSTRUCT}, {MEMBER("6__initEPKcmm"), CONSTRUCT},
    {MEMBER("6__initEmc"), CONSTRUCT}, {"__ZNK" STR "4findEcm", FIND_CHAR},
    {"__ZNSt3__19to_stringEi", INDIRECT}, {"__ZNSt3__19to_stringEj", INDIRECT},
    {"__ZNSt3__19to_stringEl", INDIRECT}, {"__ZNSt3__19to_stringEm", INDIRECT},
    {"__ZNSt3__19to_stringEx", INDIRECT}, {"__ZNSt3__19to_stringEy", INDIRECT},
    {"__ZNSt3__1plIcNS_11char_traitsIcEENS_9allocatorIcEEEENS_12basic_stringIT_T0_T1_EEPKS6_RKS9_", CONCAT},
    {"__ZNSt3__113random_deviceC1ERKNS_12basic_stringIcNS_11char_traitsIcEENS_9allocatorIcEEEE", READ_ARGUMENT},
    {"__ZNSt13runtime_errorC2ERKNSt3__112basic_stringIcNS0_11char_traitsIcEENS0_9allocatorIcEEEE", READ_ARGUMENT}
};
#undef STR
#undef MEMBER
#undef METHOD

static void borrow_arm(nstr *s, const uint64_t *g)
{
    if (g[2] & ARM_LONG) {
        s->w[0] = (g[2] & ~ARM_LONG) | 1;
        s->w[1] = g[1];
        s->w[2] = g[0];
    } else {
        size_t n = ((const uint8_t *)g)[23];
        if (n > SSO) { HAO_LOG(0, "invalid ARM short string length %zu\n", n); abort(); }
        ((uint8_t *)s)[0] = (uint8_t)(n << 1);
        memcpy((char *)s + 1, g, n + 1);
    }
}

static void return_arm(uint64_t *g, const nstr *s)
{
    if (s->w[0] & 1) {
        g[0] = s->w[2];
        g[1] = s->w[1];
        g[2] = (s->w[0] & ~1ull) | ARM_LONG;
    } else {
        size_t n = ((const uint8_t *)s)[0] >> 1;
        if (n > SSO) { HAO_LOG(0, "invalid Intel short string length %zu\n", n); abort(); }
        memcpy(g, (const char *)s + 1, n + 1);
        ((uint8_t *)g)[23] = (uint8_t)n;
    }
}

static uint64_t member_pc[sizeof members / sizeof *members];

static void stream_result(hao_cpu *c, uint64_t pc);

static void trap_string_member(hao_thread *t, uint64_t index)
{
    hao_cpu *c = &t->cpu;
    enum string_op op = members[index].op;
    uint64_t pc = __atomic_load_n(&member_pc[index], __ATOMIC_ACQUIRE);
    uint64_t self = c->x[0], arg = c->x[1];
    nstr dest = {0}, src = {0};
    if (op == STREAM_STR) { stream_result(c, pc); return; }
    if (op == ASSIGN_STRING && self == arg) return;
    if (op == ASSIGN_STRING || op == SUBSTRING || op == CONCAT || op == READ_ARGUMENT) {
        borrow_arm(&src, (const uint64_t *)(uintptr_t)arg);
        c->x[1] = (uintptr_t)&src;
    }
    if (op == READ_ARGUMENT) {
        hao_native_invoke(pc, c, 0);
        c->x[0] = self;
        return;
    }
    if (op == INDIRECT || op == CONCAT) {
        self = c->x[8];  /* ARM's indirect result is x86's first argument */
        c->x[2] = c->x[1];
        c->x[1] = c->x[0];
    } else if (op != CONSTRUCT && op != SUBSTRING) {
        borrow_arm(&dest, (const uint64_t *)(uintptr_t)self);
        if (op == INSERT_ITER && !(dest.w[0] & 1))
            c->x[1] = (uintptr_t)&dest + 1 + (arg - self);
    }
    c->x[0] = (uintptr_t)&dest;
    hao_native_invoke(pc, c, 0);
    if (op == FIND_CHAR) return;
    if (op != DESTROY) return_arm((uint64_t *)(uintptr_t)self, &dest);
    if (op == INSERT_ITER) {
        if (!(dest.w[0] & 1)) c->x[0] = self + (c->x[0] - (uintptr_t)&dest - 1);
    } else c->x[0] = self;
}

bool hao_cxxstr_member(const char *name, void *pc, uint64_t *addr)
{
    for (size_t i = 0; i < sizeof members / sizeof *members; i++) {
        if (strcmp(name, members[i].name)) continue;
        Dl_info di;
        if (!dladdr(pc, &di) || !di.dli_fname || strcmp(di.dli_fname, "/usr/lib/libc++.1.dylib")) return false;
        __atomic_store_n(&member_pc[i], (uintptr_t)pc, __ATOMIC_RELEASE);
        *addr = hao_trap_address(members[i].name, trap_string_member, i);
        return true;
    }
    return false;
}

/* The x86_64 basic_streambuf implementation is shared. Its virtual overflow
 * callback, however, uses the string embedded in an ARM-constructed buffer.
 * Bind a private copy of the data symbol; never patch the system vtable. */
typedef struct {
    uintptr_t *vtable, locale, pointers[6];
    uint64_t string[3];
    uintptr_t high;
    uint32_t mode;
} arm_streambuf;
_Static_assert(offsetof(arm_streambuf, string) == 64 && sizeof(arm_streambuf) == 104, "libc++ ABI");
static uintptr_t stringbuf_vtable[16];
static uintptr_t *native_vtable;
static pthread_mutex_t vtable_lock = PTHREAD_MUTEX_INITIALIZER;

static void slide_inline(arm_streambuf *s, uintptr_t from, uintptr_t to)
{
    for (int i = 0; i < 6; i++)
        if (s->pointers[i] - from <= SSO) s->pointers[i] = to + (s->pointers[i] - from);
    if (s->high - from <= SSO) s->high = to + (s->high - from);
}

static void buffer_to_host(arm_streambuf *s)
{
    nstr value = {0};
    borrow_arm(&value, s->string);
    uintptr_t p = (uintptr_t)s->string;
    if (!(value.w[0] & 1)) slide_inline(s, p, p + 1);
    memcpy(s->string, &value, sizeof value);
}

static void buffer_to_arm(arm_streambuf *s)
{
    nstr value;
    memcpy(&value, s->string, sizeof value);
    uintptr_t p = (uintptr_t)s->string;
    if (!(value.w[0] & 1)) slide_inline(s, p + 1, p);
    return_arm(s->string, &value);
}

static void stream_result(hao_cpu *c, uint64_t pc)
{
    /* str() returns a non-trivial value indirectly. Borrow a snapshot of
     * the stream's inline storage so a throwing allocation cannot leave
     * the original object in host layout. str() updates the high mark. */
    arm_streambuf *s = (arm_streambuf *)(uintptr_t)c->x[0];
    arm_streambuf temp = *s;
    if (!(s->string[2] & ARM_LONG))
        slide_inline(&temp, (uintptr_t)s->string, (uintptr_t)temp.string);
    buffer_to_host(&temp);
    nstr result;
    uint64_t *output = (uint64_t *)(uintptr_t)c->x[8];
    c->x[0] = (uintptr_t)&result;
    c->x[1] = (uintptr_t)&temp;
    hao_native_invoke(pc, c, 0);
    buffer_to_arm(&temp);
    if (!(s->string[2] & ARM_LONG))
        slide_inline(&temp, (uintptr_t)temp.string, (uintptr_t)s->string);
    s->high = temp.high;
    return_arm(output, &result);
    c->x[0] = (uintptr_t)output;
}

static int stringbuf_overflow(arm_streambuf *s, int c)
{
    buffer_to_host(s);
    int r = ((int (*)(arm_streambuf *, int))native_vtable[15])(s, c);
    buffer_to_arm(s);
    return r;
}
static void stringbuf_destroy(arm_streambuf *s)
{
    buffer_to_host(s);
    ((void (*)(arm_streambuf *))native_vtable[2])(s);
}
static void stringbuf_delete(arm_streambuf *s)
{
    buffer_to_host(s);
    ((void (*)(arm_streambuf *))native_vtable[3])(s);
}

bool hao_cxxstr_vtable(const char *name, void *p, uint64_t *addr)
{
    if (strcmp(name, "__ZTVNSt3__115basic_stringbufIcNS_11char_traitsIcEENS_9allocatorIcEEEE")) return false;
    Dl_info di;
    if (!dladdr(p, &di) || !di.dli_fname || strcmp(di.dli_fname, "/usr/lib/libc++.1.dylib")) return false;
    uintptr_t *table = p;
    const char *expected = "_ZNSt3__115basic_stringbufIcNS_11char_traitsIcEENS_9allocatorIcEEE8overflowEi";
    if (!dladdr((void *)table[15], &di) || !di.dli_sname || strcmp(di.dli_sname, expected)) return false;
    pthread_mutex_lock(&vtable_lock);
    if (!native_vtable) {
        native_vtable = table;
        memcpy(stringbuf_vtable, table, sizeof stringbuf_vtable);
        stringbuf_vtable[2] = (uintptr_t)stringbuf_destroy;
        stringbuf_vtable[3] = (uintptr_t)stringbuf_delete;
        stringbuf_vtable[15] = (uintptr_t)stringbuf_overflow;
    }
    pthread_mutex_unlock(&vtable_lock);
    *addr = (uintptr_t)stringbuf_vtable;
    return true;
}
