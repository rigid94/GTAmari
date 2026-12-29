// Runs the built GTAmariMap.asi against a PS5's map made of nothing but this file's memory, at the real addresses.
#define NOMINMAX
#include <windows.h>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#define IN extern "C" __declspec(dllimport)
#define PS5 __attribute__((sysv_abi))
IN BOOL eventEmit(const char*, const char*);
IN void t_base(void*); IN void t_player(uint64_t, uint64_t); IN void t_tick(); IN int t_seen(const char*, char*, int); IN void t_forget(); IN int t_count(int); IN const char* t_log(int);

static int bad = 0, good = 0;
static void ok(bool yes, const char* what) { yes ? good++ : (bad++, printf("  FAILED: %s\n", what)); }
static uint8_t* at(uint64_t where, size_t n, DWORD how = PAGE_READWRITE) {
    void* p = VirtualAlloc((void*)(where & ~0xFFFFull), n + (where & 0xFFFF), MEM_RESERVE | MEM_COMMIT, how);
    if (!p) printf("no memory at %llx\n", (unsigned long long)where), exit(4);
    return (uint8_t*)where;
}
template <typename T> static void put(void* p, size_t o, T v) { memcpy((uint8_t*)p + o, &v, sizeof(v)); }
template <typename T> static T get(const void* p, size_t o) { T v; memcpy(&v, (const uint8_t*)p + o, sizeof(v)); return v; }

// The game's own functions. Each ruins every register a PS5 function may, so a caller that trusts them is found out.
#define RUIN __asm__ volatile("vpcmpeqd %%ymm6,%%ymm6,%%ymm6\n vmovdqa %%ymm6,%%ymm7\n vmovdqa %%ymm6,%%ymm8\n vmovdqa %%ymm6,%%ymm9\n vmovdqa %%ymm6,%%ymm10\n" \
    "vmovdqa %%ymm6,%%ymm11\n vmovdqa %%ymm6,%%ymm12\n vmovdqa %%ymm6,%%ymm13\n vmovdqa %%ymm6,%%ymm14\n vmovdqa %%ymm6,%%ymm15\n mov $-1,%%rdi\n mov $-1,%%rsi\n vzeroupper" ::: "xmm6", "xmm7", "xmm8", "xmm9", "xmm10", "xmm11", "xmm12", "xmm13", "xmm14", "xmm15", "rdi", "rsi")
