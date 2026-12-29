// GTAmariMap.asi: what Lua can't do for GTAmari. Buildings, walls and trees are the map, not things: single pieces,
// and rows of the same piece drawn from one list of matrices. This finds the pieces near a place, hides them and shows
// them again. A row goes as a whole: the game draws from a copy of the list it never makes again, so taking one matrix
// out changes nothing. The layouts are build 1.0.2.1's: the mod's Lua side checks the build first.
// Also runs on a PS5 under VIModLoader: see "on a PS5".
// Events in:  gtamap_near {"x","y","z","r","least","most","id"}  the pieces with a box within R of there, LEAST to MOST m long
//             gtamap_row {"e"}                            all the pieces of one row
//             gtamap_take {"e"}                           out of the picture, until gtamap_back {} puts all back
//             gtamap_make {"id","key","x","y","z"}        a copy of model KEY there, frozen and not solid, without holding up Lua
//             gtamap_drop {"id"}                          nobody waits for that copy any more
//             gtamap_size {"size"}                        you, this many times your own size; 1: as the game has you
// Events out: gtamap_made {"id","a","b"}: the two halves of the copy's handle; "0" when the game refused.
//             gtamap_sized {"size"} when you are that size. You grow from the hips: lifting you is up to the mod.
//             gtamap_list, gtamap_whole {"id","took","list":[{"key","e","i","n":in its row,"m":[12 numbers],"lo","hi"}]}
#define NOMINMAX
#include <windows.h>
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <unordered_map>
#include <vector>
#include "sdk/main.h"
#include "sdk/nativecaller.h"

