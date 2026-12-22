// Read-only Zstandard decoder after RFC 8878. Codex packs older conversations this way and macOS has no reader for it.
#include "unzst.h"
#include <stdlib.h>
#include <string.h>

typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32; typedef uint64_t u64; typedef int64_t i64;
enum { BLOCK = 128 << 10, MAXWINDOW = 1 << 27, SLACK = 64 };
#define NEED(x) do { if (!(x)) return -1; } while (0)
#define TRY(x) do { if ((x) < 0) return -1; } while (0)

static inline u32 le16(const u8 *p) { return p[0] | p[1] << 8; }
static inline u32 le24(const u8 *p) { return le16(p) | (u32)p[2] << 16; }
static inline u32 le32(const u8 *p) { return le24(p) | (u32)p[3] << 24; }
static inline u64 le64(const u8 *p) { u64 v; memcpy(&v, p, 8); return v; } // Macs are little-endian.
static inline int top(u32 v) { return 31 - __builtin_clz(v); }

// Bits are read from the end of the data towards its start.
typedef struct { const u8 *start, *at; u64 bits; u32 used; } Back;

static int back_open(Back *b, const u8 *p, size_t n) {
    NEED(n > 0 && p[n - 1] != 0);
    b->start = p;
    u32 skip = 8 - top(p[n - 1]);
    if (n >= 8) { b->at = p + n - 8; b->bits = le64(b->at); b->used = skip; }
    else {
        b->at = p; b->bits = 0;
        for (size_t i = 0; i < n; i++) b->bits |= (u64)p[i] << (8 * i);
        b->used = skip + (u32)(8 - n) * 8;
    }
    return 0;
}
// Afterwards at least 57 bits are ready unless the start is near. Negative when more was used than there is.
static inline int back_fill(Back *b) {
    if (b->used > 64) return -1;
    size_t left = (size_t)(b->at - b->start), step = b->used >> 3;
    if (step > left) step = left;
    if (step) { b->at -= step; b->used -= (u32)step * 8; b->bits = le64(b->at); }
    return 0;
}
static inline u32 back_look(const Back *b, u32 n) { return (u32)(((b->bits << (b->used & 63)) >> 1) >> (63 - n)); }
static inline u32 back_take(Back *b, u32 n) { u32 v = back_look(b, n); b->used += n; return v; }
static inline int back_done(const Back *b) { return b->at == b->start && b->used == 64; }

typedef struct { u16 base; u8 symbol, bits; } Cell;
typedef struct { Cell cells[512]; int log; } Table;

static int table_build(Table *t, const int16_t *norm, int count, int log) {
    u32 size = 1u << log, high = size, pos = 0, step = (size >> 1) + (size >> 3) + 3, mask = size - 1;
    u16 next[256];
    t->log = log;
    for (int s = 0; s < count; s++) if (norm[s] == -1) { NEED(high > 0); t->cells[--high].symbol = (u8)s; next[s] = 1; }
    for (int s = 0; s < count; s++) {
        if (norm[s] <= 0) continue;
        next[s] = (u16)norm[s];
        for (int i = 0; i < norm[s]; i++) {
            t->cells[pos].symbol = (u8)s;
            do pos = (pos + step) & mask; while (pos >= high);
        }
    }
    NEED(pos == 0);
    for (u32 i = 0; i < size; i++) {
        u32 n = next[t->cells[i].symbol]++;
        t->cells[i].bits = (u8)(log - top(n));
        t->cells[i].base = (u16)((n << t->cells[i].bits) - size);
    }
    return 0;
}

// Returns the bytes used.
static i64 table_read(Table *t, const u8 *p, size_t n, int maxlog, int maxsymbols) {
    u64 at = 0, end = (u64)n * 8;
    int16_t norm[256];
    #define BITS(count) ({ u32 v_ = 0; for (u32 i_ = 0; i_ < (u32)(count); i_++) { u64 a_ = at + i_; if (a_ < end) v_ |= (u32)(p[a_ >> 3] >> (a_ & 7) & 1) << i_; } at += (count); v_; })
    int log = (int)BITS(4) + 5, count = 0;
    NEED(log <= maxlog);
    int left = 1 << log;
    while (left > 0) {
        NEED(count < maxsymbols && at <= end);
        int bits = top((u32)left + 1) + 1;
        u32 v = BITS(bits), low = (1u << (bits - 1)) - 1, edge = (1u << bits) - 1 - ((u32)left + 1);
        if ((v & low) < edge) { at--; v &= low; } else if (v > low) v -= edge;
        int chance = (int)v - 1;
        left -= chance < 0 ? -chance : chance;
        norm[count++] = (int16_t)chance;
        if (chance == 0) for (;;) {
            u32 more = BITS(2);
            for (u32 i = 0; i < more; i++) { NEED(count < maxsymbols); norm[count++] = 0; }
            if (more != 3) break;
        }
    }
    #undef BITS
    NEED(left == 0 && at <= end);
    TRY(table_build(t, norm, count, log));
    return (i64)((at + 7) >> 3);
}

