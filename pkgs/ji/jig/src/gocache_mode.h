// GOCACHEPROG mode (argv[0] = gocacheprog): Go's JSON-lines cache protocol on stdin/stdout
// mapped onto the cache socket. Bodies materialised under $GOCACHEPROG_DIR (default
// $TMPDIR/gocacheprog) because the go tool wants a DiskPath.
#pragma once

#include <string>
#include <string_view>

#include "cache_client.h"
#include "keys.h"

namespace jig {

auto RunGoCacheProg(const std::string& socket_path) -> int;

// What an action's result depends on and Go leaves out of the action ID. Go names a released
// compiler by its version text alone, its own tools and the C compiler alike. So it does not see
// that cc has another glibc (`cgo -dynlinker` writes the path of ld.so into runtime/cgo), nor the
// flags and dependencies that jig adds. Hence the bytes of Go's tools, and the store paths of cc
// and of the dependencies, unmasked because results hold them
auto GoToolchainId(CacheClient& cache) -> Digest;

// exposed for tests (Go encodes ActionID/OutputID/body as base64)
auto Base64Encode(std::string_view bytes) -> std::string;
auto Base64Decode(std::string_view text) -> std::string;

}  // namespace jig