namespace {

constexpr uint64_t kStore = 0x0A024230;     // MapDataStore: +0x38 slots, +0x40 their size, +0x44 how many
constexpr uint64_t kRows = 0x0659D760;      // the vtable of a placement that is a row of pieces
constexpr uint64_t kRow = 0x062E6BF0;       // the vtable of the entity that draws a row
constexpr uint64_t kBuilding = 0x062E3FE0;  // the vtable of a piece placed by itself
constexpr uint64_t kSetHidden = 0x01400930;  // (entity, hidden, true): what the model-hide natives call for each entity
constexpr uint8_t kSetHiddenCode[8] = {0x56, 0x57, 0x55, 0x53, 0x48, 0x83, 0xEC, 0x28};
constexpr int kSlot = 0x30;

// On a PS5, under VIModLoader. The game's own classes are laid out as on the PC; only the places differ, and the calling
// convention. Its code can't be read there, so the proof is the store: its vtable (the second one its maker writes) and
// the size of its slots.
// The loader passes on events of 255 characters at most, so the long answers stay here in memory and the event says where.
struct Ps5 {
    const char* game;
    uint64_t store, storeVt;     // MapDataStore and its vtable
    uint64_t row, building;      // the two entities' vtables
    uint64_t data, dataEnd;      // where vtables are
    uint64_t setHidden, any;     // (entity, hidden, true); Entity* -> the object
    uint64_t lock, enter, leave; // every native that changes an entity holds this lock
};
constexpr Ps5 kPs5[] = {
    {"01.002.001", 0xEABE3B0, 0xA6B9018, 0xA5C3AC0, 0xA5C3030, 0xA2CC000, 0xA7EE000, 0x39516A0, 0xACCC70, 0xEAB6F10, 0x401050, 0x401000},
};
const Ps5* g_ps5 = nullptr;
uint32_t g_slot = kSlot;   // the size of a slot: read there
#define PS5_ABI __attribute__((sysv_abi))

struct Placed {
    uint64_t section, entity, def, rows, key;   // rows: a 3 x 4 matrix each, 0x40 bytes apart; 0 for a piece by itself
    float lo[3], hi[3];                         // of all of them
    float box[6];                               // the piece's own
    float one[12];                              // the matrix of a piece by itself
    uint32_t slot, count;
    uint64_t parent;                            // the stand-in for it from far away, 0: none
};
struct Taken {
    uint64_t section, entity, def, rows, key;
    uint32_t slot;
    float lo[3], hi[3];
    uint64_t upKey;                             // its stand-in, to be found again when the game has let the piece itself go; 0: none
    float upLo[3], upHi[3];
};
// A distance of the game's that we changed: of the pieces a stand-in stands for, or where it takes over from them.
struct Stretched {
    uint64_t at;
    uint16_t was;
};

std::vector<Placed> g_placed;
std::vector<Taken> g_taken;
std::vector<Stretched> g_stretched;
int g_lost = 0, g_back = 0, g_whole = 0;   // after settle(): gone pieces the game has let go, ones shown again, stand-ins left of what is all gone
uint32_t g_rounds = 0;   // goes up with every gtamap_back
float g_at[3] = {0, 0, 0};
float g_reach = 0;
bool g_wanted = false;
double g_took = 0;      // ms of work for the last list, over all its frames
ULONGLONG g_done = 0;

double ms() {
    LARGE_INTEGER t, f;
    QueryPerformanceCounter(&t), QueryPerformanceFrequency(&f);
    return 1000.0 * double(t.QuadPart) / double(f.QuadPart);
}
constexpr double kBudget = 1.0;   // ms a frame

bool rd(uint64_t at, void* out, size_t n) {   // fails instead of faulting when the game has let the memory go
    SIZE_T got = 0;
    return at > 0x10000 && ReadProcessMemory(GetCurrentProcess(), reinterpret_cast<void*>(at), out, n, &got) && got == n;
}

template <typename T> bool rd(uint64_t at, T* out) { return rd(at, out, sizeof(T)); }

void say(const char* what, unsigned long long a = 0, unsigned long long b = 0, unsigned long long c = 0, unsigned long long d = 0) {
    char s[256];
    snprintf(s, sizeof(s), what, a, b, c, d);
    logLine(s);
}
void ps5_look() {   // on a PC nothing is at those addresses
    if (g_ps5) return;
    for (auto& p : kPs5) {
        uint64_t vt = 0;
        uint32_t slot = 0;
        if (!rd(p.store, &vt) || !rd(p.store + 0x40, &slot)) continue;
        if (vt != p.storeVt || slot < 0x28 || slot > 0x100 || slot % 8) {
            static uint64_t told;
            if (told != vt) told = vt, say("GTAmari: no PS5 map known: the store has %llx and slots of %llu bytes", vt, slot);
            continue;
        }
        g_ps5 = &p, g_slot = slot;
        logLine((std::string("GTAmari: the map of a PS5, game ") + p.game).c_str());
        return;
    }
}
uint64_t place(uint64_t pc, uint64_t Ps5::*ps5) { return g_ps5 ? g_ps5->*ps5 : reinterpret_cast<uint64_t>(getGameBase()) + pc; }

// You as a giant. The place of the clear w's in a character's matrices, where the game keeps "size - 1", was found by
// Modmee's character editor with data of KLVS and Z-ROX, and written down by Kerosene (see NOTICE.md). The game puts
// its own back, so ours is written every frame.
constexpr uint64_t kResolve = 0x0526E340;   // Entity* -> the object
constexpr uint8_t kResolveCode[6] = {0x56, 0x48, 0x83, 0xEC, 0x20, 0xE8};
constexpr uint64_t kPlayerPed = 0x6471F11FF69D8A77;
float g_size = 1, g_own = 0, g_told = 1, g_worn = 0;   // OWN: the w you had, while g_size isn't 1. TOLD: the last gtamap_sized. WORN: the w we wrote last
uint64_t g_me = 0;
constexpr uint64_t kAfter = 30000;   // ms: once yours again, it is written this long: a respawn brings the old one back
uint64_t g_reset = 0;   // until when. Also when we never changed it: a plugin that ended could have

// Writes W where the game has PED's. False when nothing there looks like it.
bool wear(uint64_t ped, float w) {
    float mine[16];
    if (!rd(ped + 0x40, mine, sizeof(mine))) return false;
    uint64_t a = 0, b = 0;
    rd(ped + 0x28, &a, 8), rd(ped + 0x38, &b, 8);
    bool done = false;
    for (uint64_t m : {ped + 0x40, a ? a + 0x160 : 0, a ? a + 0x1E0 : 0, b ? b + 0x50 : 0}) {
        float now[16];
        if (!m || !rd(m, now, sizeof(now)) || now[7] != now[11] || !(now[7] > -0.3f && now[7] < 100)) continue;
        bool same = true;
        for (int k = 12; k < 14; k++) same &= now[k] - mine[k] < 1 && mine[k] - now[k] < 1;
        if (!same) continue;   // it was read just now, so it can be written
        float* to = reinterpret_cast<float*>(m);
        to[7] = to[11] = w;
        done = true;
    }
    return done;
}

// On a PS5: which of the places wear() writes to are there, and where else the drawn side has the same matrix. Once each.
void ps5_places(const char* whose, uint64_t it) {
    float mine[16], now[16];
    if (!rd(it + 0x40, mine, sizeof(mine))) return;
    const auto same = [&] {
        for (int k = 0; k < 15; k++) if (k != 3 && k != 7 && k != 11 && !(std::abs(now[k] - mine[k]) < (k < 12 ? 0.05f : 1))) return false;
        return true;
    };
    std::string s = std::string("GTAmari: size of ") + whose + ", the same matrix at";
    for (const uint64_t from : {0x28, 0x38}) {
        uint64_t a = 0;
        char b[48];
        if (!rd(it + from, &a) || !a) continue;
        for (uint64_t k = 0; k < 0x600; k += 0x10) {
            if (!rd(a + k, now, sizeof(now)) || !same()) continue;
            snprintf(b, sizeof(b), " +%x>+%x(%.2f %.2f)", unsigned(from), unsigned(k), now[7], now[11]);
            s += b;
        }
    }
    logLine(s.substr(0, 400).c_str());
}

// Gives the one we changed their own back, if they are still there.
void undress() {
    float w = 0;
    if (g_me && rd(g_me + 0x5C, &w, 4) && w == g_worn) wear(g_me, g_own);
    g_me = 0;
}

// kResolve calls kAny and gives only characters.
constexpr uint64_t kAny = 0x004372D0;
constexpr uint8_t kAnyCode[8] = {0x41, 0x57, 0x41, 0x56, 0x41, 0x54, 0x56, 0x57};
uint64_t object(Entity* e) {
    if (g_ps5) return e->valid() ? reinterpret_cast<uint64_t(PS5_ABI*)(Entity*)>(g_ps5->any)(e) : 0;
    const uint64_t at = reinterpret_cast<uint64_t>(getGameBase()) + kAny;
    uint8_t code[sizeof(kAnyCode)];
    if (!e->valid() || !rd(at, code, sizeof(code)) || memcmp(code, kAnyCode, sizeof(code))) return 0;
    return reinterpret_cast<uint64_t (*)(Entity*)>(at)(e);
}

void resize() {
    if (g_size == 1 && GetTickCount64() > g_reset) {
        g_me = 0;
        return;
    }
    const uint64_t at = reinterpret_cast<uint64_t>(getGameBase()) + kResolve;
    uint8_t code[sizeof(kResolveCode)];
    if (!g_ps5 && (!rd(at, code, sizeof(code)) || memcmp(code, kResolveCode, sizeof(code)))) return;
    alignas(16) Entity me = vh::invoke<Entity>(kPlayerPed);
    const uint64_t ped = !me.valid() ? 0 : g_ps5 ? object(&me) : reinterpret_cast<uint64_t (*)(Entity*)>(at)(&me);
    float w = 0;
    if (!rd(ped + 0x5C, &w, 4)) return;
    if (ped != g_me) {
        undress();   // you switched to the other character
        g_me = ped;
        g_own = w > -0.3f && w < 0.3f ? w : 0;   // more: left over from a plugin that ended without giving it back
        static bool told;
        if (g_ps5 && !told) told = true, ps5_places("you", ped);
    }
    g_worn = (1 + g_own) * g_size - 1;
    const bool done = wear(ped, g_worn);
    if (!done || g_told == g_size) return;
    char s[48];
    snprintf(s, sizeof(s), "{\"size\":%.3f}", g_size);
    if (g_ps5) {
        static float most = 1.4f;
        if (g_size > most) most = g_size * 1.4f, logLine((std::string("GTAmari: you are bigger now: ") + s).c_str());
    }
    if (eventEmit("gtamap_sized", s)) g_told = g_size;   // no: too many events wait, the next frame then
}

// The blue ball, the same way: a thing has those w's too.
alignas(16) Entity g_ball;
float g_round = 1, g_round_told = 0;
void inflate() {
    if (!g_ball.valid()) return;
    const uint64_t it = object(&g_ball);
    if (!it || !wear(it, g_round - 1) || g_round_told == g_round) return;
    static bool told;
    if (g_ps5 && !told) told = true, ps5_places("the ball", it);
    char s[48];
    snprintf(s, sizeof(s), "{\"size\":%.3f}", g_round);
    if (eventEmit("gtamap_balled", s)) g_round_told = g_round;
}

// The next frame.
void frame() {
    scriptWait(0);
    resize();
    inflate();
}

uint64_t parentOf(uint64_t entity) {
    uint64_t parent = 0;
    return rd(entity + 0x80, &parent, 8) ? parent : 0;
}
bool close(const float* lo, const float* hi, const Placed& p) {
    for (int k = 0; k < 3; k++) if (std::abs(lo[k] - p.lo[k]) > 0.3f || std::abs(hi[k] - p.hi[k]) > 0.3f) return false;
    return true;
}
bool same(const Taken& t, const Placed& p) {   // the same piece, wherever the game has it in memory now
    return t.key == p.key && !t.rows == !p.rows && close(t.lo, t.hi, p);
}
bool above(const Taken& t, const Placed& p) { return t.upKey == p.key && close(t.upLo, t.upHi, p); }   // its stand-in

// The box of a piece in the world.
void extent(const float* m, const float* box, float* lo, float* hi) {
    for (int k = 0; k < 3; k++) {
        lo[k] = hi[k] = m[k * 4 + 3];
        for (int j = 0; j < 3; j++) {
            const float u = m[k * 4 + j] * box[j], v = m[k * 4 + j] * box[j + 3];
            lo[k] += std::min(u, v), hi[k] += std::max(u, v);
        }
    }
}

bool there(const Taken& t);

// Where the pieces of a loaded section are, so that one far away isn't read again and again. By slot.
struct Area {
    uint64_t section;
    float lo[2], hi[2];
};
std::unordered_map<uint32_t, Area> g_areas;

// Runs as the plugin's script and gives the frame back whenever its millisecond is up.
void index(float x, float y, float reach, std::vector<Placed>* out) {
    double began = ms(), worked = 0;
    auto breathe = [&] {
        const double now = ms();
        if (now - began < kBudget) return;
        worked += now - began;
        frame();
        began = ms();
    };
    const uint64_t store = place(kStore, &Ps5::store), building = place(kBuilding, &Ps5::building), row = place(kRow, &Ps5::row);
    const uint64_t rowsFrom = g_ps5 ? g_ps5->data : place(kRows, nullptr), rowsTo = g_ps5 ? g_ps5->dataEnd : rowsFrom + 1;
    uint32_t sections = 0, singles = 0, rowsSeen = 0, marked = 0, read = 0;
    uint64_t slots = 0;
    uint32_t dims[2];
    if (!rd(store + 0x38, &slots, 8) || !rd(store + 0x40, dims, 8) || dims[0] != g_slot || dims[1] > 1000000) return;
    // Pieces that are gone, and those that share a stand-in with one, are wanted however far away they are.
    std::unordered_multimap<uint64_t, Taken> gone;
    std::unordered_map<uint64_t, bool> shared;
    std::vector<Area> wanted{{0, {x - reach, y - reach}, {x + reach, y + reach}}};
    for (auto& t : g_taken) {
        gone.emplace(t.key, t);
        wanted.push_back({0, {t.lo[0] - 1, t.lo[1] - 1}, {t.hi[0] + 1, t.hi[1] + 1}});
        if (t.upKey) gone.emplace(t.upKey, t), wanted.push_back({0, {t.upLo[0] - 1, t.upLo[1] - 1}, {t.upHi[0] + 1, t.upHi[1] + 1}});
        if (const uint64_t up = there(t) ? parentOf(t.entity) : 0) shared[up] = true;
    }
    const auto close_by = [&](const Area& a) {
        for (auto& w : wanted) if (a.lo[0] < w.hi[0] && a.hi[0] > w.lo[0] && a.lo[1] < w.hi[1] && a.hi[1] > w.lo[1]) return true;
        return false;
    };
    struct Model { float box[8]; uint64_t more[2], key; };
    static_assert(sizeof(Model) == 0x38, "as the game has it, from +0x30");
    std::unordered_map<uint64_t, Model> models;
    std::vector<uint64_t> list;
    const uint32_t some = 0x10000 / g_slot;   // slots at a time
    std::vector<uint8_t> part(some * g_slot);
    for (uint32_t i = 0; i < dims[1]; i++) {
        if (i % some == 0) {
            breathe();
            const size_t n = std::min(some, dims[1] - i) * size_t(g_slot);
            if (!rd(slots + uint64_t(i) * g_slot, part.data(), n)) memset(part.data(), 0, n);
        }
        const uint8_t* slot = &part[size_t(i % some) * g_slot];
        uint64_t section;
        memcpy(&section, slot, 8);
        if (!section) {
            if (!g_areas.empty()) g_areas.erase(i);
            continue;
        }
        const auto known = g_areas.find(i);
        if (known != g_areas.end() && known->second.section == section) {   // the same as last time: only looked into when it is near
            sections++;
            if (!close_by(known->second)) continue;
        }
        struct { uint64_t vt, list; uint32_t count, slot; } h;
        if (!rd(section, &h, sizeof(h)) || !h.count || h.count > 5000) continue;
        if (g_ps5 ? h.vt < g_ps5->data || h.vt >= g_ps5->dataEnd : (h.slot & 0xFFFFFF) != i) continue;
        list.resize(h.count);
        if (!rd(h.list, list.data(), h.count * 8)) continue;
        if (known == g_areas.end() || known->second.section != section) sections++;
        read++;
        uint16_t state;
        memcpy(&state, slot + 0x26, 2);
        marked += (state & 0x7F8) != 0;
        Area area{section, {1e9f, 1e9f}, {-1e9f, -1e9f}};
        bool whole = true;   // all of it could be read
        breathe();
        for (size_t at = 0; at < list.size(); at++) {
            if (at % 64 == 63) breathe();
            const uint64_t e = list[at];
            uint8_t raw[0x90];   // the start of an entity
            uint64_t kind = 0, model = 0;
            Placed p{};
            if (!rd(e, raw, sizeof(raw))) {
                whole = false;
                continue;
            }
            memcpy(&kind, raw, 8), memcpy(&model, raw + 0x20, 8), memcpy(&p.parent, raw + 0x80, 8);
            if (kind != building && kind != row) continue;
            auto m = models.find(model);
            if (m == models.end()) {
                Model fresh{};
                if (!rd(model + 0x30, &fresh)) fresh.key = 0;
                m = models.emplace(model, fresh).first;
            }
            if (!m->second.key) {
                whole = false;
                continue;
            }
            const float* box = m->second.box;
            p.key = m->second.key;
            p.section = section, p.entity = e, p.slot = i;
            memcpy(p.box, box, 12), memcpy(p.box + 3, box + 4, 12);
            (kind == building ? singles : rowsSeen)++;
            if (kind == building) {
                float t[15];   // the three axes, 16 bytes each, then the place in its 32 m square
                int16_t square[2];
                memcpy(t, raw + 0x40, sizeof(t)), memcpy(square, raw + 0x7C, 4);
                for (int k = 0; k < 3; k++)
                    for (int j = 0; j < 3; j++) p.one[k * 4 + j] = t[j * 4 + k];
                p.one[3] = t[12] + 32.0f * square[0], p.one[7] = t[13] + 32.0f * square[1], p.one[11] = t[14];
                p.count = 1;
                extent(p.one, p.box, p.lo, p.hi);
            } else {
                struct { float lo[4], hi[4]; uint64_t def; } b;
                uint16_t count = 0;
                if (!rd(e + 0xF0, &b, sizeof(b)) || !rd(b.def, &kind, 8) || kind < rowsFrom || kind >= rowsTo || !rd(b.def + 0x90, &p.rows, 8) ||
                    !rd(b.def + 0x98, &count, 2)) {
                    whole = false;
                    continue;
                }
                if (!p.rows || !count) continue;
                p.def = b.def, p.count = count;
                memcpy(p.lo, b.lo, 12), memcpy(p.hi, b.hi, 12);
            }
            for (int k = 0; k < 2; k++) area.lo[k] = std::min(area.lo[k], p.lo[k]), area.hi[k] = std::max(area.hi[k], p.hi[k]);
            bool want = (p.lo[0] - reach < x && p.hi[0] + reach > x && p.lo[1] - reach < y && p.hi[1] + reach > y) ||
                        shared.count(e) || (p.parent && shared.count(p.parent));
            for (auto g = gone.equal_range(p.key); !want && g.first != g.second; ++g.first) want = same(g.first->second, p) || above(g.first->second, p);
            if (want) out->push_back(p);
        }
        if (whole) g_areas[i] = area;
        else g_areas.erase(i);
    }
    g_took = worked + ms() - began;
    static ULONGLONG minute;
    static uint32_t looks;
    static double cost;
    looks++, cost += g_took;
    if (g_ps5 && GetTickCount64() - minute > 60000) {
        if (minute) say("GTAmari: %llu looks at the map in a minute, %llu ms of work in all; %llu pieces gone, %llu drawn from further away", looks, (unsigned long long)cost, g_taken.size(), g_stretched.size());
        minute = GetTickCount64(), looks = 0, cost = 0;
    }
    static uint32_t told, reported;
    if (g_ps5 && reported < 12 && (!reported || sections > told * 2 || (told && !sections))) {   // the first time, and when it is suddenly a lot more, or nothing
        told = sections, reported++;
        say("GTAmari: %llu slots of %llu bytes; %llu sections, %llu of them read now", dims[1], dims[0], sections, read);
        say("GTAmari: in those %llu single pieces and %llu rows; %llu sections were marked", singles, rowsSeen, marked);
        say("GTAmari: %llu of them near; that took %llu ms of work", out->size(), (unsigned long long)g_took);
    }
}

double num(const char* json, const char* name, double none) {
    char want[32];
    snprintf(want, sizeof(want), "\"%s\":", name);
    const char* at = strstr(json, want);
    return at ? strtod(at + strlen(want), nullptr) : none;
}
uint64_t hex(const char* json, const char* name) {   // "name":"0x..."
    char want[32];
    snprintf(want, sizeof(want), "\"%s\":\"", name);
    const char* at = strstr(json, want);
    return at ? strtoull(at + strlen(want), nullptr, 16) : 0;
}

// Drawn now, itself or its stand-in, and not itself a coarse stand-in for something far away. A stand-in has the distance
// its details take over at. With a big ball the camera is so far away that many buildings are only there as stand-ins.
bool real(uint64_t entity) {
    uint64_t drawn = 0;
    uint16_t takes_over = 1;
    if (!rd(entity + 0x8A, &takes_over, 2) || takes_over) return false;
    for (int i = 0; i < 3 && entity; i++, entity = parentOf(entity))
        if (rd(entity + 0x28, &drawn, 8) && drawn) return true;
    return false;
}

// The answers on a PS5: a header, then the pieces. The mod's Lua side reads them with vh.mem_read (game.lua, "the fixed map").
struct Piece { uint64_t key, e; uint32_t i, n; float m[12], lo[3], hi[3]; };
static_assert(sizeof(Piece) == 96, "as game.lua reads it");
constexpr uint32_t kPieces = 96;   // about what 31,500 characters hold
struct Answer { uint32_t number, count; Piece pieces[kPieces]; };
Answer g_answers[2];   // gtamap_list, gtamap_whole
bool put(Answer* to, const Placed& p, uint32_t i, const float* m) {
    if (to->count == kPieces) return false;
    Piece& q = to->pieces[to->count++];
    q.key = p.key, q.e = p.entity, q.i = i, q.n = p.count;
    memcpy(q.m, m, sizeof(q.m)), memcpy(q.lo, p.box, sizeof(q.lo)), memcpy(q.hi, p.box + 3, sizeof(q.hi));
    return true;
}
void answer(const char* name, const Answer& a) {
    char s[96];
    snprintf(s, sizeof(s), "{\"at\":\"%llx\",\"number\":%u,\"count\":%u}", (unsigned long long)&a, a.number, a.count);
    eventEmit(name, s);
}

// Piece I of P at M, for a list; false when the list is full.
bool put(std::string* s, const Placed& p, uint32_t i, const float* m) {
    if (s->size() > 31500) return false;
    char b[512];
    snprintf(b, sizeof(b), "%s{\"key\":\"0x%llX\",\"e\":\"0x%llX\",\"i\":%u,\"n\":%u,\"m\":[%.4f,%.4f,%.4f,%.3f,%.4f,%.4f,%.4f,%.3f,%.4f,%.4f,%.4f,%.3f],"
             "\"lo\":[%.2f,%.2f,%.2f],\"hi\":[%.2f,%.2f,%.2f]}",
             s->back() == '[' ? "" : ",", (unsigned long long)p.key, (unsigned long long)p.entity, i, p.count, m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7],
             m[8], m[9], m[10], m[11], p.box[0], p.box[1], p.box[2], p.box[3], p.box[4], p.box[5]);
    *s += b;
    return true;
}

