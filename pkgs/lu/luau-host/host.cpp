// luau-host FILE [ARG]...: runs a Luau module and calls the function it returns with (raw, args).
//
// Modules can only reach the system through the functions in `raw`, which builder/host.luau wraps in a typed
// interface. Otherwise they have the libraries table, string, math, bit32, buffer and utf8, and `require` for
// relative paths and for @builder, the directory of FILE

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <sstream>
#include <string>
#include <thread>
#include <tuple>
#include <type_traits>
#include <utility>
#include <vector>

#include "lua.h"
#include "luacode.h"
#include "lualib.h"
#include "system.h"

// --- Between C++ and Lua. bind<f> makes a Lua function out of a C++ function: get() reads each argument by its
// type, and push() returns the result

// A text that names a file: not empty and without NUL
struct Path : string {
  using string::string;
};

// Lua strings may contain NULs
static void get(lua_State* L, int i, string& to) {
  size_t n;
  const char* s = luaL_checklstring(L, i, &n);
  to.assign(s, n);
}
static void get(lua_State* L, int i, Path& to) {
  get(L, i, static_cast<string&>(to));
  if (to.empty() || to.find('\0') != string::npos) luaL_error(L, "empty path, or one with a NUL");
}
static void get(lua_State* L, int i, int& to) { to = luaL_checkinteger(L, i); }
static void get(lua_State* L, int i, bool& to) { to = luaL_checkboolean(L, i); }
template <class T>
static void get(lua_State* L, int i, std::optional<T>& to) {
  if (!lua_isnoneornil(L, i)) get(L, i, to.emplace());
}
static void get(lua_State* L, int i, vector<string>& to) {
  luaL_checktype(L, i, LUA_TTABLE);
  for (int k = 1, n = lua_objlen(L, i); k <= n; k++) {
    lua_rawgeti(L, i, k);
    if (!lua_isstring(L, -1)) luaL_error(L, "item %d of the list is a %s, want a string", k, luaL_typename(L, -1));
    get(L, -1, to.emplace_back());
    lua_pop(L, 1);
  }
}
template <class T>
static T get(lua_State* L, int i) {
  T value{};
  get(L, i, value);
  return value;
}
static string str(lua_State* L, int i) { return get<string>(L, i); }

// Each push() returns how many values it pushed
static int push(lua_State* L, const string& s) {
  lua_pushlstring(L, s.data(), s.size());
  return 1;
}
static int push(lua_State* L, const char* s) {
  lua_pushstring(L, s);
  return 1;
}
static int push(lua_State* L, bool b) {
  lua_pushboolean(L, b);
  return 1;
}
static int push(lua_State* L, double d) {
  lua_pushnumber(L, d);
  return 1;
}
static int push(lua_State* L, int n) { return push(L, double(n)); }
template <class T>
static int push(lua_State* L, const std::optional<T>& value) {
  return value ? push(L, *value) : 0;
}
static int push(lua_State* L, const vector<string>& list) {
  lua_createtable(L, list.size(), 0);
  for (size_t i = 0; i < list.size(); i++) {
    push(L, list[i]);
    lua_rawseti(L, -2, i + 1);
  }
  return 1;
}
template <class T>
static void setField(lua_State* L, const char* name, const T& value) {
  push(L, value);
  lua_setfield(L, -2, name);
}

template <class R, class... A, size_t... I>
static int apply(lua_State* L, R (*f)(A...), std::index_sequence<I...>) {
  // Braces, because they read the arguments in order
  std::tuple<std::decay_t<A>...> args{get<std::decay_t<A>>(L, I + 1)...};
  if constexpr (std::is_void_v<R>) {
    std::apply(f, args);
    return 0;
  } else {
    return push(L, std::apply(f, args));
  }
}
template <class R, class... A>
static int apply(lua_State* L, R (*f)(A...)) {
  return apply(L, f, std::index_sequence_for<A...>());
}
// For functions that need the Lua stack themselves
static int apply(lua_State* L, int (*f)(lua_State*)) { return f(L); }

// Luau unwinds with its own C++ exceptions and does not know ours, so turn ours into Lua errors
template <auto F>
static int bind(lua_State* L) {
  string msg;
  try {
    return apply(L, F);
  } catch (const std::runtime_error& e) {
    msg = e.what();
  }
  // luaL_error would cut it at 512 bytes
  push(L, msg);
  lua_error(L);
}

// Runs f and returns its error, or ""
template <class Function>
static string errorOf(Function f) {
  try {
    f();
  } catch (const std::exception& e) {
    return *e.what() ? e.what() : "failed";
  }
  return "";
}
static void failWithFirst(const vector<string>& errors) {
  for (auto& e : errors)
    if (!e.empty()) fail(e);
}

// --- Files