typedef struct { u8 symbol, bits; } Leaf;
typedef struct {
    Leaf leaves[1 << 11]; int hufflog;             // 0 until a block brings one
    Table ll, of, ml; int ready;                   // tables may be used again by the next block
    u32 rep[3];
    u8 literals[BLOCK + SLACK];
} State;

static i64 huff_read(State *s, const u8 *p, size_t n) {
    NEED(n > 0);
    u8 w[256]; int count = 0; size_t used;
    if (p[0] >= 128) {
        count = p[0] - 127; used = 1 + (size_t)(count + 1) / 2;
        NEED(used <= n);
        for (int i = 0; i < count; i++) w[i] = i & 1 ? p[1 + i / 2] & 15 : p[1 + i / 2] >> 4;
    } else {
        used = 1 + (size_t)p[0];
        NEED(p[0] > 0 && used <= n);
        Table t;
        i64 head = table_read(&t, p + 1, p[0], 6, 256);
        TRY(head);
        const u8 *d = p + 1 + head; i64 len = (i64)p[0] - head;
        NEED(len > 0 && d[len - 1] != 0);
        i64 at = len * 8 - (8 - top(d[len - 1]));
        // Short, so bit by bit. Zeros stand in for what lies before the start.
        #define TAKE(c) ({ u32 v_ = 0; at -= (c); for (int i_ = 0; i_ < (int)(c); i_++) { i64 a_ = at + i_; if (a_ >= 0) v_ |= (u32)(d[a_ >> 3] >> (a_ & 7) & 1) << i_; } v_; })
        u32 a = TAKE(t.log), b = TAKE(t.log);
        NEED(at >= 0);
        for (;;) {
            NEED(count < 254);
            w[count++] = t.cells[a].symbol;
            a = t.cells[a].base + TAKE(t.cells[a].bits);
            if (at < 0) { w[count++] = t.cells[b].symbol; break; }
            NEED(count < 254);
            w[count++] = t.cells[b].symbol;
            b = t.cells[b].base + TAKE(t.cells[b].bits);
            if (at < 0) { w[count++] = t.cells[a].symbol; break; }
        }
        #undef TAKE
    }
    u32 sum = 0;
    for (int i = 0; i < count; i++) { NEED(w[i] <= 11); if (w[i]) sum += 1u << (w[i] - 1); }
    NEED(sum > 0);
    int log = top(sum) + 1;
    u32 rest = (1u << log) - sum;
    NEED(log <= 11 && (rest & (rest - 1)) == 0 && count < 256);
    w[count++] = (u8)(top(rest) + 1);
    u32 at = 0;
    for (int weight = 1; weight <= log; weight++) for (int i = 0; i < count; i++) if (w[i] == weight) {
        u32 len = 1u << (weight - 1);
        NEED(at + len <= 1u << log);
        for (u32 k = 0; k < len; k++) s->leaves[at + k] = (Leaf){ (u8)i, (u8)(log + 1 - weight) };
        at += len;
    }
    NEED(at == 1u << log);
    s->hufflog = log;
    return (i64)used;
}

static int huff_stream(const State *s, const u8 *p, size_t n, u8 *out, size_t count) {
    Back b;
    TRY(back_open(&b, p, n));
    u32 log = (u32)s->hufflog;
    u8 *end = out + count;
    #define ONE() do { Leaf l_ = s->leaves[back_look(&b, log)]; *out++ = l_.symbol; b.used += l_.bits; } while (0)
    while (end - out >= 5) { TRY(back_fill(&b)); ONE(); ONE(); ONE(); ONE(); ONE(); }
    while (out < end) { TRY(back_fill(&b)); ONE(); }
    #undef ONE
    TRY(back_fill(&b));
    NEED(back_done(&b));
    return 0;
}

static const int16_t LLN[36] = {4,3,2,2,2,2,2,2,2,2,2,2,2,1,1,1,2,2,2,2,2,2,2,2,2,3,2,1,1,1,1,1,-1,-1,-1,-1};
static const int16_t MLN[53] = {1,4,3,2,2,2,2,2,2,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,-1,-1,-1,-1,-1,-1,-1};
static const int16_t OFN[29] = {1,1,1,1,1,1,2,2,2,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,-1,-1,-1,-1,-1};
static const u32 LLB[36] = {0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,18,20,22,24,28,32,40,48,64,128,256,512,1024,2048,4096,8192,16384,32768,65536};
static const u8 LLX[36] = {0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1,1,1,1,2,2,3,3,4,6,7,8,9,10,11,12,13,14,15,16};
static const u32 MLB[53] = {3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,37,39,41,43,47,51,59,67,83,99,131,259,515,1027,2051,4099,8195,16387,32771,65539};
static const u8 MLX[53] = {0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1,1,1,1,2,2,3,3,4,4,5,7,8,9,10,11,12,13,14,15,16};