bool taken(uint64_t entity) {
    for (auto& t : g_taken) if (t.entity == entity) return true;
    return false;
}

// Asks for a new look at the map round here, and answers from the last one.
void onNear(const char*, const char* json, void*) {
    const float at[3] = {float(num(json, "x", 0)), float(num(json, "y", 0)), float(num(json, "z", 0))};
    const float r = float(num(json, "r", 30)), most = float(num(json, "most", 30)), least = float(num(json, "least", 0));
    g_at[0] = at[0], g_at[1] = at[1], g_reach = r + 40;
    char b[512];
    snprintf(b, sizeof(b), "{\"id\":%d,\"took\":%.1f,\"age\":%llu,\"all\":%zu,\"hidden\":%zu,\"far\":%zu,\"lost\":%d,\"back\":%d,\"whole\":%d,\"list\":[", int(num(json, "id", 0)), g_took,
             g_done ? GetTickCount64() - g_done : 0, g_placed.size(), g_taken.size(), g_stretched.size(), g_lost, g_back, g_whole);
    std::string s = b;
    std::vector<uint8_t> rows;
    struct Found { const Placed* p; uint32_t i; float m[12], away; };
    std::vector<Found> found;
    for (auto& p : g_placed) {
        bool off = std::max({p.box[3] - p.box[0], p.box[4] - p.box[1], p.box[5] - p.box[2]}) < least;
        for (int k = 0; k < 3; k++) off |= p.lo[k] - r > at[k] || p.hi[k] + r < at[k] || p.box[k + 3] - p.box[k] > most;
        if (off || taken(p.entity) || !real(p.entity)) continue;
        rows.resize(p.count * 0x40);
        if (!p.rows) memcpy(rows.data(), p.one, sizeof(p.one));
        else if (!rd(p.rows, rows.data(), rows.size())) continue;
        for (uint32_t i = 0; i < p.count; i++) {
            Found f{&p, i};
            float lo[3], hi[3];
            memcpy(f.m, &rows[i * 0x40], sizeof(f.m));
            extent(f.m, p.box, lo, hi);
            for (int k = 0; k < 3; k++) {
                const float d = std::max({lo[k] - at[k], at[k] - hi[k], 0.0f});
                f.away += d * d;
            }
            if (f.away <= r * r) found.push_back(f);
        }
    }
    std::sort(found.begin(), found.end(), [](const Found& a, const Found& b) { return a.away < b.away; });   // the answer holds only so many
    g_wanted = true;
    if (g_ps5) {
        Answer& a = g_answers[0];
        a.number++, a.count = 0;
        for (auto& f : found) if (!put(&a, *f.p, f.i, f.m)) break;
        static uint32_t most;
        if (a.count > most * 2) most = a.count, say("GTAmari: %llu pieces within reach, of %llu near", a.count, g_placed.size());
        return answer("gtamap_list", a);
    }
    for (auto& f : found) if (!put(&s, *f.p, f.i, f.m)) break;
    s += "]}";
    eventEmit("gtamap_list", s.c_str());
}

