// luau-host FILE [ARG]...: runs a Luau module and calls the function it returns with (raw, args).
//
// `raw` has the functions of the host interface (host.luau gives them types). Nothing else reaches the
// system: a module has the libraries table, string, math, bit32, buffer, utf8 and `require` of files
// beside it, so what it was not given it cannot do.

#include "lua.h"
#include "luacode.h"
#include "lualib.h"

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <climits>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <dirent.h>
#include <fcntl.h>
#include <fstream>
#include <map>
#include <memory>
#include <mutex>
#include <regex.h>
#include <spawn.h>
#include <sstream>
#include <stdexcept>
#include <string>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <thread>
#include <unistd.h>
#include <vector>

extern char** environ;
using std::string;
using std::vector;

[[noreturn]] static void fail(const string& what) { throw std::runtime_error(what); }
[[noreturn]] static void failErrno(const string& what) { fail(what + ": " + strerror(errno)); }

// a string that Lua made: with its NULs
static string str(lua_State* L, int i) {
    size_t n;
    const char* s = luaL_checklstring(L, i, &n);
    return string(s, n);
}
static string path(lua_State* L, int i) {
    string s = str(L, i);
    if (s.empty() || s.find('\0') != string::npos) luaL_error(L, "empty path, or one with a NUL");
    return s;
}
static void push(lua_State* L, const string& s) { lua_pushlstring(L, s.data(), s.size()); }
static vector<string> strings(lua_State* L, int i) {
    luaL_checktype(L, i, LUA_TTABLE);
    vector<string> out;
    for (int k = 1, n = lua_objlen(L, i); k <= n; k++) {
        lua_rawgeti(L, i, k);
        if (!lua_isstring(L, -1)) luaL_error(L, "item %d of the list is a %s, want a string", k, luaL_typename(L, -1));
        out.push_back(str(L, -1));
        lua_pop(L, 1);
    }
    return out;
}

// Luau unwinds with C++ exceptions, but only its own: ours becomes a Lua error with its text
template<int (*F)(lua_State*)> static int safe(lua_State* L) {
    string msg;
    try {
        return F(L);
    } catch (const std::runtime_error& e) {
        msg = e.what();
    }
    luaL_error(L, "%s", msg.c_str());
}

// --- files

static string slurp(const string& p, size_t limit = SIZE_MAX) {
    int fd = open(p.c_str(), O_RDONLY | O_CLOEXEC);
    if (fd < 0) failErrno("read " + p);
    string out;
    char buf[1 << 16];
    ssize_t n = 1;
    while (out.size() < limit && (n = read(fd, buf, std::min(sizeof buf, limit - out.size()))) > 0) out.append(buf, n);
    int e = errno;
    close(fd);
    if (n < 0) { errno = e; failErrno("read " + p); }
    return out;
}

static void spill(const string& p, const string& data, mode_t mode = 0644) {
    int fd = open(p.c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, mode);
    if (fd < 0) failErrno("write " + p);
    for (size_t at = 0; at < data.size();) {
        ssize_t n = write(fd, data.data() + at, data.size() - at);
        if (n < 0) { int e = errno; close(fd); errno = e; failErrno("write " + p); }
        at += n;
    }
    if (close(fd)) failErrno("write " + p);
}

struct Entry { string path, rel, target; struct stat st; };

static Entry entry(const string& p, const string& rel, bool follow = false) {
    Entry e{p, rel, "", {}};
    if ((follow ? stat : lstat)(p.c_str(), &e.st)) failErrno("stat " + p);
    if (S_ISLNK(e.st.st_mode)) {
        char buf[PATH_MAX];
        ssize_t n = readlink(p.c_str(), buf, sizeof buf);
        if (n < 0) failErrno("readlink " + p);
        e.target.assign(buf, n);
    }
    return e;
}

static vector<string> names(const string& dir) {
    DIR* d = opendir(dir.c_str());
    if (!d) failErrno("walk " + dir);
    vector<string> out;
    errno = 0;
    while (dirent* e = readdir(d)) {
        string n = e->d_name;
        if (n != "." && n != "..") out.push_back(n);
    }
    int e = errno;
    closedir(d);
    if (e) { errno = e; failErrno("walk " + dir); }
    std::sort(out.begin(), out.end());
    return out;
}

static void walk(const string& dir, const string& rel, int depth, vector<Entry>& out) {
    for (auto& n : names(dir)) {
        out.push_back(entry(dir + "/" + n, rel + n));
        if (S_ISDIR(out.back().st.st_mode) && depth != 1) walk(dir + "/" + n, rel + n + "/", depth - 1, out);
    }
}

