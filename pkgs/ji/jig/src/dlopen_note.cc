#include "dlopen_note.h"

#include <elf.h>
#include <fcntl.h>

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <json.hpp>
#include <optional>
#include <string>
#include <string_view>
#include <type_traits>
#include <utility>
#include <vector>

#include "archive.h"
#include "base.h"

namespace jig {

namespace {

namespace fs = std::filesystem;

constexpr std::uint32_t kDlopenNoteType = 0x407c0c0a;
constexpr std::string_view kDlopenOwner = "FDO";
constexpr std::string_view kDlopenSection = ".note.dlopen";
constexpr std::uint64_t kNoteHeader = 12;
constexpr std::uint64_t kNoteAlign = 4;
auto FileReader(int file) {
  return [file](std::uint64_t offset, std::uint64_t size) -> std::optional<std::string> {
    return ReadAt(file, offset, size);
  };
}

template <typename T>
  requires std::is_trivially_copyable_v<T>
auto Load(std::string_view bytes, std::uint64_t offset) -> std::optional<T> {
  if (offset > bytes.size() || bytes.size() - offset < sizeof(T)) {
    return std::nullopt;
  }
  T value{};
  std::memcpy(&value, &bytes.at(offset), sizeof(T));
  return value;
}

auto Align(std::uint64_t size) -> std::uint64_t { return (size + kNoteAlign - 1) / kNoteAlign * kNoteAlign; }

// the NUL-terminated string at `offset` of a string table
auto CStringAt(std::string_view table, std::uint64_t offset) -> std::string_view {
  const std::string_view rest = table.substr(offset);
  return rest.substr(0, rest.find('\0'));
}

auto TrimNul(std::string_view text) -> std::string_view {
  while (text.ends_with('\0')) {
    text.remove_suffix(1);
  }
  return text;
}

void Merge(std::vector<std::string>& into, std::vector<std::string> more) {
  for (std::string& soname : more) {
    if (!std::ranges::contains(into, soname)) {
      into.push_back(std::move(soname));
    }
  }
}

// the soname lists of a note's JSON: [{"feature": …, "soname": ["libz.so.1", …]}, …]
void AddJsonSonames(std::string_view json, std::vector<std::string>& out) {
  const nlohmann::json doc = nlohmann::json::parse(json, nullptr, /*allow_exceptions=*/false);
  if (!doc.is_array()) {
    return;
  }
  for (const nlohmann::json& entry : doc) {
    const auto sonames = entry.is_object() ? entry.find("soname") : entry.end();
    if (sonames == entry.end() || !sonames->is_array()) {
      continue;
    }
    for (const nlohmann::json& soname : *sonames) {
      if (soname.is_string()) {
        Merge(out, {soname.get<std::string>()});
      }
    }
  }
}

// the ELF file at `base` of what `read(offset, size)` reads. relocatable_only: a link input, whose
// shared libraries carry notes of their own
template <typename Read>
auto SonamesAt(const Read& read, std::uint64_t base, bool relocatable_only) -> std::vector<std::string> {
  const std::optional<std::string> head = read(base, sizeof(Elf64_Ehdr));
  const std::optional<Elf64_Ehdr> ehdr = head ? Load<Elf64_Ehdr>(*head, 0) : std::nullopt;
  if (!ehdr || !head->starts_with(std::string_view(ELFMAG, SELFMAG)) || head->at(EI_CLASS) != ELFCLASS64 ||
      head->at(EI_DATA) != ELFDATA2LSB || (relocatable_only && ehdr->e_type != ET_REL) ||
      ehdr->e_shentsize != sizeof(Elf64_Shdr) || ehdr->e_shstrndx >= ehdr->e_shnum) {
    return {};
  }
  const std::optional<std::string> table =
      read(base + ehdr->e_shoff, std::uint64_t{ehdr->e_shnum} * sizeof(Elf64_Shdr));
  const auto shdr = [&](std::uint64_t index) -> std::optional<Elf64_Shdr> {
    return table ? Load<Elf64_Shdr>(*table, index * sizeof(Elf64_Shdr)) : std::nullopt;
  };
  const std::optional<Elf64_Shdr> names_shdr = shdr(ehdr->e_shstrndx);
  const std::optional<std::string> names =
      names_shdr ? read(base + names_shdr->sh_offset, names_shdr->sh_size) : std::nullopt;
  if (!names) {
    return {};
  }
  std::vector<std::string> out;
  for (std::uint64_t i = 0; i < ehdr->e_shnum; ++i) {
    const std::optional<Elf64_Shdr> section = shdr(i);
    if (!section || section->sh_type != SHT_NOTE || section->sh_name >= names->size() ||
        CStringAt(*names, section->sh_name) != kDlopenSection) {
      continue;
    }
    if (const std::optional<std::string> notes = read(base + section->sh_offset, section->sh_size)) {
      Merge(out, ParseDlopenNotes(*notes));
    }
  }
  return out;
}

// a thin archive's member: a file named relative to the archive
auto ThinMemberSonames(const fs::path& archive, const std::string& member) -> std::vector<std::string> {
  const fs::path on_disk = ThinMemberPath(archive, member);
  const UniqueFd object(::open(on_disk.c_str(), O_RDONLY | O_CLOEXEC));  // NOLINT(cppcoreguidelines-pro-type-vararg)
  return object.valid() ? SonamesAt(FileReader(object.get()), 0, true) : std::vector<std::string>{};
}

// every member of an ar archive. A thin archive (meson's internal static libraries) holds only
// names: the members are files beside it
auto ArchiveSonames(int file, const fs::path& path, const ArListing& listing) -> std::vector<std::string> {
  std::vector<std::string> out;
  for (const ArMember& member : listing.members) {
    Merge(out, listing.thin ? ThinMemberSonames(path, member.name) : SonamesAt(FileReader(file), member.data, true));
  }
  return out;
}

}  // namespace

auto ParseDlopenNotes(std::string_view section) -> std::vector<std::string> {
  std::vector<std::string> out;
  for (std::uint64_t offset = 0; offset + kNoteHeader <= section.size();) {
    const std::uint32_t namesz = Load<std::uint32_t>(section, offset).value_or(0);
    const std::uint32_t descsz = Load<std::uint32_t>(section, offset + sizeof(std::uint32_t)).value_or(0);
    const std::uint32_t type = Load<std::uint32_t>(section, offset + (2 * sizeof(std::uint32_t))).value_or(0);
    const std::uint64_t name_at = offset + kNoteHeader;
    const std::uint64_t desc_at = name_at + Align(namesz);
    if (desc_at > section.size() || section.size() - desc_at < descsz) {
      break;
    }
    if (TrimNul(section.substr(name_at, namesz)) == kDlopenOwner && type == kDlopenNoteType) {
      AddJsonSonames(TrimNul(section.substr(desc_at, descsz)), out);
    }
    offset = desc_at + Align(descsz);
  }
  return out;
}

auto ElfDlopenSonames(std::string_view image) -> std::vector<std::string> {
  const auto read = [image](std::uint64_t offset, std::uint64_t size) -> std::optional<std::string> {
    if (offset > image.size() || image.size() - offset < size) {
      return std::nullopt;
    }
    return std::string(image.substr(offset, size));
  };
  return SonamesAt(read, 0, false);
}

auto LinkInputDlopenSonames(const fs::path& path) -> std::vector<std::string> {
  const UniqueFd file(::open(path.c_str(), O_RDONLY | O_CLOEXEC));  // NOLINT(cppcoreguidelines-pro-type-vararg)
  if (!file.valid()) {
    return {};
  }
  if (const std::optional<ArListing> listing = ListArchive(file.get())) {
    return ArchiveSonames(file.get(), path, *listing);
  }
  return SonamesAt(FileReader(file.get()), 0, true);
}

}  // namespace jig