// Is it still what it was? The game lets sections go when you leave, and loads them again as they were made.
bool there(const Taken& t) {
    uint64_t slots = 0, section = 0, kind = 0, rows = 0, model = 0, key = 0;
    return rd(place(kStore, &Ps5::store) + 0x38, &slots, 8) && rd(slots + uint64_t(t.slot) * g_slot, &section, 8) && section == t.section &&
           rd(t.entity, &kind, 8) && kind == (t.rows ? place(kRow, &Ps5::row) : place(kBuilding, &Ps5::building)) && rd(t.entity + 0x20, &model, 8) &&
           rd(model + 0x60, &key, 8) && key == t.key && (!t.rows || (rd(t.def + 0x90, &rows, 8) && rows == t.rows));
}

void show(uint64_t entity, bool on) {
    if (g_ps5) {
        reinterpret_cast<void(PS5_ABI*)(uint64_t)>(g_ps5->enter)(g_ps5->lock);
        reinterpret_cast<void(PS5_ABI*)(uint64_t, bool, bool)>(g_ps5->setHidden)(entity, !on, true);
        reinterpret_cast<void(PS5_ABI*)(uint64_t)>(g_ps5->leave)(g_ps5->lock);
        return;
    }
    const uint64_t at = reinterpret_cast<uint64_t>(getGameBase()) + kSetHidden;
    if (memcmp(reinterpret_cast<void*>(at), kSetHiddenCode, sizeof(kSetHiddenCode)) == 0)
        reinterpret_cast<void (*)(uint64_t, bool, bool)>(at)(entity, !on, true);
}
bool hidden(uint64_t entity) {
    uint8_t flags = 0;
    return rd(entity + 0x94, &flags, 1) && flags & 0x80;
}
const Placed* placed(uint64_t entity);
void learn(Taken* t) {   // what its stand-in is, while it is there to ask
    const Placed* up = t->upKey ? nullptr : placed(parentOf(t->entity));
    if (up) t->upKey = up->key, memcpy(t->upLo, up->lo, 12), memcpy(t->upHi, up->hi, 12);
}
// Hides P. False when it isn't there any more, or hidden already.
bool take(const Placed& p) {
    Taken t{p.section, p.entity, p.def, p.rows, p.key, p.slot, {p.lo[0], p.lo[1], p.lo[2]}, {p.hi[0], p.hi[1], p.hi[2]}};
    if (taken(p.entity) || !there(t)) return false;
    learn(&t);
    static bool told;
    if (g_ps5 && !told) say("GTAmari: hiding the first piece");
    show(t.entity, false);
    if (g_ps5 && !told) told = true, say("GTAmari: hidden");
    g_taken.push_back(t);
    return true;
}