static void pushEntry(lua_State* L, const Entry& e) {
    lua_createtable(L, 0, 7);
    auto set = [&](const char* k, const string& v) { push(L, v); lua_setfield(L, -2, k); };
    auto num = [&](const char* k, double v) { lua_pushnumber(L, v); lua_setfield(L, -2, k); };
    mode_t m = e.st.st_mode;
    set("path", e.path);
    set("rel", e.rel);
    set("kind", S_ISREG(m) ? "file" : S_ISDIR(m) ? "dir" : S_ISLNK(m) ? "link" : "other");
    set("target", e.target);
    num("size", e.st.st_size);
    num("mode", m & 07777);
    num("mtime", e.st.st_mtime);
}

static int hWalk(lua_State* L) {
    string dir = path(L, 1);
    vector<Entry> out;
    walk(dir, "", luaL_optinteger(L, 2, 0), out);
    lua_createtable(L, out.size(), 0);
    for (size_t i = 0; i < out.size(); i++) { pushEntry(L, out[i]); lua_rawseti(L, -2, i + 1); }
    return 1;
}

static int hStat(lua_State* L) {
    string p = path(L, 1);
    bool follow = luaL_optboolean(L, 2, 0);
    struct stat st;
    if ((follow ? stat : lstat)(p.c_str(), &st)) {
        if (errno == ENOENT || errno == ENOTDIR) return 0;
        failErrno("stat " + p);
    }
    pushEntry(L, entry(p, p, follow));
    return 1;
}

static int hRead(lua_State* L) { push(L, slurp(path(L, 1))); return 1; }
static int hReadStart(lua_State* L) { push(L, slurp(path(L, 1), luaL_checkinteger(L, 2))); return 1; }

static int hWrite(lua_State* L) {
    string p = path(L, 1), data = str(L, 2);
    struct stat st;
    if (!stat(p.c_str(), &st) && S_ISREG(st.st_mode) && !(st.st_mode & S_IWUSR) && chmod(p.c_str(), (st.st_mode & 07777) | S_IWUSR))
        failErrno("write " + p);
    spill(p, data);
    return 0;
}

static void makeDirs(const string& p) {
    for (size_t at = 1; at != string::npos;) {
        at = p.find('/', at);
        string part = p.substr(0, at);
        if (at != string::npos) at++;
        if (mkdir(part.c_str(), 0755) && errno != EEXIST) failErrno("mkdir " + part);
    }
    struct stat st;
    if (stat(p.c_str(), &st) || !S_ISDIR(st.st_mode)) fail("mkdir " + p + ": not a directory");
}
static int hMkdir(lua_State* L) { makeDirs(path(L, 1)); return 0; }

static bool isDir(const string& p) { struct stat st; return !stat(p.c_str(), &st) && S_ISDIR(st.st_mode); }
static string base(string p) {
    while (p.size() > 1 && p.back() == '/') p.pop_back();
    return p.substr(p.rfind('/') + 1);
}
// as cp, mv: into a directory that is there
static string into(const string& from, const string& to) { return isDir(to) ? to + "/" + base(from) : to; }

static void copyTree(const string& from, const string& to, bool follow) {
    Entry e = entry(from, "", follow);
    mode_t m = e.st.st_mode;
    if (S_ISLNK(m)) {
        unlink(to.c_str());
        if (symlink(e.target.c_str(), to.c_str())) failErrno("copy " + to);
    } else if (S_ISDIR(m)) {
        if (mkdir(to.c_str(), 0755) && errno != EEXIST) failErrno("copy " + to);
        for (auto& n : names(from)) copyTree(from + "/" + n, to + "/" + n, follow);
        if (chmod(to.c_str(), m & 07777)) failErrno("copy " + to);
    } else if (S_ISREG(m)) {
        spill(to, slurp(from), m & 0777);
        if (chmod(to.c_str(), m & 0777)) failErrno("copy " + to);
    } else {
        fail("copy " + from + ": no file, folder or link");
    }
}
static int hCopy(lua_State* L) {
    string from = path(L, 1), to = path(L, 2), links = lua_isnoneornil(L, 3) ? "keep" : str(L, 3);
    if (links != "keep" && links != "follow") fail("copy: links = " + links);
    copyTree(from, into(from, to), links == "follow");
    return 0;
}

static void removeTree(const string& p) {
    struct stat st;
    if (lstat(p.c_str(), &st)) {
        if (errno == ENOENT) return;
        failErrno("remove " + p);
    }
    if (S_ISDIR(st.st_mode)) {
        if ((st.st_mode & 0700) != 0700 && chmod(p.c_str(), 0700)) failErrno("remove " + p);
        for (auto& n : names(p)) removeTree(p + "/" + n);
        if (rmdir(p.c_str())) failErrno("remove " + p);
    } else if (unlink(p.c_str())) {
        failErrno("remove " + p);
    }
}
static int hRemove(lua_State* L) { removeTree(path(L, 1)); return 0; }

static int hMove(lua_State* L) {
    string from = path(L, 1), to = into(from, path(L, 2));
    if (!rename(from.c_str(), to.c_str())) return 0;
    if (errno != EXDEV) failErrno("move " + from + " to " + to);
    copyTree(from, to, false);
    removeTree(from);
    return 0;
}