static void walk(const string& dir, const string& rel, int depth, const vector<string>& kinds, vector<string>& out) {
  for (auto& n : sys::names(dir)) {
    sys::Info i = sys::info(dir + "/" + n, false);
    if (!i.kind) fail("walk " + dir + ": " + n + " vanished");
    if (kinds.empty() || std::count(kinds.begin(), kinds.end(), i.kind)) out.push_back(rel + n);
    if (i.is("dir") && depth != 1) walk(dir + "/" + n, rel + n + "/", depth - 1, kinds, out);
  }
}

// Relative paths in byte order. Depth 0 is unlimited, and empty `kinds` means all
static vector<string> hWalk(const Path& dir, int depth, const vector<string>& kinds) {
  vector<string> out;
  if (sys::info(dir, true).kind) walk(dir, "", depth, kinds, out);
  std::sort(out.begin(), out.end());
  return out;
}

struct Stat {
  sys::Info info;
  string target;
};
static int push(lua_State* L, const Stat& s) {
  char mtime[40];
  snprintf(mtime, sizeof mtime, "%lld.%09ld", (long long)s.info.seconds, s.info.nanoseconds);
  lua_createtable(L, 0, 5);
  setField(L, "kind", s.info.kind);
  setField(L, "target", s.target);
  setField(L, "mtime", mtime);
  setField(L, "size", s.info.size);
  setField(L, "executable", s.info.executable);
  return 1;
}
// Returns nil when nothing exists there
static std::optional<Stat> hStat(const Path& p, std::optional<bool> follow) {
  sys::Info i = sys::info(p, follow.value_or(false));
  if (!i.kind) return {};
  return Stat{i, i.is("link") ? sys::linkTarget(p) : ""};
}
// `when` is "<seconds>" or "<seconds>.<nine digits>"
static void hTouch(const Path& p, const string& when) {
  long ns = 0;
  char* rest = nullptr;
  errno = 0;
  long long sec = strtoll(when.c_str(), &rest, 10);
  size_t end = errno ? 0 : size_t(rest - when.c_str());
  if (end > 0 && when[end] == '.' && when.size() == end + 10) {
    string digits = when.substr(end + 1);
    if (digits.find_first_not_of("0123456789") == string::npos) {
      ns = std::stol(digits);
      end = when.size();
    }
  }
  if (end == 0 || end != when.size()) fail("touch " + p + ": no time: " + when);
  sys::touch(p, sec, ns);
}

// `bytes` limits how much is read
static string hRead(const Path& p, std::optional<int> bytes) { return sys::slurp(p, bytes ? *bytes : SIZE_MAX); }

static bool isDir(const string& p) { return sys::info(p, true).is("dir"); }
static void makeDirs(const string& p) {
  // Starts behind the "/" or "C:/"
  for (size_t at = p.find('/') + 1; at != string::npos;) {
    at = p.find('/', at);
    string part = p.substr(0, at);
    // Windows may refuse to create a drive instead of saying that it exists
    if (!isDir(part)) sys::makeDir(part);
    if (at != string::npos) at++;
  }
  if (!isDir(p)) fail("mkdir " + p + ": not a directory");
}
static void makeParents(const string& p) {
  string dir = p.substr(0, p.rfind('/'));
  if (dir.find('/') != string::npos && !isDir(dir)) makeDirs(dir);
}

static void hWrite(const Path& p, const string& data) {
  makeParents(p);
  sys::spill(p, data);
}
static void hMkdir(const Path& p) { makeDirs(p); }

static string base(string p) {
  while (p.size() > 1 && p.back() == '/') p.pop_back();
  return p.substr(p.rfind('/') + 1);
}
// A file goes into `to` if that is an existing directory
static string into(const string& from, const string& to) {
  return isDir(to) && !sys::info(from, false).is("dir") ? to + "/" + base(from) : to;
}

static void copyTree(const string& from, const string& to) {
  sys::Info i = sys::info(from, false);
  if (i.is("link")) {
    // The target may not be copied yet, so ask the source. Only there, as a loop of links is an error for isDir
    sys::makeLink(sys::linkTarget(from), to, sys::isWindows && isDir(from));
  } else if (i.is("dir")) {
    if (!sys::makeDir(to)) sys::makeWritable(to);
    for (auto& n : sys::names(from)) copyTree(from + "/" + n, to + "/" + n);
  } else if (i.is("file")) {
    sys::copyFile(from, to);
  } else {
    fail("copy " + from + (i.kind ? ": no file, folder or link" : ": nothing there"));
  }
  sys::copyAttributes(from, to);
}
// Copies links as links and keeps mtimes. Copies are writable, unlike the files of the store. A directory is
// merged into an existing one
static void hCopy(const Path& from, const Path& given) {
  string to = into(from, given);
  makeParents(to);
  copyTree(from, to);
}