const Placed* placed(uint64_t entity) {
    for (auto& p : g_placed) if (p.entity == entity) return &p;
    return nullptr;
}

// The details of a stand-in, and so not itself, are drawn up to this far: the camera of the biggest ball is well within.
constexpr uint16_t kFar = 901;   // m
constexpr uint16_t kFarPs5 = 301;   // there the balls are smaller, and all those details cost it frames
uint16_t far_off() { return g_ps5 ? kFarPs5 : kFar; }
void stretch(uint64_t at) {
    uint16_t now = 0;
    if (!rd(at, &now, 2) || now >= far_off() || !now) return;
    const uint16_t to = far_off();
    if (WriteProcessMemory(GetCurrentProcess(), reinterpret_cast<void*>(at), &to, 2, nullptr)) g_stretched.push_back({at, now});
}

// From far away the game draws a stand-in for a building, for that one and its neighbours another, and so on, up to four.
// Each goes when all it stands for is gone. While some of it is left, its details are drawn from further away instead.
// Also hides again what the game has loaded anew. Now and then, as stand-ins come and go with the place you are at.
void settle() {
    const uint32_t round = g_rounds;
    double began = ms();
    auto breathe = [&] {   // false: it is all back, stop
        if (ms() - began > kBudget) frame(), began = ms();
        return round == g_rounds;
    };
    std::unordered_multimap<uint64_t, const Placed*> keys;
    for (auto& p : g_placed) keys.emplace(p.key, &p);
    for (auto& t : g_taken) if (!there(t)) t.section = t.entity = 0;   // the game may have something else there by now
    for (size_t i = 0; i < g_taken.size(); i++) {
        if (!there(g_taken[i])) {
            for (auto k = keys.equal_range(g_taken[i].key); k.first != k.second; ++k.first) {
                const Placed& p = *k.first->second;
                Taken t = g_taken[i];
                t.section = p.section, t.entity = p.entity, t.def = p.def, t.rows = p.rows, t.slot = p.slot;
                if (!same(t, p) || taken(p.entity) || !there(t)) continue;
                show(t.entity, false);
                g_taken[i] = t;
                break;
            }
        } else if (!hidden(g_taken[i].entity)) show(g_taken[i].entity, false);   // loaded anew in the same memory
        if (!breathe()) return;
    }
    for (int level = 0; level < 6; level++) {
        std::unordered_map<uint64_t, int> gone;   // of each stand-in: how many of its details
        for (size_t i = 0; i < g_taken.size(); i++) {
            uint64_t up = 0;
            if (there(g_taken[i])) learn(&g_taken[i]), up = parentOf(g_taken[i].entity);
            else for (auto k = keys.equal_range(g_taken[i].upKey); g_taken[i].upKey && k.first != k.second; ++k.first)
                if (above(g_taken[i], *k.first->second)) { up = k.first->second->entity; break; }
            if (up) gone[up]++;
            if (!breathe()) return;
        }
        bool more = false;
        std::unordered_map<uint64_t, bool> part;
        for (auto& g : gone) {
            uint16_t children = 0;
            if (taken(g.first) || !rd(g.first + 0x8C, &children, 2) || !children) continue;
            const Placed* p = placed(g.first);
            if (g.second < children) part[g.first] = true;
            else if (p && take(*p)) more = true;
            if (!breathe()) return;
        }
        if (more) continue;
        for (auto& p : g_placed) {
            if (part.count(p.entity)) stretch(p.entity + 0x8A);
            if (p.parent && part.count(p.parent)) stretch(p.entity + 0x88);
        }
        int lost = 0, back = 0, whole = 0;
        for (size_t i = 0; i < g_taken.size(); i++) {
            const Taken t = g_taken[i];
            lost += !there(t);
            for (auto k = keys.equal_range(t.key); k.first != k.second; ++k.first)
                if (same(t, *k.first->second) && !hidden(k.first->second->entity) && !take(*k.first->second)) back++;   // some stand there twice
            if (!breathe()) return;
        }
        for (auto& g : gone) {
            uint16_t children = 0;
            whole += !hidden(g.first) && rd(g.first + 0x8C, &children, 2) && g.second >= children;
        }
        g_lost = lost, g_back = back, g_whole = whole;
        break;
    }
}