static int hLink(lua_State* L) {
    string target = path(L, 1), p = path(L, 2);
    if (unlink(p.c_str()) && errno != ENOENT) failErrno("link " + p);
    if (symlink(target.c_str(), p.c_str())) failErrno("link " + p);
    return 0;
}

static int hRealPath(lua_State* L) {
    string p = path(L, 1);
    std::unique_ptr<char, void (*)(void*)> r(realpath(p.c_str(), nullptr), free);
    if (!r) failErrno("real_path " + p);
    push(L, r.get());
    return 1;
}

// "u+w", "a-w", "u+rwX"
static mode_t changed(mode_t old, bool dir, const string& change) {
    size_t op = change.find_first_of("+-");
    if (op == string::npos || op == 0 || op + 1 == change.size()) fail("set_mode: " + change);
    mode_t who = 0, bits = 0;
    for (char c : change.substr(0, op)) who |= c == 'u' ? 0700 : c == 'g' ? 0070 : c == 'o' ? 0007 : c == 'a' ? 0777 : (fail("set_mode: " + change), 0);
    for (char c : change.substr(op + 1))
        bits |= c == 'r' ? 0444 : c == 'w' ? 0222 : c == 'x' ? 0111 : c == 'X' ? (dir || old & 0111 ? 0111 : 0) : (fail("set_mode: " + change), 0);
    return change[op] == '+' ? old | (who & bits) : old & ~(who & bits);
}
static void setMode(const string& p, const string& change, bool recursive) {
    Entry e = entry(p, "");
    if (S_ISLNK(e.st.st_mode)) {
        if (recursive) return;
        if (stat(p.c_str(), &e.st)) failErrno("set_mode " + p);
    }
    mode_t old = e.st.st_mode & 07777, now = changed(old, S_ISDIR(e.st.st_mode), change);
    if (now != old && chmod(p.c_str(), now)) failErrno("set_mode " + p);
    if (recursive && S_ISDIR(e.st.st_mode))
        for (auto& n : names(p)) setMode(p + "/" + n, change, true);
}
static int hSetMode(lua_State* L) {
    string change = str(L, 2);
    for (auto& p : strings(L, 1)) setMode(p, change, luaL_optboolean(L, 3, 0));
    return 0;
}

// * and ? stay in one folder, ** is any depth
static bool globMatch(const char* p, const char* s) {
    if (!*p) return !*s;
    if (p[0] == '*' && p[1] == '*') {
        const char* rest = p + 2;
        if (*rest == '/' && globMatch(rest + 1, s)) return true;
        for (;; s++) {
            if (globMatch(rest, s)) return true;
            if (!*s) return false;
        }
    }
    if (*p == '*') {
        for (;; s++) {
            if (globMatch(p + 1, s)) return true;
            if (!*s || *s == '/') return false;
        }
    }
    return *s && (*p == '?' ? *s != '/' : *p == *s) && globMatch(p + 1, s + 1);
}
// files(pattern, "dir"?): all but folders, or only folders
static int hFiles(lua_State* L) {
    bool dirs = !lua_isnoneornil(L, 2);
    if (dirs && str(L, 2) != "dir") fail("files: kind " + str(L, 2));
    string pattern = path(L, 1), root = pattern.substr(0, pattern.find_first_of("*?"));
    size_t cut = root.rfind('/');
    root = cut == string::npos ? "." : cut ? root.substr(0, cut) : "/";
    bool bare = cut == string::npos;
    vector<string> hits;
    struct stat st;
    if (pattern.find_first_of("*?") == string::npos) {
        if (!lstat(pattern.c_str(), &st) && S_ISDIR(st.st_mode) == dirs) hits.push_back(pattern);
    } else if (isDir(root)) {
        vector<Entry> all;
        walk(root, "", pattern.find("**") != string::npos ? 0 : 1 + std::count(pattern.begin() + root.size() + !bare, pattern.end(), '/'), all);
        for (auto& e : all) {
            string p = bare ? e.rel : e.path;
            if (S_ISDIR(e.st.st_mode) == dirs && globMatch(pattern.c_str(), p.c_str())) hits.push_back(p);
        }
    }
    std::sort(hits.begin(), hits.end());
    lua_createtable(L, hits.size(), 0);
    for (size_t i = 0; i < hits.size(); i++) { push(L, hits[i]); lua_rawseti(L, -2, i + 1); }
    return 1;
}

// f(i) for each i on some threads. The first error in the order of the items is the error of all
template<class F> static void parallel(size_t n, unsigned jobs, F f) {
    vector<string> errors(n);
    std::atomic<size_t> next{0};
    auto work = [&] {
        for (size_t i; (i = next++) < n;)
            try { f(i); } catch (const std::runtime_error& e) { errors[i] = *e.what() ? e.what() : "failed"; }
    };
    vector<std::thread> ts;
    for (unsigned t = 1; t < std::min<size_t>(std::max(jobs, 1u), n); t++) ts.emplace_back(work);
    work();
    for (auto& t : ts) t.join();
    for (auto& e : errors) if (!e.empty()) fail(e);
}

