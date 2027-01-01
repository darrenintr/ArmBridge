/* Find the next function after an exact __TEXT offset in LC_FUNCTION_STARTS.
 * Keep a sparse index as the caller decodes a large, immutable table. The
 * first lookup still stops at the requested function's successor. */
enum { START_ANCHORS = 128 };
typedef struct {
    /* High word: a decoded start. Low word: byte position of the next delta.
     * Every writer reaches the same pair for the same entry. A reader that
     * races a fill can always resume earlier in the stream. */
    uint64_t anchor[START_ANCHORS];
} start_index;

static uint64_t function_successor(const uint8_t *data, uint32_t bytes, uint64_t target,
                                   uint64_t limit, start_index *index)
{
    const uint8_t *p = data, *end = data + bytes;
    uint64_t at = 0;
    unsigned next = 0;
    if (index) {
        unsigned hi = START_ANCHORS;
        while (next < hi) {
            unsigned mid = (next + hi) / 2;
            uint64_t pair = __atomic_load_n(&index->anchor[mid], __ATOMIC_RELAXED);
            if (!pair || (pair >> 32) > target) hi = mid;
            else {
                at = pair >> 32;
                p = data + (uint32_t)pair;
                next = mid + 1;
            }
        }
    }
    /* There are at most BYTES starts. Sample every STRIDE complete entries
     * so a resumed decoder never lands in the middle of a ULEB. */
    unsigned stride = bytes / START_ANCHORS + 1, left = stride;
    while (p < end) {
        uint64_t delta = 0;
        unsigned shift = 0;
        uint8_t b;
        do {
            if (p == end || shift > 56) return 0;
            b = *p++;
            delta |= (uint64_t)(b & 0x7f) << shift;
            shift += 7;
        } while (b & 0x80);
        if (!delta || delta > limit - at) return 0;
        uint64_t prev = at;
        at += delta;
        if (!--left) {
            if (index && at <= UINT32_MAX && next < START_ANCHORS)
                __atomic_store_n(&index->anchor[next++], (at << 32) | (uint32_t)(p - data), __ATOMIC_RELAXED);
            left = stride;
        }
        if (at > target) return prev && prev == target ? at : 0;
    }
    return 0;
}
