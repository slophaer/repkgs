# a link from a thin archive must not outlive a change of a member the archive only names
use checks.nu *
let got = (open $"($env.pkg)/share/runs.json")
for how in [arg lib] {
  let runs = ($got.runs | where how == $how)
  # the case under test: a member that keeps its size leaves the thin archive byte for byte as it was
  assert $"($how): the thin archive keeps its bytes when its member changes" ($runs.0.archive == $runs.1.archive)
  for r in ($runs | where word != null) {
    let what = $"($how) run ($r.run) \(($r.outcome)\)"
    assert $"($what): links" ($r.status == 0)
    assert $"($what): the program says ($r.word), not ($r.says)" ($r.says == $r.word)
  }
  assert $"($how) run 2: a link of a changed member is not a replay, but ($runs.1.outcome)" ($runs.1.outcome != cached)
  # a missing member: the link fails for real, never a replay of an earlier success
  assert $"($how) run 4: the link without its member fails, not ($runs.3.outcome)" ($runs.3.status != 0 and $runs.3.outcome != cached)
  # without jigd every link runs for real: only the checks above apply. -l: the archive is not in
  # the request key, which holds one manifest, so run 2's replaced run 1's
  if $got.cache and $how == arg {
    assert $"($how) run 3: the first archive again is a replay, not ($runs.2.outcome)" ($runs.2.outcome == cached)
  }
}
done