// search(files, text, pattern): one of them. pattern is a POSIX extended regexp, ^ and $ at each line
static int hSearch(lua_State* L) {
    vector<string> files = strings(L, 1);
    bool regexp = !lua_isnoneornil(L, 3);
    if (regexp == !lua_isnoneornil(L, 2)) fail("search: want text or pattern, one of them");
    string what = str(L, regexp ? 3 : 2);
    if (what.empty()) fail("search: empty text or pattern");
    regex_t re;
    if (regexp && regcomp(&re, what.c_str(), REG_EXTENDED | REG_NEWLINE | REG_NOSUB)) fail("search: bad pattern " + what);
    vector<char> hit(files.size());
    auto done = [&] { if (regexp) regfree(&re); };
    try {
        parallel(files.size(), std::thread::hardware_concurrency(), [&](size_t i) {
            string text = slurp(files[i]);
            if (regexp) {
                regmatch_t m{0, (regoff_t)text.size()};
                hit[i] = !regexec(&re, text.c_str(), 1, &m, REG_STARTEND);
            } else {
                hit[i] = memmem(text.data(), text.size(), what.data(), what.size()) != nullptr;
            }
        });
    } catch (...) { done(); throw; }
    done();
    lua_newtable(L);
    for (size_t i = 0, k = 0; i < files.size(); i++) if (hit[i]) { push(L, files[i]); lua_rawseti(L, -2, ++k); }
    return 1;
}

static string sha256(const string& in) {
    static const uint32_t K[64] = {0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2};
    uint32_t h[8] = {0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19};
    string s = in + '\x80';
    while (s.size() % 64 != 56) s += '\0';
    for (int i = 7; i >= 0; i--) s += char(uint64_t(in.size()) * 8 >> (i * 8));
    auto rot = [](uint32_t x, int n) { return x >> n | x << (32 - n); };
    for (size_t at = 0; at < s.size(); at += 64) {
        uint32_t w[64], v[8];
        for (int i = 0; i < 16; i++) w[i] = uint32_t(uint8_t(s[at + i * 4])) << 24 | uint8_t(s[at + i * 4 + 1]) << 16 | uint8_t(s[at + i * 4 + 2]) << 8 | uint8_t(s[at + i * 4 + 3]);
        for (int i = 16; i < 64; i++) w[i] = w[i - 16] + (rot(w[i - 15], 7) ^ rot(w[i - 15], 18) ^ w[i - 15] >> 3) + w[i - 7] + (rot(w[i - 2], 17) ^ rot(w[i - 2], 19) ^ w[i - 2] >> 10);
        std::copy(h, h + 8, v);
        for (int i = 0; i < 64; i++) {
            uint32_t a = v[7] + (rot(v[4], 6) ^ rot(v[4], 11) ^ rot(v[4], 25)) + ((v[4] & v[5]) ^ (~v[4] & v[6])) + K[i] + w[i];
            uint32_t b = (rot(v[0], 2) ^ rot(v[0], 13) ^ rot(v[0], 22)) + ((v[0] & v[1]) ^ (v[0] & v[2]) ^ (v[1] & v[2]));
            for (int j = 7; j > 0; j--) v[j] = v[j - 1];
            v[4] += a;
            v[0] = a + b;
        }
        for (int i = 0; i < 8; i++) h[i] += v[i];
    }
    char out[65];
    for (int i = 0; i < 8; i++) snprintf(out + i * 8, 9, "%08x", h[i]);
    return out;
}
static int hHashFile(lua_State* L) { push(L, sha256(slurp(path(L, 1)))); return 1; }

// --- programs

struct Result { int code = 0; string out, err; };
struct Call { vector<vector<string>> stages; string cwd; std::map<string, string> vars; string in; bool hasIn = false; };

static std::mutex logLock;
static void logLine(const string& s) {
    std::lock_guard<std::mutex> l(logLock);
    fwrite((s + "\n").data(), 1, s.size() + 1, stderr);
}
static string shown(const Call& c) {
    string out = "+ ";
    for (size_t i = 0; i < c.stages.size(); i++) {
        if (i) out += "| ";
        for (auto& w : c.stages[i]) {
            string v = w.substr(0, 200);
            out += (v.find_first_of(" '\"$|;*\n") == string::npos && !v.empty() ? v : "'" + v + "'") + " ";
        }
    }
    out.pop_back();
    return out;
}

static int memory(const string& data) {
    int fd = memfd_create("host", MFD_CLOEXEC);
    if (fd < 0) failErrno("memfd");
    for (size_t at = 0; at < data.size();) {
        ssize_t n = write(fd, data.data() + at, data.size() - at);
        if (n < 0) failErrno("memfd");
        at += n;
    }
    lseek(fd, 0, SEEK_SET);
    return fd;
}
static string drain(int fd) {
    lseek(fd, 0, SEEK_SET);
    string out;
    char buf[1 << 16];
    for (ssize_t n; (n = read(fd, buf, sizeof buf)) > 0;) out.append(buf, n);
    close(fd);
    return out;
}

