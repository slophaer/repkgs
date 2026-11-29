#include "archive.h"

#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#include <cstdint>
#include <filesystem>
#include <optional>
#include <string>
#include <string_view>

#include "base.h"

namespace jig {

namespace {

constexpr std::uint64_t kArHeader = 60;
constexpr std::uint64_t kArNameField = 16;
constexpr std::uint64_t kArSizeAt = 48;
constexpr std::uint64_t kArSizeField = 10;
constexpr std::uint64_t kArEndAt = 58;
// a section table, note section or name table this big is no object's: refuse rather than allocate
constexpr std::uint64_t kMaxRead = std::uint64_t{64} * 1024 * 1024;

// a member's name: "x.o/" (GNU short name), "/<offset>" into the long-name table ("name/\n" each)
auto MemberName(const std::string& field, std::string_view long_names) -> std::string {
  std::string name = field;
  if (field.size() > 1 && field.starts_with('/')) {
    const std::optional<std::uint64_t> index = ParseUint(std::string_view(field).substr(1));
    const std::string_view rest = index && *index < long_names.size() ? long_names.substr(*index) : "";
    name = rest.substr(0, rest.find('\n'));
  }
  if (name.ends_with('/')) {
    name.pop_back();
  }
  return name;
}

}  // namespace

auto ReadAt(int file, std::uint64_t offset, std::uint64_t size) -> std::optional<std::string> {
  if (size > kMaxRead) {
    return std::nullopt;
  }
  std::string out(size, '\0');
  std::uint64_t filled = 0;
  while (filled < size) {
    const ssize_t got = ::pread(file, &out.at(filled), size - filled, static_cast<off_t>(offset + filled));
    if (got <= 0) {
      return std::nullopt;
    }
    filled += static_cast<std::uint64_t>(got);
  }
  return out;
}

auto ListArchive(int file) -> std::optional<ArListing> {
  const std::optional<std::string> magic = ReadAt(file, 0, kArMagic.size());
  struct stat info{};
  if ((magic != kArMagic && magic != kThinMagic) || ::fstat(file, &info) != 0) {
    return std::nullopt;
  }
  ArListing listing;
  listing.thin = magic == kThinMagic;
  const auto end = static_cast<std::uint64_t>(info.st_size);
  std::string long_names;
  for (std::uint64_t offset = kArMagic.size(); offset < end;) {
    const std::optional<std::string> header = ReadAt(file, offset, kArHeader);
    const std::optional<std::uint64_t> size = header && header->substr(kArEndAt) == "`\n"
                                                  ? ParseUint(Trim(header->substr(kArSizeAt, kArSizeField)))
                                                  : std::nullopt;
    if (!size) {
      listing.complete = false;
      break;
    }
    const std::string field(Trim(header->substr(0, kArNameField)));
    const std::uint64_t data = offset + kArHeader;
    // the symbol tables and the long-name table are stored in thin archives too
    const bool special = field == "/" || field == "/SYM64/" || field == "//";
    if (field == "//") {
      long_names = ReadAt(file, data, *size).value_or("");
    } else if (!special) {
      listing.members.push_back(
          {.name = MemberName(field, long_names), .data = listing.thin ? 0 : data, .size = *size});
    }
    const std::uint64_t stored = listing.thin && !special ? 0 : *size;
    offset = data + stored + (stored % 2);  // members start on even offsets
  }
  return listing;
}

auto ThinMemberPath(const std::filesystem::path& archive, const std::string& member) -> std::filesystem::path {
  return std::filesystem::path(member).is_absolute() ? std::filesystem::path(member) : archive.parent_path() / member;
}

}  // namespace jig