void onTake(const char*, const char* json, void*) {
    const Placed* p = placed(hex(json, "e"));
    if (!p || !take(*p)) return;
    // Its own stand-ins would show up in its place. Those it shares: settle().
    uint16_t children = 0;
    for (uint64_t up = p->parent; up && rd(up + 0x8C, &children, 2) && children == 1 && (p = placed(up)) && take(*p);) up = p->parent;
}

void onRow(const char*, const char* json, void*) {
    const Placed* p = placed(hex(json, "e"));
    std::vector<uint8_t> rows(p ? p->count * 0x40 : 0);
    if (!p || !p->rows || !rd(p->rows, rows.data(), rows.size())) return;
    std::string s = "{\"list\":[";
    float m[12];
    if (g_ps5) {
        Answer& a = g_answers[1];
        a.number++, a.count = 0;
        for (uint32_t i = 0; i < p->count; i++) {
            memcpy(m, &rows[i * 0x40], sizeof(m));
            if (!put(&a, *p, i, m)) return;
        }
        return answer("gtamap_whole", a);
    }
    for (uint32_t i = 0; i < p->count; i++) {
        memcpy(m, &rows[i * 0x40], sizeof(m));
        if (!put(&s, *p, i, m)) return;
    }
    eventEmit("gtamap_whole", (s + "]}").c_str());
}

