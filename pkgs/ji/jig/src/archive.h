// GNU/SysV ar archives as llvm-ar writes them on ELF platforms, regular ("!<arch>") and thin
// ("!<thin>", meson's internal static libraries: names and sizes only, the members are files
// beside the archive). Read by the link's .note.dlopen scan (dlopen_note.cc) and by
// Store::InputId, which must see a thin archive's members to know when it changed.
#pragma once

#include <cstdint>
#include <filesystem>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace jig {

inline constexpr std::string_view kArMagic = "!<arch>\n";
inline constexpr std::string_view kThinMagic = "!<thin>\n";

// [offset, offset + size) of an open file, nullopt when it is shorter or the size is absurd
auto ReadAt(int file, std::uint64_t offset, std::uint64_t size) -> std::optional<std::string>;

struct ArMember {
  std::string name;        // as the archive spells it: "x.o", "sub/x.o" (thin), an absolute path
  std::uint64_t data = 0;  // offset of its bytes in the archive, 0 in a thin archive
  std::uint64_t size = 0;
};

struct ArListing {
  bool thin = false;
  std::vector<ArMember> members;  // in archive order, the symbol and long-name tables left out
  bool complete = true;           // false: a header was cut short or malformed before the end
};

// the members of the archive open as `file`, nullopt when it is no ar archive
auto ListArchive(int file) -> std::optional<ArListing>;

// where the linker finds a thin archive's member: relative to the archive's directory as named,
// links not followed (llvm::object::Archive::Child::getFullName)
auto ThinMemberPath(const std::filesystem::path& archive, const std::string& member) -> std::filesystem::path;

}  // namespace jig