// Runs the stages at once, output and errors into memory when asked. The code is that of the first stage
// that failed. A writer that SIGPIPE ended is no failure when the stages after it ended well
static Result execute(const Call& c, bool keepOut, bool keepErr) {
    vector<string> env;
    std::map<string, string> all;
    for (char** e = environ; *e; e++) {
        string s = *e;
        all[s.substr(0, s.find('='))] = s.substr(s.find('=') + 1);
    }
    for (auto& [k, v] : c.vars) all[k] = v;
    for (auto& [k, v] : all) env.push_back(k + "=" + v);
    vector<char*> envp;
    for (auto& e : env) envp.push_back(&e[0]);
    envp.push_back(nullptr);

    int in = c.hasIn ? memory(c.in) : open("/dev/null", O_RDONLY | O_CLOEXEC);
    int out = keepOut ? memory("") : -1, err = keepErr ? memory("") : -1;
    vector<pid_t> pids;
    vector<string> unstarted;
    for (size_t i = 0; i < c.stages.size(); i++) {
        int pipes[2] = {-1, -1};
        bool last = i + 1 == c.stages.size();
        if (!last && pipe2(pipes, O_CLOEXEC)) failErrno("pipe");
        posix_spawn_file_actions_t fa;
        posix_spawn_file_actions_init(&fa);
        posix_spawn_file_actions_adddup2(&fa, in, 0);
        if (!last) posix_spawn_file_actions_adddup2(&fa, pipes[1], 1);
        else if (keepOut) posix_spawn_file_actions_adddup2(&fa, out, 1);
        if (keepErr) posix_spawn_file_actions_adddup2(&fa, err, 2);
        if (!c.cwd.empty()) posix_spawn_file_actions_addchdir_np(&fa, c.cwd.c_str());
        vector<char*> argv;
        for (auto& w : c.stages[i]) argv.push_back(const_cast<char*>(w.c_str()));
        argv.push_back(nullptr);
        pid_t pid = 0;
        int e = posix_spawnp(&pid, argv[0], &fa, nullptr, argv.data(), envp.data());
        posix_spawn_file_actions_destroy(&fa);
        close(in);
        if (!last) close(pipes[1]);
        in = pipes[0];
        pids.push_back(e ? 0 : pid);
        unstarted.push_back(e ? strerror(e) : "");
    }
    vector<int> codes;
    for (pid_t p : pids) {
        int st = 127 << 8;
        while (p && waitpid(p, &st, 0) < 0 && errno == EINTR) {}
        codes.push_back(WIFSIGNALED(st) ? 128 + WTERMSIG(st) : WEXITSTATUS(st));
    }
    Result r;
    bool good = true;
    for (size_t i = codes.size(); i-- > 0;) {
        if (codes[i] == 128 + SIGPIPE && good && i + 1 < codes.size()) continue;
        if (codes[i]) { r.code = codes[i]; good = false; }
    }
    if (keepOut) r.out = drain(out);
    if (keepErr) r.err = drain(err);
    for (size_t i = 0; i < unstarted.size(); i++)
        if (!unstarted[i].empty()) r.err += c.stages[i][0] + ": " + unstarted[i] + "\n";
    return r;
}

