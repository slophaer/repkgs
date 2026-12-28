// rustc mode (argv[0] = rustcwrap, cargo's RUSTC_WRAPPER). Same two-key scheme as C: the crate
// root is the primary source, rustc's dep-info lists every module file (the manifest inputs),
// --extern rlibs are hashed into k1. Artifacts = every rule head in the dep-info (rlib, rmeta,
// .d), stored as one blob. Cargo always passes --out-dir and --emit=dep-info,…, so the command
// line is left untouched. Crates that link (bin, proc-macro, cdylib, dylib) are not cached:
// the ELF embeds interp, RUNPATH and native libraries as absolute store paths.
#pragma once

#include <filesystem>
#include <span>
#include <string>
#include <string_view>
#include <vector>

namespace jig {

struct RustInvocation {
  std::vector<std::string> args;
  std::vector<std::string> key_args;
  std::vector<std::string> externs;
  std::string source;
  std::string crate_name;
  std::string out_dir;
  std::string sysroot;  // --sysroot: where cross builds find the target's libstd
  // -C extra-filename, to find the dep-info. It is in the key too, with -C metadata: rustc hashes
  // metadata into the crate id, so into every symbol name, and writes extra-filename into the rmeta
  // and the rlib's member names
  std::string extra_filename;
  bool links = false;
  bool has_crate_type = false;
  bool cacheable = true;
  bool query = false;  // --print, -vV, `-` as source: cargo probing rustc, not a build step
  bool has_dep_info = false;
};

auto ParseRustInvocation(std::span<const std::string> args) -> RustInvocation;

// dep-info: one "output: inputs…" rule per artifact, then "input:" phony rules and "# …"
// comments. Inputs come back absolute
struct DepInfo {
  std::vector<std::string> outputs;
  std::vector<std::string> inputs;
};
auto ParseDepInfo(std::string_view text) -> DepInfo;

// The artifacts of one rustc run as one blob: "<name> <octal mode> <size>\n<bytes>" per file.
// UnpackFiles restores them into `dir`
auto PackFiles(std::span<const std::string> paths) -> std::string;
auto UnpackFiles(std::string_view blob, const std::filesystem::path& dir) -> bool;

auto RunRustcMode(std::span<const std::string> args, const std::string& socket_path) -> int;

}  // namespace jig