static i64 pick(State *s, Table *t, int bit, int mode, const u8 *p, size_t n, const int16_t *norm, int count, int log, int maxlog) {
    i64 used = 0;
    if (mode == 0) TRY(table_build(t, norm, count, log));
    else if (mode == 1) { NEED(n > 0 && p[0] < (bit == 2 ? 32 : count)); t->log = 0; t->cells[0] = (Cell){ 0, p[0], 0 }; used = 1; }
    else if (mode == 2) { used = table_read(t, p, n, maxlog, bit == 2 ? 32 : count); TRY(used); }
    else NEED(s->ready & bit);
    s->ready |= bit;
    return used;
}

// `begin` is the oldest byte that may still be copied. Returns the new end.
static i64 block(State *s, const u8 *p, size_t n, u8 *out, size_t at, size_t begin) {
    NEED(n > 0);
    int kind = p[0] & 3, form = p[0] >> 2 & 3;
    size_t size, packed = 0, head;
    const u8 *lit = s->literals, *end = p + n;
    if (kind < 2) {
        if (!(form & 1)) { head = 1; size = p[0] >> 3; }
        else if (form == 1) { head = 2; NEED(n >= 2); size = le16(p) >> 4; }
        else { head = 3; NEED(n >= 3); size = le24(p) >> 4; }
        NEED(size <= BLOCK && head <= n);
        p += head;
        if (kind == 0) { NEED(size <= (size_t)(end - p)); memcpy(s->literals, p, size); p += size; }
        else { NEED(p < end); memset(s->literals, *p++, size); }
    } else {
        NEED(n >= 5);
        u64 v = le32(p) | (u64)p[4] << 32;
        if (form < 2) { head = 3; size = v >> 4 & 1023; packed = v >> 14 & 1023; }
        else if (form == 2) { head = 4; size = v >> 4 & 16383; packed = v >> 18 & 16383; }
        else { head = 5; size = v >> 4 & 262143; packed = v >> 22 & 262143; }
        NEED(size <= BLOCK && head + packed <= n);
        p += head;
        const u8 *d = p; size_t left = packed;
        if (kind == 2) { i64 used = huff_read(s, d, left); TRY(used); d += used; left -= (size_t)used; }
        NEED(s->hufflog);
        if (form == 0) TRY(huff_stream(s, d, left, s->literals, size));
        else {
            NEED(left >= 6);
            size_t a = le16(d), b = le16(d + 2), c = le16(d + 4), part = (size + 3) / 4;
            NEED(6 + a + b + c <= left && part * 3 <= size);
            d += 6; left -= 6;
            TRY(huff_stream(s, d, a, s->literals, part));
            TRY(huff_stream(s, d + a, b, s->literals + part, part));
            TRY(huff_stream(s, d + a + b, c, s->literals + 2 * part, part));
            TRY(huff_stream(s, d + a + b + c, left - a - b - c, s->literals + 3 * part, size - 3 * part));
        }
        p += packed;
    }
    const u8 *litend = lit + size;
    size_t limit = at + BLOCK;
    NEED(p < end);
    u32 count = *p++;
    if (count >= 255) { NEED(end - p >= 2); count = le16(p) + 0x7F00; p += 2; }
    else if (count >= 128) { NEED(p < end); count = ((count - 128) << 8) + *p++; }
    if (count) {
        NEED(p < end);
        int modes = *p++;
        NEED((modes & 3) == 0);
        i64 used = pick(s, &s->ll, 1, modes >> 6, p, (size_t)(end - p), LLN, 36, 6, 9); TRY(used); p += used;
        used = pick(s, &s->of, 2, modes >> 4 & 3, p, (size_t)(end - p), OFN, 29, 5, 8); TRY(used); p += used;
        used = pick(s, &s->ml, 4, modes >> 2 & 3, p, (size_t)(end - p), MLN, 53, 6, 9); TRY(used); p += used;
        Back b;
        TRY(back_open(&b, p, (size_t)(end - p)));
        u32 x = back_take(&b, (u32)s->ll.log), y = back_take(&b, (u32)s->of.log), z = back_take(&b, (u32)s->ml.log);
        for (u32 i = 0; i < count; i++) {
            Cell l = s->ll.cells[x], o = s->of.cells[y], m = s->ml.cells[z];
            NEED(l.symbol < 36 && m.symbol < 53 && o.symbol < 32);
            TRY(back_fill(&b));
            u32 offset = (1u << o.symbol) + back_take(&b, o.symbol);
            TRY(back_fill(&b));
            size_t match = MLB[m.symbol] + back_take(&b, MLX[m.symbol]), run = LLB[l.symbol] + back_take(&b, LLX[l.symbol]);
            if (i + 1 < count) {
                TRY(back_fill(&b));
                x = l.base + back_take(&b, l.bits); z = m.base + back_take(&b, m.bits); y = o.base + back_take(&b, o.bits);
            }
            if (offset > 3) { offset -= 3; s->rep[2] = s->rep[1]; s->rep[1] = s->rep[0]; s->rep[0] = offset; }
            else {
                u32 which = offset - 1 + (run == 0);
                if (which == 0) offset = s->rep[0];
                else {
                    offset = which == 3 ? s->rep[0] - 1 : s->rep[which];
                    if (which != 1) s->rep[2] = s->rep[1];
                    s->rep[1] = s->rep[0]; s->rep[0] = offset;
                }
            }
            NEED(run <= (size_t)(litend - lit) && run + match <= limit - at);
            memcpy(out + at, lit, run);
            at += run; lit += run;
            NEED(offset > 0 && offset <= at - begin);
            u8 *to = out + at; const u8 *from = to - offset;
            if (offset >= match) memcpy(to, from, match);
            else if (offset >= 8) { for (size_t k = 0; k < match; k += 8) memcpy(to + k, from + k, 8); } // writes into the slack at most
            else for (size_t k = 0; k < match; k++) to[k] = from[k];
            at += match;
        }
        TRY(back_fill(&b));
        NEED(back_done(&b));
    } else NEED(p == end);
    size_t rest = (size_t)(litend - lit);
    NEED(rest <= limit - at);
    memcpy(out + at, lit, rest);
    return (i64)(at + rest);
}