// (stages, cwd?, vars?, stdin?)
static Call call(lua_State* L) {
    Call c;
    luaL_checktype(L, 1, LUA_TTABLE);
    for (int k = 1, n = lua_objlen(L, 1); k <= n; k++) {
        lua_rawgeti(L, 1, k);
        c.stages.push_back(strings(L, lua_gettop(L)));
        lua_pop(L, 1);
        if (c.stages.back().empty()) luaL_error(L, "a command without a program");
        for (auto& w : c.stages.back()) if (w.find('\0') != string::npos) luaL_error(L, "a NUL in an argument");
    }
    if (c.stages.empty()) luaL_error(L, "no command");
    if (!lua_isnoneornil(L, 2)) c.cwd = path(L, 2);
    if (!lua_isnoneornil(L, 3)) {
        lua_pushnil(L);
        while (lua_next(L, 3)) { c.vars[str(L, -2)] = str(L, -1); lua_pop(L, 1); }
    }
    if (!lua_isnoneornil(L, 4)) { c.in = str(L, 4); c.hasIn = true; }
    return c;
}
static string must(const Call& c, bool keepOut) {
    logLine(shown(c));
    Result r = execute(c, keepOut, false);
    if (r.code) fail(shown(c).substr(2) + ": exit code " + std::to_string(r.code) + (r.err.empty() ? "" : "\n" + r.err));
    while (!r.out.empty() && r.out.back() == '\n') r.out.pop_back();
    return r.out;
}
static int hRun(lua_State* L) { must(call(L), false); return 0; }
static int hOutput(lua_State* L) { push(L, must(call(L), true)); return 1; }
static int hTryRun(lua_State* L) {
    Result r = execute(call(L), true, true);
    lua_createtable(L, 0, 3);
    lua_pushinteger(L, r.code);
    lua_setfield(L, -2, "code");
    push(L, r.out);
    lua_setfield(L, -2, "out");
    push(L, r.err);
    lua_setfield(L, -2, "err");
    return 1;
}
// (list of stages, jobs): what each prints, in the order of the list
static int hOutputAll(lua_State* L) {
    luaL_checktype(L, 1, LUA_TTABLE);
    unsigned jobs = luaL_checkunsigned(L, 2);
    vector<Call> calls;
    for (int k = 1, n = lua_objlen(L, 1); k <= n; k++) {
        lua_State* T = lua_newthread(L);
        lua_rawgeti(L, 1, k);
        lua_xmove(L, T, 1);
        calls.push_back(call(T));
        lua_pop(L, 1);
    }
    vector<string> out(calls.size());
    parallel(calls.size(), jobs, [&](size_t i) { out[i] = must(calls[i], true); });
    lua_createtable(L, out.size(), 0);
    for (size_t i = 0; i < out.size(); i++) { push(L, out[i]); lua_rawseti(L, -2, i + 1); }
    return 1;
}
static int hWhich(lua_State* L) {
    string name = path(L, 1);
    std::stringstream dirs(getenv("PATH") ? getenv("PATH") : "");
    for (string d; std::getline(dirs, d, ':');)
        if (!d.empty() && !access((d + "/" + name).c_str(), X_OK) && !isDir(d + "/" + name)) { push(L, d + "/" + name); return 1; }
    return 0;
}
static int hLog(lua_State* L) { logLine(str(L, 1)); return 0; }

// --- JSON. A Lua table has no order and does not say if an empty one is a list, so an object carries the
// list of its keys in its metatable: `keys` gives it, and `object` makes one

static void objectMeta(lua_State* L) { // object, keys -> object
    lua_createtable(L, 0, 1);
    lua_insert(L, -2);
    lua_setfield(L, -2, "keys");
    lua_setmetatable(L, -2);
}