static int locked = 0, hides = 0, shows = 0, unlocked = 0;
__attribute__((target("avx2"))) static void PS5 g_enter(uint64_t l) { if (l == 0xEAB6F10) locked++; RUIN; }
__attribute__((target("avx2"))) static void PS5 g_leave(uint64_t l) { if (l == 0xEAB6F10) locked--; RUIN; }
__attribute__((target("avx2"))) static void PS5 g_hide(uint64_t e, bool off, bool all) {
    if (locked != 1 || !all) unlocked++;
    *(uint8_t*)(e + 0x94) |= 0x80, *(uint8_t*)(e + 0x1FF) = off;   // 0x1FF: the test's own
    off ? hides++ : shows++;
    RUIN;
}
__attribute__((target("avx2"))) static uint64_t PS5 g_any(uint64_t* ref) { const uint64_t a = ref[1] == 7 && !(uint64_t(ref) & 15) ? ref[0] : 0; RUIN; return a; }
static void jump(uint64_t from, void* to) {
    uint8_t* p = at(from, 32, PAGE_EXECUTE_READWRITE);
    const uint8_t code[2] = {0x49, 0xBB}, go[3] = {0x41, 0xFF, 0xE3};   // mov r11, to; jmp r11
    memcpy(p, code, 2), memcpy(p + 2, &to, 8), memcpy(p + 10, go, 3);
}
constexpr uint64_t STORE = 0xEABE3B0, ROW = 0xA5C3AC0, ONE = 0xA5C3030;
static uint8_t* slots;
static size_t SLOT = 0x30;
static uint8_t* model(uint64_t key, float hx, float hy, float hz) {
    auto* m = (uint8_t*)calloc(1, 0x200);
    const float box[8] = {-hx, -hy, 0, 0, hx, hy, hz * 2, 0};
    memcpy(m + 0x30, box, 32), put(m, 0x60, key);
    return m;
}
static uint8_t* one(uint8_t* m, float x, float y, float z, uint8_t* up = nullptr, uint64_t vt = ONE) {
    auto* e = (uint8_t*)calloc(1, 0x200);
    const int sx = int(std::floor(x / 32)), sy = int(std::floor(y / 32));
    const float t[16] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, x - 32 * sx, y - 32 * sy, z, 0};
    put(e, 0, vt), put(e, 0x20, m), put(e, 0x28, uint64_t(1)), memcpy(e + 0x40, t, 64);
    put(e, 0x7C, int16_t(sx)), put(e, 0x7E, int16_t(sy)), put(e, 0x80, up), put(e, 0x88, uint16_t(120));
    if (up) put(up, 0x8C, uint16_t(get<uint16_t>(up, 0x8C) + 1)), put(up, 0x8A, uint16_t(120));
    return e;
}
static uint8_t* row(uint8_t* m, float x, float y, int n) {
    auto *e = one(m, x, y, 0, nullptr, ROW), *d = (uint8_t*)calloc(1, 0x200), *r = (uint8_t*)calloc(n, 0x40);
    for (int i = 0; i < n; i++) {
        const float t[16] = {1, 0, 0, x + i * 3, 0, 1, 0, y, 0, 0, 1, 0, 1, 1, 1, 1};
        memcpy(r + i * 0x40, t, 64);
    }
    const float lo[4] = {x - 1, y - 1, 0, 0}, hi[4] = {x + n * 3 - 2, y + 1, 2, 0};
    memcpy(e + 0xF0, lo, 16), memcpy(e + 0x100, hi, 16), put(e, 0x110, d);
    put(d, 0, uint64_t(0xA5C0008)), put(d, 0x90, r), put(d, 0x98, uint16_t(n));
    return e;
}
static uint8_t* section(int slot, const std::vector<uint8_t*>& es) {
    auto *s = (uint8_t*)calloc(1, 0x100), *l = (uint8_t*)malloc(es.size() * 8 + 8);
    memcpy(l, es.data(), es.size() * 8);
    put(s, 0, uint64_t(0xA5C0010)), put(s, 8, l), put(s, 0x10, uint32_t(es.size())), put(s, 0x14, uint32_t(0x5000000));   // no number there that we know of
    put(slots, size_t(slot) * SLOT, s), put(slots, size_t(slot) * SLOT + 0x26, uint16_t(slot % 2 ? 0x8 : 0));   // marked or not: all count
    return s;
}
struct Piece { uint64_t key, e; uint32_t i, n; float m[12], lo[3], hi[3]; };
static std::vector<Piece> read(const char* name) {   // as game.lua does
    char b[300] = "";
    std::vector<Piece> out;
    if (!t_seen(name, b, sizeof(b))) return out;
    const char* a = strstr(b, "\"at\":\"");
    const uint8_t* p = a ? (const uint8_t*)strtoull(a + 6, nullptr, 16) : nullptr;
    if (!p) return out;
    out.resize(get<uint32_t>(p, 4));
    memcpy(out.data(), p + 8, out.size() * sizeof(Piece));
    return out;
}
static void ticks(int n) { for (int i = 0; i < n; i++) t_tick(); }
static void look(float x, float y, float r = 30) {   // twice: the answer is from the look before
    char b[200];
    snprintf(b, sizeof(b), "{\"x\":%g,\"y\":%g,\"z\":1,\"r\":%g,\"least\":0,\"most\":40}", x, y, r);
    eventEmit("gtamap_near", b), ticks(200);
    t_forget();
    eventEmit("gtamap_near", b), ticks(200);
}
static void take(uint8_t* e) { char b[64]; snprintf(b, sizeof(b), "{\"e\":\"0x%llX\"}", (unsigned long long)e); eventEmit("gtamap_take", b); }
static bool off(uint8_t* e) { return e[0x1FF] == 1; }