void onSize(const char*, const char* json, void*) {
    const double s = num(json, "size", 1);
    g_size = s >= 1 && s <= 60 ? float(s) : 1;
    if (g_size == 1) g_reset = GetTickCount64() + kAfter;
}

void onBall(const char*, const char* json, void*) {
    const double s = num(json, "size", 1);
    g_ball.a = hex(json, "a"), g_ball.b = hex(json, "b");
    g_round = s >= 0.1 && s <= 400 ? float(s) : 1;
    g_round_told = 0;
}

void onBack(const char*, const char*, void*) {
    if (g_ps5 && !g_taken.empty()) say("GTAmari: showing %llu pieces again; %llu had gone", g_taken.size(), g_lost);
    for (auto& t : g_taken) {
        if (!there(t)) continue;
        show(t.entity, true);
    }
    g_taken.clear();
    for (auto& d : g_stretched) {
        uint16_t now = 0;
        if (rd(d.at, &now, 2) && now == far_off()) WriteProcessMemory(GetCurrentProcess(), reinterpret_cast<void*>(d.at), &d.was, 2, nullptr);
    }
    g_stretched.clear();
    g_rounds++;
}

// Copies. The game takes some frames to make one, and vh.spawn_object holds up all of Lua until then: the ball and the
// camera stood still. This is a script of its own, so nothing waits for it.
struct Make { int id; uint64_t key; Vector3 at; };
std::vector<Make> g_makes;
std::vector<int> g_drops;
void onMake(const char*, const char* json, void*) {
    Make m{int(num(json, "id", 0)), hex(json, "key"), {}};
    m.at.x = float(num(json, "x", 0)), m.at.y = float(num(json, "y", 0)), m.at.z = float(num(json, "z", 0));
    g_makes.push_back(m);
}
void onDrop(const char*, const char* json, void*) { g_drops.push_back(int(num(json, "id", 0))); }
bool dropped(int id) {
    const auto it = std::find(g_drops.begin(), g_drops.end(), id);
    if (it == g_drops.end()) return false;
    g_drops.erase(it);
    return true;
}
constexpr uint64_t kFreeze = 0x294E68AB82610485, kCollide = 0xF6BAC47309907DF6, kDelete = 0x42E65B68B32C7387;
void makeCopies() {
    for (;; scriptWait(0)) {
        if (g_makes.empty()) {
            g_drops.clear();
            continue;
        }
        const Make m = g_makes.front();
        g_makes.erase(g_makes.begin());
        if (dropped(m.id)) continue;
        alignas(16) Entity e{};
        const bool made = spawnObject(m.key, m.at, &e) && e.valid();
        if (made) {
            vh::invoke<void>(kFreeze, e, true);
            vh::invoke<void>(kCollide, e, false, false, false);
            if (dropped(m.id)) {
                vh::invoke<void>(kDelete, &e);
                continue;
            }
        }
        char s[96];
        snprintf(s, sizeof(s), "{\"id\":%d,\"a\":\"%llx\",\"b\":\"%llx\"}", m.id, (unsigned long long)(made ? e.a : 0), (unsigned long long)(made ? e.b : 0));
        for (int tries = 0; !eventEmit("gtamap_made", s) && tries < 60; tries++) scriptWait(0);   // too many events wait
    }
}