struct Json {
    lua_State* L;
    const string& s;
    size_t at = 0;
    [[noreturn]] void bad() { fail("json: error at byte " + std::to_string(at)); }
    void space() { while (at < s.size() && strchr(" \t\r\n", s[at])) at++; }
    bool take(char c) { space(); if (at < s.size() && s[at] == c) { at++; return true; } return false; }
    void word(const char* w) { if (s.compare(at, strlen(w), w)) bad(); at += strlen(w); }
    unsigned hex() {
        if (at + 4 > s.size()) bad();
        unsigned v = std::stoul(s.substr(at, 4), nullptr, 16);
        at += 4;
        return v;
    }
    string text() {
        if (!take('"')) bad();
        string o;
        for (;; at++) {
            if (at >= s.size()) bad();
            if (s[at] == '"') { at++; return o; }
            if (s[at] != '\\') { o += s[at]; continue; }
            char c = s[++at];
            if (c == 'u') {
                at++;
                unsigned u = hex();
                if (u >= 0xd800 && u < 0xdc00) { word("\\u"); u = 0x10000 + ((u - 0xd800) << 10) + (hex() - 0xdc00); }
                at--;
                if (u < 0x80) o += char(u);
                else if (u < 0x800) { o += char(0xc0 | u >> 6); o += char(0x80 | (u & 63)); }
                else if (u < 0x10000) { o += char(0xe0 | u >> 12); o += char(0x80 | (u >> 6 & 63)); o += char(0x80 | (u & 63)); }
                else { o += char(0xf0 | u >> 18); o += char(0x80 | (u >> 12 & 63)); o += char(0x80 | (u >> 6 & 63)); o += char(0x80 | (u & 63)); }
            } else {
                const char *from = "\"\\/bfnrt", *to = "\"\\/\b\f\n\r\t", *f = c ? strchr(from, c) : nullptr;
                if (!f) bad();
                o += to[f - from];
            }
        }
    }
    void value() {
        luaL_checkstack(L, 8, "json");
        space();
        if (at >= s.size()) bad();
        char c = s[at];
        if (c == '{') {
            at++;
            lua_newtable(L);
            lua_newtable(L);
            for (int n = 1; !take('}'); n++) {
                if (n > 1 && !take(',')) bad();
                push(L, text());
                if (!take(':')) bad();
                lua_pushvalue(L, -1);
                lua_rawseti(L, -3, n);
                value();
                lua_rawset(L, -4);
            }
            objectMeta(L);
        } else if (c == '[') {
            at++;
            lua_newtable(L);
            for (int n = 1; !take(']'); n++) {
                if (n > 1 && !take(',')) bad();
                value();
                lua_rawseti(L, -2, n);
            }
        } else if (c == '"') push(L, text());
        else if (c == 't') { word("true"); lua_pushboolean(L, 1); }
        else if (c == 'f') { word("false"); lua_pushboolean(L, 0); }
        else if (c == 'n') { word("null"); lua_pushnil(L); }
        else {
            const char* b = s.c_str() + at;
            char* e;
            double d = strtod(b, &e);
            if (e == b) bad();
            at += e - b;
            lua_pushnumber(L, d);
        }
    }
};
static int hFromJson(lua_State* L) {
    string s = str(L, 1);
    Json j{L, s};
    j.value();
    j.space();
    if (j.at != s.size()) j.bad();
    return 1;
}
static void quoted(string& o, const string& s) {
    o += '"';
    for (char c : s) {
        if (c == '"' || c == '\\') { o += '\\'; o += c; }
        else if (c == '\n') o += "\\n";
        else if (c == '\t') o += "\\t";
        else if (c == '\r') o += "\\r";
        else if ((unsigned char)c < 32) { char b[8]; snprintf(b, sizeof b, "\\u%04x", c); o += b; }
        else o += c;
    }
    o += '"';
}
static void encode(lua_State* L, int i, string& o, int indent, int level) {
    luaL_checkstack(L, 8, "json");
    if (i < 0) i = lua_gettop(L) + 1 + i;
    auto line = [&](int l) { if (indent) { o += '\n'; o.append(indent * l, ' '); } };
    switch (lua_type(L, i)) {
    case LUA_TNIL: o += "null"; return;
    case LUA_TBOOLEAN: o += lua_toboolean(L, i) ? "true" : "false"; return;
    case LUA_TSTRING: quoted(o, str(L, i)); return;
    case LUA_TNUMBER: {
        double d = lua_tonumber(L, i);
        if (!std::isfinite(d)) fail("json: not a finite number");
        char b[32];
        snprintf(b, sizeof b, d == std::floor(d) && std::fabs(d) < 1e15 ? "%.0f" : "%.17g", d);
        o += b;
        return;
    }
    case LUA_TTABLE: break;
    default: fail(string("json: cannot write a ") + luaL_typename(L, i));
    }
    bool object = lua_getmetatable(L, i);
    if (object) { lua_getfield(L, -1, "keys"); lua_remove(L, -2); }
    int keys = lua_gettop(L), n = lua_objlen(L, object ? keys : i), written = 0;
    if (!object) {
        lua_pushnil(L);
        for (int k = 0; lua_next(L, i); k++, lua_pop(L, 1))
            if (k >= n) fail("json: a table with names: make it with json.object");
    }
    o += object ? '{' : '[';
    for (int k = 1; k <= n; k++) {
        if (written++) o += ',';
        line(level + 1);
        lua_rawgeti(L, object ? keys : i, k);
        if (object) {
            quoted(o, str(L, -1));
            o += indent ? ": " : ":";
            lua_rawget(L, i);
        }
        encode(L, -1, o, indent, level + 1);
        lua_pop(L, 1);
    }
    if (n) line(level);
    o += object ? '}' : ']';
    if (object) lua_pop(L, 1);
}
static int hToJson(lua_State* L) {
    string o;
    encode(L, 1, o, luaL_optinteger(L, 2, 0), 0);
    push(L, o);
    return 1;
}
// object({{key, value}…}): a key that comes again keeps its place and gets the new value
static int hObject(lua_State* L) {
    luaL_checktype(L, 1, LUA_TTABLE);
    lua_newtable(L);
    lua_newtable(L);
    int obj = lua_gettop(L) - 1, keys = obj + 1, used = 0;
    for (int k = 1, n = lua_objlen(L, 1); k <= n; k++) {
        lua_rawgeti(L, 1, k);
        lua_rawgeti(L, -1, 1);
        luaL_checktype(L, -1, LUA_TSTRING);
        lua_pushvalue(L, -1);
        if (lua_rawget(L, obj) == LUA_TNIL) { lua_pushvalue(L, -2); lua_rawseti(L, keys, ++used); }
        lua_pop(L, 1);
        lua_rawgeti(L, -2, 2);
        lua_rawset(L, obj);
        lua_pop(L, 1);
    }
    objectMeta(L);
    return 1;
}
static int hKeys(lua_State* L) {
    luaL_checktype(L, 1, LUA_TTABLE);
    if (!lua_getmetatable(L, 1)) fail("json.keys: no object from JSON");
    lua_getfield(L, -1, "keys");
    return 1;
}

// --- modules