int main(int n, char** arg) {
    const bool pc = n > 2 && !strcmp(arg[2], "pc");
    auto* image = (uint8_t*)VirtualAlloc(nullptr, 0xB000000, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);   // the PC game's image: all zeros
    t_base(image);
    if (n > 2 && !pc) SLOT = 0x38;   // whatever size the game says
    if (!pc) {
        jump(0x401050, (void*)g_enter);
        memcpy((void*)0x401000, "\x49\xBB", 2);
        { void* to = (void*)g_leave; memcpy((void*)0x401002, &to, 8), memcpy((void*)0x40100A, "\x41\xFF\xE3", 3); }
        jump(0x39516A0, (void*)g_hide), jump(0xACCC70, (void*)g_any);
        at(STORE, 0x100);
        slots = (uint8_t*)calloc(3000, SLOT);
        put((void*)STORE, 0, uint64_t(0xA6B9018)), put((void*)STORE, 0x38, slots), put((void*)STORE, 0x40, uint32_t(SLOT)), put((void*)STORE, 0x44, uint32_t(3000));
    }
    HMODULE m = LoadLibraryA(arg[1]);
    if (!m) return printf("it doesn't load: %lu\n", GetLastError()), 5;
    ticks(3);
    ok(t_count(3) == 1, "one listener");
    if (pc) {
        eventEmit("gtamap_near", "{\"x\":0,\"y\":0,\"z\":0,\"r\":30,\"least\":0,\"most\":30}"), eventEmit("gtamap_size", "{\"size\":3}"), eventEmit("gtamap_back", "{}");
        ticks(50);
        char b[300] = "";
        ok(t_seen("gtamap_list", b, 300) == 1 && strstr(b, "\"list\":[]"), "no PS5: an empty list, as text");
        ok(hides + shows == 0, "nothing called");
        return printf("%s: %d ok, %d failed\n", "no PS5 there", good, bad), bad ? 1 : 0;
    }
    auto *wall = model(0x1234567890ABCDEFull, 4, 0.5f, 1), *post = model(0xF000000000000002ull, 1, 1, 1), *far_ = model(0x33, 30, 30, 10);
    auto *upA = one(far_, 100, 100, 0), *upB = one(far_, -500.5f, -70.25f, 3);
    auto *a1 = one(wall, 101, 101, 0, upA), *a2 = one(wall, 110, 101, 0, upA), *b1 = one(wall, -500.5f, -70.25f, 3, upB);
    auto *r1 = row(post, 90, 90, 5), *r2 = row(post, 60, 120, 97), *odd = one(wall, 101, 101, 0, nullptr, 0xA5C37B0);
    auto* sec = section(7, {a1, a2, upA, r1, odd});
    section(2999, {b1, upB}), section(12, {r2, (uint8_t*)0x123456789000});
    put(slots, 20 * SLOT, uint64_t(0x7777777770)), put(slots, 20 * SLOT + 0x26, uint16_t(0x8));   // the game let that one go
    look(100, 100);
    auto list = read("gtamap_list");
    ok(t_count(4) >= 2 && strstr(t_log(0), "01.002.001"), "it knows the PS5");
    int walls = 0, posts = 0; bool right = true;
    for (auto& p : list) {
        if (p.e == (uint64_t)a1) walls++, right &= p.key == 0x1234567890ABCDEFull && p.n == 1 && std::abs(p.m[3] - 101) < 0.01f && std::abs(p.m[7] - 101) < 0.01f && p.m[0] == 1 && p.lo[0] == -4 && p.hi[2] == 2;
        if (p.e == (uint64_t)r1) posts++, right &= p.n == 5 && std::abs(p.m[3] - (90 + 3.0f * p.i)) < 0.01f;
        if (p.e == (uint64_t)upA || p.e == (uint64_t)odd) right = false;
    }
    ok(walls == 1 && posts == 5 && right, "the list: the wall and the row, where they are, no stand-in");
    look(-500, -70);
    list = read("gtamap_list");
    ok(list.size() == 1 && list[0].e == (uint64_t)b1 && std::abs(list[0].m[3] + 500.5f) < 0.01f && std::abs(list[0].m[7] + 70.25f) < 0.01f, "left of and below zero");
    take(b1), ticks(5);
    ok(off(b1) && off(upB), "hidden, and its own stand-in with it");
    look(100, 100);
    take(a1), ticks(3);
    ok(off(a1) && !off(upA) && !off(a2), "one of two");
    look(100, 100);
    ok(get<uint16_t>(upA, 0x8A) == 301 && get<uint16_t>(a2, 0x88) == 301, "the other of the two is drawn from further away instead");
    list = read("gtamap_list");
    for (auto& p : list) ok(p.e != (uint64_t)a1, "a hidden one isn't listed");
    take(a2), ticks(3), look(100, 100);
    ok(off(upA), "both: the stand-in too");
    // the game lets the section go and loads it again somewhere else
    auto *upA2 = one(far_, 100, 100, 0), *a12 = one(wall, 101, 101, 0, upA2), *a22 = one(wall, 110, 101, 0, upA2);
    memset(sec, 0xDD, 0x20), memset(a1, 0xDD, 0x1F0), memset(a2, 0xDD, 0x1F0);
    section(7, {a12, a22, upA2, r1});
    look(100, 100), look(100, 100);
    ok(off(a12) && off(a22) && off(upA2), "loaded anew: hidden again");
    eventEmit("gtamap_row", (std::string("{\"e\":\"0x") + [&] { char b[32]; snprintf(b, 32, "%llX", (unsigned long long)r1); return std::string(b); }() + "\"}").c_str()), ticks(3);
    ok(read("gtamap_whole").size() == 5, "all of a row");
    look(60, 120, 400);
    list = read("gtamap_list");
    ok(list.size() == 96, "a full list holds 96");
    t_forget();
    { char b[64]; snprintf(b, sizeof(b), "{\"e\":\"0x%llX\"}", (unsigned long long)r2); eventEmit("gtamap_row", b), ticks(3); }
    ok(read("gtamap_whole").empty(), "a row that doesn't fit: no answer");
    take(r1), ticks(3);
    ok(off(r1), "a row");
    const int before = shows;
    eventEmit("gtamap_back", "{}"), ticks(3);
    ok(!off(b1) && !off(upB) && !off(a12) && !off(a22) && !off(upA2) && !off(r1) && shows > before, "all is back");
    ok(get<uint16_t>(upA2, 0x8A) == 120 && get<uint16_t>(a22, 0x88) == 120 && get<uint16_t>(upB, 0x8A) == 120, "and the distances");
    ok(unlocked == 0 && locked == 0, "always with the lock, and it is given back");
    // you as a giant
    alignas(16) static uint8_t me[0x200], other[0x200], drawn[0x600], bones[0x600];
    for (auto* e : {me, other}) {
        const float t[16] = {1, 0, 0, 0, 0, 1, 0, 0.05f, 0, 0, 1, 0.05f, 5, 6, 7, 0};
        memcpy(e + 0x40, t, 64);
    }
    put(me, 0x28, (uint8_t*)drawn), put(me, 0x38, (uint8_t*)bones);
    memcpy(drawn + 0x160, me + 0x40, 64), memcpy(bones + 0x50, me + 0x40, 64);
    t_player((uint64_t)me, 7), t_forget();
    eventEmit("gtamap_size", "{\"size\":3}"), ticks(5);
    char b[300] = "";
    const float want = 1.05f * 3 - 1;
    ok(std::abs(get<float>(me, 0x5C) - want) < 1e-4f && std::abs(get<float>(me, 0x6C) - want) < 1e-4f, "three times your size");
    ok(std::abs(get<float>(drawn, 0x17C) - want) < 1e-4f && std::abs(get<float>(bones, 0x6C) - want) < 1e-4f && get<float>(drawn, 0x1FC) == 0, "also where you are drawn, and nowhere else");
    ok(t_seen("gtamap_sized", b, 300) == 1 && strstr(b, "3.000"), "it says so once");
    t_player((uint64_t)other, 7), ticks(3);
    ok(std::abs(get<float>(me, 0x5C) - 0.05f) < 1e-5f && std::abs(get<float>(other, 0x5C) - want) < 1e-4f, "you switched: the first has their own back");
    eventEmit("gtamap_size", "{\"size\":1}"), ticks(5);
    ok(std::abs(get<float>(other, 0x5C) - 0.05f) < 1e-5f, "your own size again");
    { char s[96]; snprintf(s, sizeof(s), "{\"a\":\"%llx\",\"b\":\"7\",\"size\":2.5}", (unsigned long long)me); eventEmit("gtamap_ball", s), ticks(5); }
    ok(std::abs(get<float>(me, 0x5C) - 1.5f) < 1e-4f && t_seen("gtamap_balled", b, 300) == 1, "the ball");
    eventEmit("gtamap_ball", "{\"a\":\"0\",\"b\":\"0\",\"size\":1}"), ticks(2);
    // copies, with the queue full
    t_forget();
    eventEmit("gtamap_make", "{\"id\":5,\"key\":\"0x33\",\"x\":1,\"y\":2,\"z\":3}"), ticks(1);
    for (int i = 0; i < 3; i++) { while (eventEmit("noise", "{}")) {} ticks(1); }
    ticks(5);
    ok(t_seen("gtamap_made", b, 300) == 1 && strstr(b, "\"id\":5"), "a copy, though the events were full");
    ok(t_count(1) == 1, "one copy");
    for (int i = 0; i < t_count(4); i++) printf("  log: %s\n", t_log(i));
    FreeLibrary(m);
    printf("a PS5: %d ok, %d failed\n", good, bad);
    return bad ? 1 : 0;
}
