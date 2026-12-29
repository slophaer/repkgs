# `uptrack check` names the newest version of all, and in `line` the newest releases that stay on the
# release line of the pin, so that a new major version does not hide a security release
use checks.nu *
use pipeline.nu

# decide for one package: the pin, the versions upstream has (a trailing ! is a pre-release), `allow`
def decided [pin: string, versions: list<string>, allow?: string]: nothing -> record {
  let pkg = {
    name: x
    upstream: {purl: "pkg:generic/x", allow: $allow}
    source: [{key: default, url: "https://example.org/x-{version}.tar.gz"}]
    pin: {version: $pin}
    error: null
    candidates: ($versions | each {|v| {version: ($v | str replace "!" ""), date: null, prerelease: ($v | str ends-with "!")} })
  }
  pipeline decide [$pkg] | first
}
def check [what: string, d: record, to: any, line: any] {
  assert $"($what): to ($d.to), line ($d.line?)" ($d.to == $to and $d.line? == $line)
}

let pg = (decided "18.6" ["19.0" "18.7" "18.6" "17.11"])
check "a release on the old major version" $pg "19.0" ["18.7"]
assert $"the note names it: ($pg.note)" ($pg.note | str contains "18.7")
check "the minor and the major line" (decided "3.6.3" ["4.1.1" "3.7.1" "3.6.5" "3.6.4" "3.5.10"]) "4.1.1" ["3.6.5" "3.7.1"]
check "only the minor line is left" (decided "2.88.3" ["2.90.3" "2.88.4" "2.88.3"]) "2.90.3" ["2.88.4"]
check "10 is not on the line of 1" (decided "1.9.7" ["10.0.0" "1.9.7"]) "10.0.0" []
check "the update stays on the line" (decided "8.22.0" ["8.22.1" "8.22.0"]) "8.22.1" []
check "no pre-release" (decided "18.6" ["19.0" "18.7rc1!" "18.6"]) "19.0" []
check "allow counts" (decided "18.6" ["19.0" "18.8" "18.7" "18.6"] "!=18.8") "19.0" ["18.7"]
check "current" (decided "19.0" ["19.0" "18.7"]) null null
done