static int runText(lua_State* L, const string& file, const string& src) { // leaves what the text returns
    size_t n;
    lua_CompileOptions o = {};
    o.optimizationLevel = 1;
    o.debugLevel = 1;
    std::unique_ptr<char, void (*)(void*)> code(luau_compile(src.data(), src.size(), &o, &n), free);
    lua_State* T = lua_newthread(L);
    luaL_sandboxthread(T);
    if (luau_load(T, ("@" + file).c_str(), code.get(), n, 0)) fail(lua_tostring(T, -1));
    if (int st = lua_resume(T, L, 0)) fail(st == LUA_YIELD ? file + ": yields" : string(lua_tostring(T, -1)) + "\n" + lua_debugtrace(T));
    if (lua_gettop(T) != 1) fail(file + ": want one value from return");
    lua_xmove(T, L, 1);
    lua_remove(L, -2);
    return 1;
}
static int runFile(lua_State* L, const string& file) { return runText(L, file, slurp(file)); }
// load(file, text): what the text returns. `file` is its name in messages, and where `require` looks
static int hLoad(lua_State* L) { return runText(L, path(L, 1), str(L, 2)); }
// env(name): of this process, nil when not set
static int hEnv(lua_State* L) {
    const char* v = getenv(path(L, 1).c_str());
    if (!v) return 0;
    push(L, v);
    return 1;
}
static int hRequire(lua_State* L) {
    string name = path(L, 1);
    lua_Debug ar;
    if (name.compare(0, 2, "./") || name.find("..") != string::npos) fail("require " + name + ": want ./<name>");
    if (!lua_getinfo(L, 1, "s", &ar) || ar.source[0] != '@') fail("require: not from a file");
    string from = ar.source + 1, file = from.substr(0, from.rfind('/') + 1) + name.substr(2) + ".luau";
    lua_getfield(L, LUA_REGISTRYINDEX, "modules");
    push(L, file);
    if (lua_rawget(L, -2) != LUA_TNIL) {
        if (lua_isboolean(L, -1)) fail("require " + name + ": modules load each other");
        return 1;
    }
    lua_pop(L, 1);
    push(L, file);
    lua_pushboolean(L, 0);
    lua_rawset(L, -3);
    runFile(L, file);
    if (lua_istable(L, -1)) lua_setreadonly(L, -1, true);
    push(L, file);
    lua_pushvalue(L, -2);
    lua_rawset(L, -4);
    return 1;
}

int main(int argc, char** argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: luau-host FILE [ARG]...\n");
        return 2;
    }
    signal(SIGPIPE, SIG_DFL);
    lua_State* L = luaL_newstate();
    // luaL_openlibs without os, debug and coroutine
    for (lua_CFunction open : {luaopen_base, luaopen_table, luaopen_string, luaopen_math, luaopen_bit32, luaopen_buffer, luaopen_utf8}) {
        lua_pushcfunction(L, open, nullptr);
        lua_call(L, 0, 0);
    }
    lua_pushcfunction(L, safe<hRequire>, "require");
    lua_setglobal(L, "require");
    luaL_sandbox(L);
    lua_newtable(L);
    lua_setfield(L, LUA_REGISTRYINDEX, "modules");
    const luaL_Reg raw[] = {
        {"walk", safe<hWalk>}, {"stat", safe<hStat>}, {"read", safe<hRead>}, {"read_start", safe<hReadStart>},
        {"write", safe<hWrite>}, {"mkdir", safe<hMkdir>}, {"copy", safe<hCopy>}, {"move", safe<hMove>},
        {"remove", safe<hRemove>}, {"link", safe<hLink>}, {"real_path", safe<hRealPath>}, {"set_mode", safe<hSetMode>},
        {"files", safe<hFiles>}, {"search", safe<hSearch>}, {"hash_file", safe<hHashFile>}, {"run", safe<hRun>},
        {"output", safe<hOutput>}, {"try_run", safe<hTryRun>}, {"output_all", safe<hOutputAll>}, {"which", safe<hWhich>},
        {"log", safe<hLog>}, {"from_json", safe<hFromJson>}, {"to_json", safe<hToJson>}, {"object", safe<hObject>},
        {"keys", safe<hKeys>}, {"load", safe<hLoad>}, {"env", safe<hEnv>}, {nullptr, nullptr},
    };
    try {
        char* real = realpath(argv[1], nullptr);
        if (!real) failErrno(argv[1]);
        lua_State* T = lua_newthread(L);
        runFile(T, real);
        free(real);
        lua_newtable(T);
        for (const luaL_Reg* f = raw; f->name; f++) {
            lua_pushcfunction(T, f->func, f->name);
            lua_setfield(T, -2, f->name);
        }
        lua_newtable(T);
        for (int i = 2; i < argc; i++) { push(T, argv[i]); lua_rawseti(T, -2, i - 1); }
        if (int st = lua_resume(T, nullptr, 2)) {
            fprintf(stderr, "%sError: %s\n", lua_debugtrace(T), st == LUA_YIELD ? "yields" : lua_tostring(T, -1));
            return 1;
        }
    } catch (const std::exception& e) {
        fprintf(stderr, "Error: %s\n", e.what());
        return 1;
    }
    return 0;
}