static void removeTree(const string& p) {
  sys::Info i = sys::info(p, false);
  if (!i.kind) return;
  if (i.is("dir")) {
    sys::makeWritable(p);
    for (auto& n : sys::names(p)) removeTree(p + "/" + n);
  }
  sys::removeOne(p);
}
static void hRemove(const Path& p) { removeTree(p); }

static void hMove(const Path& from, const Path& given) {
  string to = into(from, given);
  // Otherwise it would only merge on another file system
  if (isDir(to) && !sys::names(to).empty()) fail("move " + from + " to " + to + ": directory not empty");
  makeParents(to);
  if (sys::rename(from, to)) return;
  copyTree(from, to);
  removeTree(from);
}

static void hLink(const Path& target, const Path& p) {
  makeParents(p);
  bool toDir =
      sys::isWindows && isDir(sys::isAbsolute(target) ? string(target) : p.substr(0, p.rfind('/') + 1) + target);
  sys::makeLink(target, p, toDir);
}

static string hRealPath(const Path& p) { return sys::realPath(p); }

// Calls f for `p` and all below it. Follows a link given as `p`, but skips links below it
template <class F>
static void all(const string& p, F f, bool top = true) {
  sys::Info i = sys::info(p, top);
  if (!i.kind) fail(p + ": nothing there");
  if (i.is("link")) return;
  f(p);
  if (i.is("dir"))
    for (auto& n : sys::names(p)) all(p + "/" + n, f, false);
}
static void hMakeWritable(const Path& p) { all(p, sys::makeWritable); }
static void hMakeExecutable(const Path& p) { sys::makeExecutable(p); }

// Runs f(i) for each i on several threads. If several fail, reports the error with the lowest index
template <class F>
static void parallel(size_t n, unsigned jobs, F f) {
  vector<string> errors(n);
  std::atomic<size_t> next{0};
  auto work = [&] {
    for (size_t i; (i = next++) < n;) errors[i] = errorOf([&] { f(i); });
  };
  vector<std::thread> ts;
  for (unsigned t = 1; t < std::min<size_t>(std::max(jobs, 1u), n); t++) ts.emplace_back(work);
  work();
  for (auto& t : ts) t.join();
  failWithFirst(errors);
}

// Returns the files that contain `what`
static vector<string> hSearch(const vector<string>& files, const string& what) {
  if (what.empty()) fail("search: empty text");
  vector<char> hit(files.size());
  parallel(files.size(), std::thread::hardware_concurrency(), [&](size_t i) {
    string text = sys::slurp(files[i]);
    hit[i] = text.find(what) != string::npos;
  });
  vector<string> found;
  for (size_t i = 0; i < files.size(); i++)
    if (hit[i]) found.push_back(files[i]);
  return found;
}