void onEvent(const char* name, const char* json, void* ctx) {
    if (strncmp(name, "gtamap_", 7)) return;
    static const struct { const char* name; VhEventHandler f; } kAll[] = {
        {"gtamap_near", onNear},
        {"gtamap_row", onRow},
        {"gtamap_take", onTake},
        {"gtamap_back", onBack},
        {"gtamap_make", onMake},
        {"gtamap_drop", onDrop},
        {"gtamap_size", onSize},
        {"gtamap_ball", onBall},
    };
    for (auto& e : kAll) if (!strcmp(e.name, name)) return e.f(name, json, ctx);
}

// Without the Lua side nothing answers the hotkey, not even with an error. Most often its folder was put beside this
// file instead of in scripts\\. The log says so, and so does the screen when Page Down is pressed.
bool luaMissing(HMODULE self) {
    wchar_t path[MAX_PATH];
    const DWORD n = GetModuleFileNameW(self, path, MAX_PATH);
    if (!n || n >= MAX_PATH) return false;
    std::wstring dir(path, n);
    dir.resize(dir.find_last_of(L'\\') + 1);
    if (GetFileAttributesW((dir + L"scripts\\gtamari\\main.lua").c_str()) != INVALID_FILE_ATTRIBUTES) return false;
    logLine("GTAmari can't start: there is no scripts\\gtamari\\main.lua in the mods folder. "
            "Move the gtamari folder into the scripts folder, or drop the zip on ViceHook's install.bat");
    return true;
}
void sayMissing() {
    static bool held;
    const bool down = GetAsyncKeyState(VK_NEXT) & 0x8000;
    if (down && !held) showNotification("GTAmari can't start: its folder has to be mods\\scripts\\gtamari");
    held = down;
}

}  // namespace

BOOL APIENTRY DllMain(HMODULE module, DWORD why, void*) {
    static HMODULE self;
    if (why == DLL_PROCESS_ATTACH) {
        self = module;
        scriptRegister(module, [] {
            eventSubscribe(self, "*", onEvent, nullptr);   // one for all: VIModLoader has 8 of them for all plugins and mods
            ps5_look();
            const bool missing = !g_ps5 && luaMissing(self);
            for (;; frame()) {
                if (missing) sayMissing();
                if (!g_wanted) continue;
                g_wanted = false;
                ps5_look();
                static std::vector<Placed> found;   // static: a fiber that is ended doesn't unwind
                found.clear();
                index(g_at[0], g_at[1], g_reach, &found);
                g_placed.swap(found);
                g_done = GetTickCount64();
                if (!g_taken.empty()) settle();
            }
        });
        scriptRegisterAdditionalThread(module, makeCopies);
    } else if (why == DLL_PROCESS_DETACH) {
        scriptUnregister(module);
        undress();
    }
    return TRUE;
}
