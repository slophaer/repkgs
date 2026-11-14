# The part of builder/ one derivation can reach: the modules its script `use`s, what those `use` in
# turn, and the data files they name with `path self`. A store path per such set instead of all of
# builder/, so an edit only changes the derivations that run the file: binfmt/coff/ is in no linux
# tree, systems/cmake.nu only in those of cmake packages. Found by reading the `use` lines, which nu
# resolves at parse time, so they are literal paths: relative to the module, else in an include dir.
# A builder module naming something that is not there is an eval error here, not a build failure.
{
  # platform.binfmt: builder/binfmt/<binfmt> is the include dir that `use binfmt.nu` finds
  binfmt,
}:
let
  inherit (builtins)
    attrNames
    concatMap
    concatStringsSep
    dirOf
    elemAt
    filter
    foldl'
    genericClosure
    genList
    hasAttr
    head
    isString
    length
    listToAttrs
    match
    pathExists
    readDir
    readFile
    split
    stringLength
    substring
    ;
  root = ../builder;
  rootLength = stringLength (toString root) + 1;
  # what nu --include-path gets, relative to the tree (nix/package.nix nuArgs)
  includeDirs = [
    "."
    "binfmt/${binfmt}"
  ];

  segments = p: filter (s: isString s && s != "" && s != ".") (split "/" p);
  dropLast = l: genList (elemAt l) (length l - 1);
  # "systems/../core.nu" -> "core.nu", null when it leaves builder/
  normalize =
    p:
    let
      parts = foldl' (
        acc: s:
        if acc == null then
          null
        else if s != ".." then
          acc ++ [ s ]
        else if acc == [ ] then
          null
        else
          dropLast acc
      ) [ ] (segments p);
    in
    if parts == null then null else concatStringsSep "/" parts;

  # `use x.nu …`, `export use x.nu …`, `const X = path self ./x`, as written
  refsIn =
    text:
    concatMap (
      l:
      let
        u = match "[[:space:]]*(export[[:space:]]+)?use[[:space:]]+([^[:space:]]+\\.nu)([[:space:]].*)?" l;
        s = match ".*path self[[:space:]]+([^[:space:])]+).*" l;
      in
      (if u == null then [ ] else [ (elemAt u 1) ]) ++ (if s == null then [ ] else [ (head s) ])
    ) (filter isString (split "\n" text));

  # where nu finds `ref` written in a module in directory `from` (null: a package's own module,
  # outside builder/), under builder/. null when it is not in builder/ at all
  resolve =
    from: ref:
    let
      candidates =
        (if from == null then [ ] else [ (normalize "${from}/${ref}") ])
        ++ map (d: normalize "${d}/${ref}") includeDirs;
      found = filter (r: r != null && pathExists (root + "/${r}")) candidates;
    in
    if found == [ ] then null else head found;

  # a builder module's references, resolved; data files have none
  step =
    r:
    if match ".*\\.nu" r == null then
      [ ]
    else
      map (
        ref:
        let
          t = resolve (dirOf r) ref;
        in
        if t == null then throw "builder/${r}: `${ref}` is not in builder/" else { key = t; }
      ) (refsIn (readFile (root + "/${r}")));

  # every file under builder/, by path: `step` reads each one once, not once per derivation
  steps = listToAttrs (
    map (r: {
      name = r;
      value = step r;
    }) (filesUnder "")
  );
  filesUnder =
    d:
    let
      entries = readDir (root + "/${d}");
    in
    concatMap (
      n:
      let
        r = if d == "" then n else "${d}/${n}";
      in
      if entries.${n} == "directory" then filesUnder r else [ r ]
    ) (attrNames entries);

  closure =
    entries:
    map (e: e.key) (genericClosure {
      startSet = map (k: { key = k; }) entries;
      operator = e: steps.${e.key} or (step e.key);
    });

  # "a/b/c.nu" -> [ "a" "a/b" ]: builtins.path walks directories only when the filter keeps them
  parents =
    f:
    let
      s = segments f;
    in
    genList (i: concatStringsSep "/" (genList (elemAt s) (i + 1))) (length s - 1);

  tree =
    files:
    let
      keep = listToAttrs (
        map (f: {
          name = f;
          value = true;
        }) (files ++ concatMap parents files)
      );
    in
    builtins.path {
      path = root;
      name = "build";
      filter = p: _: hasAttr (substring rootLength (stringLength p) p) keep;
    };
  # what bare `use x.nu` lines in nu text outside builder/ (inline phases, a package's own module)
  # reach in builder/: they resolve through the include path
  usedBy = text: filter (r: r != null) (map (resolve null) (refsIn text));
  # entries: builder modules by path under builder/ (what the script `use`s). modules: the
  # package's own .nu files. texts: inline phase bodies
  files =
    {
      entries,
      modules ? [ ],
      texts ? [ ],
    }:
    closure (entries ++ concatMap (m: usedBy (readFile m)) modules ++ concatMap usedBy texts);
in
{
  inherit files usedBy;
  for = args: tree (files args);
  includePath = t: "${t}:${t}/binfmt/${binfmt}";
}
