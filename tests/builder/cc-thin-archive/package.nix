{ package }:
package {
  name = "test-cc-thin-archive";
  version = "1";
  source = ./src;
  phases = [
    {
      name = "build";
      # A thin archive (meson's internal static libraries, `llvm-ar csrDT`) holds member names,
      # sizes and the symbol table, not member bytes. Two links run 4 times each from one thin
      # archive: its member says AAAA, then BBBB (same size, same symbols, same archive bytes),
      # then AAAA again, then the member is gone. A replay of an earlier link would print the old word
      run = ''
        mkdir $"($c.out)/share"
        # a fresh key each build: the link key holds the cwd, so a rerun must not find this build's entries
        let dir = $"run-(random chars --length 16)"
        mkdir $"($dir)/sub"
        cp main.c word.c $dir
        cd $dir
        ^cc -c main.c -o main.o
        let runs = ([AAAA BBBB AAAA null] | enumerate | each {|w|
          if $w.item == null {
            rm sub/word.o
          } else {
            ^cc $"-DWORD=\"($w.item)\"" -c word.c -o sub/word.o
            # the archive names sub/word.o; it is written again each run as meson does
            rm -f libword.a
            ^$env.AR csrDT libword.a sub/word.o
          }
          # the archive as an argument (meson), and found by -l: then only lld's depfile names it
          [[how args]; [arg [libword.a]] [lib [-L. -lword]]] | each {|l|
            rm -f prog
            let r = (^cc main.o ...$l.args -o prog | complete)
            print -e $r.stderr
            let log = (open --raw $env.JIG_LOG | lines | last | split row "\t")
            {run: ($w.index + 1), how: $l.how, word: $w.item, status: $r.exit_code, outcome: $log.1
              archive: (open --raw libword.a | hash sha256)
              says: (if ("prog" | path exists) { ^./prog | str trim } else { null })}
          }
        } | flatten)
        {cache: $c.cache, runs: $runs} | to json | save $"($c.out)/share/runs.json"
      '';
    }
  ];
  tests.run = false;
}
