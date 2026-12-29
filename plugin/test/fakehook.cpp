// A ViceHook.dll for this folder: as much of it as GTAmariMap.asi uses, with VIModLoader's limits on a PS5: events of
// 255 characters, 16 of them waiting, 8 listeners. Scripts are fibers, and one tick() is a frame.
#define NOMINMAX
#include <windows.h>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>
#define OUT extern "C" __declspec(dllexport)
struct V3 { float x, y, z, w; };
struct Ent { uint64_t a, b; };
typedef void (*Handler)(const char*, const char*, void*);
struct Sub { std::string name; Handler f; void* ctx; };
struct Ev { std::string name, json; };
struct Script { void* fiber; ULONGLONG wake; void (*main)(); };
static std::vector<Sub> subs;
static std::vector<Ev> queue_, seen;
static std::vector<Script> scripts;
static std::vector<std::string> logs;
static void* home;
static int running = -1, refused = 0, spawns = 0, deleted = 0;
static uint64_t id, args[16], ret[4];
static int nargs;
static Ent player;
static uint8_t* base;
static void WINAPI run(void* p) { scripts[size_t(p)].main(); for (;;) SwitchToFiber(home); }
OUT void scriptRegister(HMODULE, void (*f)()) { scripts.push_back({nullptr, 0, f}); scripts.back().fiber = CreateFiber(512 << 10, run, (void*)(scripts.size() - 1)); }
OUT void scriptRegisterAdditionalThread(HMODULE m, void (*f)()) { scriptRegister(m, f); }
OUT void scriptUnregister(HMODULE) {}
OUT void scriptWait(DWORD ms) { if (running < 0) { puts("scriptWait outside a script"); ExitProcess(3); } scripts[running].wake = GetTickCount64() + ms; SwitchToFiber(home); }
OUT int eventSubscribe(HMODULE, const char* n, Handler f, void* ctx) { if (subs.size() == 8) return 0; subs.push_back({n, f, ctx}); return int(subs.size()); }
OUT BOOL eventUnsubscribe(int) { return TRUE; }
OUT BOOL eventEmit(const char* n, const char* j) {
    if (!j) j = "null";
    if (strlen(j) >= 256 || queue_.size() >= 16) return refused++, FALSE;
    queue_.push_back({n, j});
    return TRUE;
}
OUT void nativeInit(uint64_t i) { id = i, nargs = 0; }
OUT void nativePush64(uint64_t v) { args[nargs++ & 15] = v; }
OUT uint64_t* nativeCall() {
    memset(ret, 0, sizeof(ret));
    if (id == 0x6471F11FF69D8A77) ret[0] = player.a, ret[1] = player.b;
    if (id == 0x42E65B68B32C7387) deleted++;
    return ret;
}
OUT BOOL spawnObject(uint64_t, V3, Ent* out) { scriptWait(0); spawns++; *out = {0x1000ull + spawns, 7}; return TRUE; }
OUT void logLine(const char* s) { logs.push_back(s); }
OUT int showNotification(const char*) { return 0; }
OUT void* getGameBase() { return base; }
// for the test
OUT void t_base(void* b) { base = (uint8_t*)b; }
OUT void t_player(uint64_t a, uint64_t b) { player = {a, b}; }
OUT void t_tick() {
    if (!home) home = ConvertThreadToFiber(nullptr);
    std::vector<Ev> now;
    now.swap(queue_);
    for (auto& e : now) {
        seen.push_back(e);
        for (auto& s : subs) if (s.name == "*" || s.name == e.name) s.f(e.name.c_str(), e.json.c_str(), s.ctx);
    }
    for (running = 0; running < int(scripts.size()); running++) if (GetTickCount64() >= scripts[running].wake) SwitchToFiber(scripts[running].fiber);
    running = -1;
}
OUT int t_seen(const char* n, char* last, int room) {   // how many of N since the last t_forget, and the last one's text
    int c = 0;
    for (auto& e : seen) if (e.name == n) c++, snprintf(last, room, "%s", e.json.c_str());
    return c;
}
OUT void t_forget() { seen.clear(); }
OUT int t_count(int what) { return what == 0 ? refused : what == 1 ? spawns : what == 2 ? deleted : what == 3 ? int(subs.size()) : int(logs.size()); }
OUT const char* t_log(int i) { return logs[i].c_str(); }