static i64 frames(State *s, u8 **buffer, const u8 *p, size_t size, unzst_sink sink, void *context) {
    const u8 *end = p + size;
    i64 total = 0;
    NEED(size > 0);
    while (p < end) {
        NEED(end - p >= 5);
        u32 magic = le32(p);
        p += 4;
        if ((magic & 0xFFFFFFF0u) == 0x184D2A50u) { NEED(end - p >= 4); size_t skip = le32(p); p += 4; NEED(skip <= (size_t)(end - p)); p += skip; continue; }
        NEED(magic == 0xFD2FB528u);
        int flags = *p++, single = flags >> 5 & 1, sizes = flags >> 6, dict = flags & 3;
        NEED(!(flags & 8));
        static const int D[4] = {0, 1, 2, 4};
        int wide = sizes ? 1 << sizes : single;
        NEED(end - p >= !single + D[dict] + wide);
        u64 window = 0, length = 0;
        if (!single) { u64 base = 1ull << (10 + (*p >> 3)); window = base + base / 8 * (*p & 7); p++; }
        for (int i = 0; i < D[dict]; i++) NEED(*p++ == 0);
        for (int i = 0; i < wide; i++) length |= (u64)*p++ << (8 * i);
        if (wide == 2) length += 256;
        if (single) window = length;
        NEED(window <= MAXWINDOW);
        if (window < 1024) window = 1024;
        size_t room = (size_t)window + (window > 8 * BLOCK ? (size_t)window : 8 * BLOCK);
        free(*buffer);
        u8 *out = *buffer = malloc(room + SLACK);
        NEED(out);
        s->hufflog = 0; s->ready = 0; s->rep[0] = 1; s->rep[1] = 4; s->rep[2] = 8;
        size_t at = 0; i64 made = 0;
        for (int last = 0; !last;) {
            NEED(end - p >= 3);
            u32 head = le24(p); p += 3;
            last = head & 1;
            int kind = head >> 1 & 3; size_t n = head >> 3, before;
            NEED(kind != 3 && n <= BLOCK && (kind == 1 ? 1 : n) <= (size_t)(end - p));
            if (at + BLOCK > room) { memmove(out, out + at - window, (size_t)window); at = (size_t)window; }
            before = at;
            if (kind == 0) { memcpy(out + at, p, n); at += n; p += n; }
            else if (kind == 1) { memset(out + at, *p++, n); at += n; }
            else { i64 now = block(s, p, n, out, at, at > window ? at - (size_t)window : 0); TRY(now); at = (size_t)now; p += n; }
            made += (i64)(at - before);
            total += (i64)(at - before);
            if (at > before && sink(context, out + before, at - before)) return total;
        }
        NEED(!wide || (u64)made == length);
        if (flags & 4) { NEED(end - p >= 4); p += 4; }
    }
    return total;
}

int64_t unzst(const uint8_t *data, size_t size, unzst_sink sink, void *context) {
    State *s = calloc(1, sizeof(State));
    if (!s) return -1;
    u8 *buffer = NULL;
    i64 total = frames(s, &buffer, data, size, sink, context);
    free(buffer);
    free(s);
    return total;
}