static string sha256(const string& in) {
  static const uint32_t K[64] = {
      0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
      0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
      0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
      0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
      0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
      0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
      0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
      0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2};
  uint32_t h[8] = {0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19};
  string s = in + '\x80';
  while (s.size() % 64 != 56) s += '\0';
  for (int i = 7; i >= 0; i--) s += char(uint64_t(in.size()) * 8 >> (i * 8));
  auto rot = [](uint32_t x, int n) { return x >> n | x << (32 - n); };
  for (size_t at = 0; at < s.size(); at += 64) {
    uint32_t w[64], v[8];
    for (int i = 0; i < 16; i++)
      w[i] = uint32_t(uint8_t(s[at + i * 4])) << 24 | uint8_t(s[at + i * 4 + 1]) << 16 |
             uint8_t(s[at + i * 4 + 2]) << 8 | uint8_t(s[at + i * 4 + 3]);
    for (int i = 16; i < 64; i++)
      w[i] = w[i - 16] + (rot(w[i - 15], 7) ^ rot(w[i - 15], 18) ^ w[i - 15] >> 3) + w[i - 7] +
             (rot(w[i - 2], 17) ^ rot(w[i - 2], 19) ^ w[i - 2] >> 10);
    std::copy(h, h + 8, v);
    for (int i = 0; i < 64; i++) {
      uint32_t a =
          v[7] + (rot(v[4], 6) ^ rot(v[4], 11) ^ rot(v[4], 25)) + ((v[4] & v[5]) ^ (~v[4] & v[6])) + K[i] + w[i];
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
static string hHashFile(const Path& p) { return sha256(sys::slurp(p)); }

// --- Programs

static std::mutex logLock;
static void hLog(const string& s) {
  std::lock_guard<std::mutex> l(logLock);
  fwrite((s + "\n").data(), 1, s.size() + 1, stderr);
}
static string shown(const sys::Call& c) {
  string out = "+ ";
  for (size_t i = 0; i < c.stages.size(); i++) {
    if (i) out += "| ";
    for (auto& w : c.stages[i]) {
      string v = w.substr(0, 200);
      out += (v.find_first_of(" '\"$|;*\n") == string::npos && !v.empty() ? v : "'" + v + "'") + " ";
    }
  }
  out.pop_back();
  const size_t most = 4000;
  return out.size() > most ? out.substr(0, most) + "… (" + std::to_string(out.size()) + " bytes)" : out;
}

static string onPath(const string& program, const string& PATH, const string& cwd) {
  std::stringstream dirs(PATH);
  for (string d; std::getline(dirs, d, sys::listSeparator);) {
    if (d.empty()) continue;
    string found;
    try {
      found = sys::programFile((sys::isAbsolute(d) ? d : cwd + "/" + d) + "/" + program);
    } catch (const std::runtime_error&) {
      // An entry that cannot be read must not hide the ones after it
      continue;
    }
    if (!found.empty()) return found;
  }
  return "";
}
// Like execvp, but searches the PATH that the program will get
string sys::find(const string& program, const sys::Environment& env, const string& cwd) {
  if (program.find('/') != string::npos || sys::isAbsolute(program)) {
    if (!sys::isWindows) return program;
    return sys::programFile(sys::isAbsolute(program) ? program : cwd + "/" + program);
  }
  auto PATH = env.find("PATH");
  return PATH == env.end() ? "" : onPath(program, PATH->second, cwd);
}

int sys::exitCode(const vector<int>& stages) {
  // SIGPIPE: the stage wrote more than the next one wanted to read. Fine if all later stages succeeded. Ports of
  // Unix tools return the same number on Windows, other programs there fail with an error of their own
  const int unread = 128 + 13;
  int code = 0;
  for (size_t i = stages.size(); i-- > 0;) {
    if (stages[i] == unread && !code && i + 1 < stages.size()) continue;
    if (stages[i]) code = stages[i];
  }
  return code;
}

struct Command : vector<string> {};
static void get(lua_State* L, int i, Command& to) {
  get(L, i, static_cast<vector<string>&>(to));
  if (to.empty()) luaL_error(L, "a command without a program");
  for (auto& w : to)
    if (w.find('\0') != string::npos) luaL_error(L, "a NUL in an argument");
}
static void get(lua_State* L, int i, sys::Environment& to) {
  luaL_checktype(L, i, LUA_TTABLE);
  lua_pushnil(L);
  while (lua_next(L, i)) {
    if (lua_type(L, -2) != LUA_TSTRING || !lua_isstring(L, -1)) luaL_error(L, "env: want names and texts");
    string k = str(L, -2), v = str(L, -1);
    if (k.empty() || k.find_first_of(string("=\0", 2)) != string::npos || v.find('\0') != string::npos)
      luaL_error(L, "env: %s cannot be in it", k.c_str());
    to[k] = v;
    lua_pop(L, 1);
  }
}
// Reads the stages, cwd, env, input?, stdout? and trace from the stack
static sys::Call call(lua_State* L) {
  const int at = 1;
  sys::Call c;
  luaL_checktype(L, at, LUA_TTABLE);
  for (int k = 1, n = lua_objlen(L, at); k <= n; k++) {
    lua_rawgeti(L, at, k);
    c.stages.push_back(get<Command>(L, lua_gettop(L)));
    lua_pop(L, 1);
  }
  if (c.stages.empty()) luaL_error(L, "no command");
  c.cwd = get<Path>(L, at + 1);
  get(L, at + 2, c.env);
  c.in = get<std::optional<string>>(L, at + 3).value_or("");
  c.out = get<std::optional<Path>>(L, at + 4).value_or(Path());
  c.trace = get<std::optional<bool>>(L, at + 5).value_or(true);
  return c;
}
static string must(const sys::Call& c, bool keepOut) {
  if (c.trace) hLog(shown(c));
  sys::Result r = sys::execute(c, keepOut, false);
  if (r.code) fail(shown(c).substr(2) + ": exit code " + std::to_string(r.code) + (r.err.empty() ? "" : "\n" + r.err));
  while (!r.out.empty() && (r.out.back() == '\n' || (sys::isWindows && r.out.back() == '\r'))) r.out.pop_back();
  return r.out;
}
// What a Lua function asked for: nothing, the output, or a Result
enum class Want { nothing, output, result };
struct Job {
  sys::Call call;
  double sleep = 0;  // seconds to wait instead of running `call`
  Want want;
  sys::Result result;
  string error;
  std::thread thread;

  ~Job() {
    if (thread.joinable()) thread.join();
  }
};
static void perform(Job& j) {
  j.error = errorOf([&] {
    if (j.sleep)
      std::this_thread::sleep_for(std::chrono::duration<double>(j.sleep));
    else if (j.want == Want::result)
      j.result = sys::execute(j.call, true, true);
    else
      j.result.out = must(j.call, j.want == Want::output);
  });
}
static int push(lua_State* L, const Job& j) {
  if (j.want == Want::nothing) return 0;
  if (j.want == Want::output) return push(L, j.result.out);
  lua_createtable(L, 0, 3);
  setField(L, "code", j.result.code);
  setField(L, "out", j.result.out);
  setField(L, "err", j.result.err);
  return 1;
}

// The coroutine of par() that runs now, and where it leaves the program that it waits for
struct Turn {
  lua_State* thread = nullptr;
  std::unique_ptr<Job>* job = nullptr;
};
static Turn turn;

static int start(lua_State* L, std::unique_ptr<Job> j) {
  // Not yieldable: in a callback of table.sort or string.gsub. There the program blocks the others
  if (L == turn.thread && lua_isyieldable(L)) {
    *turn.job = std::move(j);
    return lua_yield(L, 0);
  }
  perform(*j);
  if (!j->error.empty()) fail(j->error);
  return push(L, *j);
}
template <Want W>
static int hProgram(lua_State* L) {
  auto j = std::make_unique<Job>();
  j->call = call(L);
  j->want = W;
  return start(L, std::move(j));
}
static int hSleep(lua_State* L) {
  auto j = std::make_unique<Job>();
  j->sleep = luaL_checknumber(L, 1);
  if (!(j->sleep >= 0 && j->sleep < 1e6)) fail("sleep: no duration");
  j->want = Want::nothing;
  return start(L, std::move(j));
}
// par(items, f, jobs): returns f(item) for each item, in the same order. Lua itself stays on one thread: a call
// that starts a program pauses until it ends, and the others go on. After a failure no more items start. If several
// fail, reports the first item's error
static int hPar(lua_State* L) {
  luaL_checktype(L, 1, LUA_TTABLE);
  luaL_checktype(L, 2, LUA_TFUNCTION);
  unsigned limit = std::max(luaL_checkunsigned(L, 3), 1u);
  size_t n = lua_objlen(L, 1), next = 0, active = 0;
  lua_settop(L, 3);
  lua_createtable(L, n, 0);  // 4: results
  lua_newtable(L);           // 5: keeps the coroutines from being collected
  vector<lua_State*> threads(n);
  vector<string> errors(n);
  std::mutex lock;
  std::condition_variable changed;
  vector<size_t> done;
  bool stop = false;
  // Last, because its threads use the ones above until they end
  vector<std::unique_ptr<Job>> jobs(n);

  auto resume = [&](size_t i, int args, bool failed) {
    lua_State* T = threads[i];
    Turn before = std::exchange(turn, {T, &jobs[i]});
    int status = failed ? lua_resumeerror(T, L) : lua_resume(T, L, args);
    turn = before;
    if (status == LUA_YIELD) {
      // Not through `jobs`, which may be on its way out when the thread starts
      jobs[i]->thread = std::thread([&, i, job = jobs[i].get()] {
        perform(*job);
        std::lock_guard<std::mutex> hold(lock);
        done.push_back(i);
        changed.notify_one();
      });
      return;
    }
    active--;
    if (status) {
      const char* e = lua_tostring(T, -1);
      errors[i] = e && *e ? e : "failed";
      stop = true;
    } else {
      lua_settop(T, 1);
      lua_xmove(T, L, 1);
      lua_rawseti(L, 4, i + 1);
    }
    lua_pushnil(L);
    lua_rawseti(L, 5, i + 1);
  };
  while (true) {
    for (; active < limit && next < n && !stop; next++) {
      lua_State* T = threads[next] = lua_newthread(L);
      lua_rawseti(L, 5, next + 1);
      lua_pushvalue(L, 2);
      lua_rawgeti(L, 1, next + 1);
      lua_xmove(L, T, 2);
      active++;
      resume(next, 1, false);
    }
    if (!active) break;
    size_t i;
    {
      std::unique_lock<std::mutex> hold(lock);
      changed.wait(hold, [&] { return !done.empty(); });
      i = done.back();
      done.pop_back();
    }
    auto job = std::move(jobs[i]);
    job->thread.join();
    bool failed = !job->error.empty();
    if (failed) push(threads[i], job->error);
    resume(i, failed ? 0 : push(threads[i], *job), failed);
  }
  failWithFirst(errors);
  lua_settop(L, 4);
  return 1;
}
static std::optional<string> hWhich(const Path& program, const string& PATH, const Path& cwd) {
  string found = onPath(program, PATH, cwd);
  if (found.empty()) return {};
  return found;
}
static int hEnv(lua_State* L) {
  lua_newtable(L);
  for (auto& [k, v] : sys::environment()) {
    push(L, k);
    push(L, v);
    lua_rawset(L, -3);
  }
  return 1;
}
static int hCpus() { return std::max(1u, std::thread::hardware_concurrency()); }
// Replaces this process and keeps the terminal
static void hExec(const Command& words, const sys::Environment& env, const Path& cwd) {
  fflush(nullptr);
  sys::replaceBy(words, env, cwd);
}
static void hExit(int code) { exit(code); }

// --- JSON. Lua tables have no order and cannot distinguish an empty list from an empty object. So objects keep
// a list of their keys in the metatable, which `keys` returns and `object` creates. Loops over an object follow
// that order and skip null, which is nil in Lua

static int hNext(lua_State* L) {  // object -> next key and value. Upvalues: the keys and the current index
  int at = lua_tointeger(L, lua_upvalueindex(2));
  lua_settop(L, 1);
  while (lua_rawgeti(L, lua_upvalueindex(1), ++at) != LUA_TNIL) {
    lua_pushvalue(L, -1);
    if (lua_rawget(L, 1) != LUA_TNIL) {
      lua_pushinteger(L, at);
      lua_replace(L, lua_upvalueindex(2));
      return 2;
    }
    lua_settop(L, 1);
  }
  return 1;
}
static int hIter(lua_State* L) {  // object -> next, object
  if (!lua_getmetatable(L, 1)) fail("json: no object to go through");
  lua_getfield(L, -1, "keys");
  lua_pushinteger(L, 0);
  lua_pushcclosure(L, hNext, "next", 2);
  lua_pushvalue(L, 1);
  return 2;
}
static void objectMeta(lua_State* L) {  // object, keys -> object
  lua_createtable(L, 0, 2);
  lua_insert(L, -2);
  lua_setfield(L, -2, "keys");
  lua_getfield(L, LUA_REGISTRYINDEX, "iter");
  lua_setfield(L, -2, "__iter");
  lua_setmetatable(L, -2);
}

// The letter behind the backslash, and what it stands for
static const char escapeLetters[] = "\"\\/bfnrt", escaped[] = "\"\\/\b\f\n\r\t";

static void appendUtf8(string& o, unsigned u) {
  if (u < 0x80) {
    o += char(u);
    return;
  }
  int more = u < 0x800 ? 1 : u < 0x10000 ? 2 : 3;
  o += char(0xff00 >> (more + 1) | u >> (6 * more));
  while (more--) o += char(0x80 | (u >> (6 * more) & 63));
}

struct Json {
  lua_State* L;
  const string& s;
  size_t at = 0;
  [[noreturn]] void bad() { fail("json: error at byte " + std::to_string(at)); }
  void space() {
    while (at < s.size() && s[at] && strchr(" \t\r\n", s[at])) at++;
  }
  bool take(char c) {
    space();
    if (at < s.size() && s[at] == c) {
      at++;
      return true;
    }
    return false;
  }
  void word(const char* w) {
    if (s.compare(at, strlen(w), w)) bad();
    at += strlen(w);
  }
  unsigned hex() {
    string digits = s.substr(at, 4);
    if (digits.size() != 4 || digits.find_first_not_of("0123456789abcdefABCDEF") != string::npos) bad();
    at += 4;
    return std::stoul(digits, nullptr, 16);
  }
  string text() {
    if (!take('"')) bad();
    string o;
    for (;; at++) {
      if (at >= s.size()) bad();
      if (s[at] == '"') {
        at++;
        return o;
      }
      if (s[at] != '\\') {
        o += s[at];
        continue;
      }
      char c = s[++at];
      if (c == 'u') {
        at++;
        unsigned u = hex();
        if (u >= 0xd800 && u < 0xe000) {  // surrogate pair
          word("\\u");
          unsigned low = hex();
          if (u >= 0xdc00 || low < 0xdc00 || low >= 0xe000) bad();
          u = 0x10000 + ((u - 0xd800) << 10) + (low - 0xdc00);
        }
        at--;
        appendUtf8(o, u);
      } else {
        const char* f = c ? strchr(escapeLetters, c) : nullptr;
        if (!f) bad();
        o += escaped[f - escapeLetters];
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
    } else if (c == '"')
      push(L, text());
    else if (c == 't') {
      word("true");
      lua_pushboolean(L, 1);
    } else if (c == 'f') {
      word("false");
      lua_pushboolean(L, 0);
    } else if (c == 'n') {
      word("null");
      lua_pushnil(L);
    } else {
      // strtod also accepts inf, nan and 0x10
      size_t digit = at + (c == '-');
      if (digit >= s.size() || !strchr("0123456789", s[digit])) bad();
      string number = s.substr(at, s.find_first_not_of("0123456789+-.eE", at) - at);
      char* end;
      double d = strtod(number.c_str(), &end);
      if (*end) bad();
      at += number.size();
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
    const char* f = c && c != '/' ? strchr(escaped, c) : nullptr;
    if (f) {
      o += '\\';
      o += escapeLetters[f - escaped];
    } else if ((unsigned char)c < 32) {
      char b[8];
      snprintf(b, sizeof b, "\\u%04x", c);
      o += b;
    } else
      o += c;
  }
  o += '"';
}
static void encode(lua_State* L, int i, string& o, int indent, int level) {
  luaL_checkstack(L, 8, "json");
  if (i < 0) i = lua_gettop(L) + 1 + i;
  auto line = [&](int l) {
    if (indent) {
      o += '\n';
      o.append(indent * l, ' ');
    }
  };
  switch (lua_type(L, i)) {
    case LUA_TNIL:
      o += "null";
      return;
    case LUA_TBOOLEAN:
      o += lua_toboolean(L, i) ? "true" : "false";
      return;
    case LUA_TSTRING:
      quoted(o, str(L, i));
      return;
    case LUA_TNUMBER: {
      double d = lua_tonumber(L, i);
      if (!std::isfinite(d)) fail("json: not a finite number");
      char b[32];
      snprintf(b, sizeof b, d == std::floor(d) && std::fabs(d) < 1e15 ? "%.0f" : "%.17g", d);
      o += b;
      return;
    }
    case LUA_TTABLE:
      break;
    default:
      fail(string("json: cannot write a ") + luaL_typename(L, i));
  }
  bool object = lua_getmetatable(L, i);
  if (object) {
    lua_getfield(L, -1, "keys");
    lua_remove(L, -2);
  }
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
// object({{key, value}…}): a repeated key keeps its position and takes the new value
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
    if (lua_rawget(L, obj) == LUA_TNIL) {
      lua_pushvalue(L, -2);
      lua_rawseti(L, keys, ++used);
    }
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

// --- Modules

static void loadText(lua_State* L, const string& name, const string& text) {
  size_t n;
  lua_CompileOptions o = {};
  o.optimizationLevel = 1;
  o.debugLevel = 1;
  std::unique_ptr<char, void (*)(void*)> code(luau_compile(text.data(), text.size(), &o, &n), free);
  if (luau_load(L, name.c_str(), code.get(), n, 0)) fail(lua_tostring(L, -1));
}
static int runFile(lua_State* L, const string& file) {  // pushes the value that the file returns
  lua_State* T = lua_newthread(L);
  luaL_sandboxthread(T);
  string text = sys::slurp(file);
  if (!text.compare(0, 2, "#!")) text.replace(0, 2, "--");
  loadText(T, "@" + file, text);
  if (int st = lua_resume(T, L, 0))
    fail(st == LUA_YIELD ? file + ": yields" : string(lua_tostring(T, -1)) + "\n" + lua_debugtrace(T));
  if (lua_gettop(T) != 1) fail(file + ": want one value from return");
  lua_xmove(T, L, 1);
  lua_remove(L, -2);
  return 1;
}
static int module(lua_State* L, const string& file) {
  lua_getfield(L, LUA_REGISTRYINDEX, "modules");
  push(L, file);
  if (lua_rawget(L, -2) != LUA_TNIL) {
    if (lua_isboolean(L, -1)) fail("require " + file + ": modules load each other");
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
// Resolves "." and ".." without touching the file system
static string normal(const string& p) {
  vector<string> parts;
  std::stringstream in(p);
  for (string part; std::getline(in, part, '/');) {
    if (part == "..") {
      if (parts.size() < 2) fail(p + ": outside of the file system");
      parts.pop_back();
    } else if (part != "." && !(part.empty() && !parts.empty()))
      parts.push_back(part);
  }
  string out;
  for (auto& part : parts) out += (&part == &parts[0] ? "" : "/") + part;
  return out;
}
static string builder;  // directory of the first file, with a trailing /
static int hRequire(lua_State* L) {
  string name = get<Path>(L, 1), from = builder;
  const string alias = "@builder/";
  lua_Debug ar;
  if (!name.compare(0, alias.size(), alias)) {
    name = name.substr(alias.size());
  } else if (!name.compare(0, 2, "./") || !name.compare(0, 3, "../")) {
    if (!lua_getinfo(L, 1, "s", &ar) || ar.source[0] != '@')
      fail("require " + name + ": not from a file, want @builder/<name>");
    from = ar.source + 1;
    from = from.substr(0, from.rfind('/') + 1);
  } else {
    fail("require " + name + ": want ./<name>, ../<name> or @builder/<name>");
  }
  return module(L, normal(from + name + ".luau"));
}
// load(text, name, params): compiles `text` as the body of a function with these parameters. Errors show `name`
// and the line within `text`
static int hLoad(lua_State* L) {
  string text = str(L, 1), name = str(L, 2), params;
  for (auto& p : get<vector<string>>(L, 3)) params += (params.empty() ? "local " : ", ") + p;
  if (!params.empty()) text = params + " = ... " + text;
  lua_State* T = lua_newthread(L);
  luaL_sandboxthread(T);
  loadText(T, "=" + name, text);
  lua_xmove(T, L, 1);
  return 1;
}

// elapsed(f): returns how many seconds f took. There is no function for the time of day, because builds must
// not depend on it
static int hElapsed(lua_State* L) {
  luaL_checktype(L, 1, LUA_TFUNCTION);
  lua_settop(L, 1);
  auto start = std::chrono::steady_clock::now();
  lua_call(L, 0, 0);
  lua_pushnumber(L, std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count());
  return 1;
}

// Interpolation is string.format with %*, which writes a missing value as "nil" and a plain table as its address.
// Both would end up in a flag or a file, so they are errors. Upvalue: the format function of Luau
static int hFormat(lua_State* L) {
  size_t n;
  const char* format = luaL_checklstring(L, 1, &n);
  for (const char *end = format + n, *c = format; c < end; c++) {
    if (*c != '%') continue;
    if (++c == end || *c != '*') continue;
    for (int i = 2, top = lua_gettop(L); i <= top; i++) {
      bool bare = lua_istable(L, i) && !luaL_getmetafield(L, i, "__tostring");
      if (bare || lua_isnil(L, i)) luaL_error(L, "value %d of the text is %s", i - 1, bare ? "a table" : "nil");
      lua_settop(L, top);
    }
    break;
  }
  lua_pushvalue(L, lua_upvalueindex(1));
  lua_insert(L, 1);
  lua_call(L, lua_gettop(L) - 1, 1);
  return 1;
}

static int run(const vector<string>& args) {
  if (args.size() < 2) {
    fprintf(stderr, "usage: luau-host FILE [ARG]...\n");
    return 2;
  }
  lua_State* L = luaL_newstate();
  // Like luaL_openlibs, but without os, debug and coroutine
  for (lua_CFunction open :
       {luaopen_base, luaopen_table, luaopen_string, luaopen_math, luaopen_bit32, luaopen_buffer, luaopen_utf8}) {
    lua_pushcfunction(L, open, nullptr);
    lua_call(L, 0, 0);
  }
  lua_pushcfunction(L, bind<hRequire>, "require");
  lua_setglobal(L, "require");
  lua_getglobal(L, "string");
  lua_getfield(L, -1, "format");
  lua_pushcclosure(L, hFormat, "format", 1);
  lua_setfield(L, -2, "format");
  lua_pop(L, 1);
  luaL_sandbox(L);
  lua_newtable(L);
  lua_setfield(L, LUA_REGISTRYINDEX, "modules");
  lua_pushcfunction(L, bind<hIter>, "iter");
  lua_setfield(L, LUA_REGISTRYINDEX, "iter");
  const luaL_Reg raw[] = {
      {"walk", bind<hWalk>},
      {"stat", bind<hStat>},
      {"read", bind<hRead>},
      {"write", bind<hWrite>},
      {"mkdir", bind<hMkdir>},
      {"copy", bind<hCopy>},
      {"move", bind<hMove>},
      {"remove", bind<hRemove>},
      {"link", bind<hLink>},
      {"real_path", bind<hRealPath>},
      {"make_writable", bind<hMakeWritable>},
      {"make_executable", bind<hMakeExecutable>},
      {"touch", bind<hTouch>},
      {"search", bind<hSearch>},
      {"hash", bind<sha256>},
      {"hash_file", bind<hHashFile>},
      {"run", bind<hProgram<Want::nothing>>},
      {"output", bind<hProgram<Want::output>>},
      {"try_run", bind<hProgram<Want::result>>},
      {"par", bind<hPar>},
      {"sleep", bind<hSleep>},
      {"which", bind<hWhich>},
      {"env", bind<hEnv>},
      {"cpus", bind<hCpus>},
      {"exec", bind<hExec>},
      {"exit", bind<hExit>},
      {"log", bind<hLog>},
      {"from_json", bind<hFromJson>},
      {"to_json", bind<hToJson>},
      {"object", bind<hObject>},
      {"keys", bind<hKeys>},
      {"load", bind<hLoad>},
      {"elapsed", bind<hElapsed>},
      {nullptr, nullptr},
  };
  try {
    string script = sys::realPath(args[1]);
    builder = script.substr(0, script.rfind('/') + 1);
    lua_State* T = lua_newthread(L);
    runFile(T, script);
    lua_newtable(T);
    for (const luaL_Reg* f = raw; f->name; f++) {
      lua_pushcfunction(T, f->func, f->name);
      lua_setfield(T, -2, f->name);
    }
    setField(T, "script", script);
    setField(T, "windows", sys::isWindows);
    push(T, vector<string>(args.begin() + 2, args.end()));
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

int main(int argc, char** argv) {
  try {
    return run(sys::start(argc, argv));
  } catch (const std::exception& e) {
    fprintf(stderr, "Error: %s\n", e.what());
    return 1;
  }
}
