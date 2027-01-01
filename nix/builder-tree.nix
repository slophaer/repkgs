# The part of builder/ that one package can load, so that an edit of cmake.luau does not rebuild what uses autotools.
# `require` takes fixed strings only. The exception is main.luau, which loads the build systems in `uses`
let
  inherit (builtins)
    attrNames
    concatMap
    elemAt
    filter
    genericClosure
    isList
    listToAttrs
    match
    readDir
    readFile
    split
    ;
  root = ../builder;
  luauIn =
    dir:
    map (n: dir + elemAt (match "(.*)\\.luau" n) 0) (
      filter (n: match ".*\\.luau" n != null) (attrNames (readDir (root + "/${dir}")))
    );
  names =
    text:
    map (m: elemAt m 0) (
      filter isList (split "require *\\(? *[\"']((\\.\\.?|@builder)/[^\"']+)[\"']" text)
    );
  # "./x" in systems/y is systems/x, "../x" there and "@builder/x" anywhere are x
  resolve =
    dir: name:
    let
      same = match "\\./(.*)" name;
    in
    if same != null then dir + elemAt same 0 else elemAt (match "(\\.\\.|@builder)/(.*)" name) 1;
  # module -> what it requires. Read once for the whole set
  graph = listToAttrs (
    concatMap
      (
        dir:
        map (m: {
          name = m;
          value = map (resolve dir) (names (readFile (root + "/${m}.luau")));
        }) (luauIn dir)
      )
      [
        ""
        "systems/"
      ]
  );
  reach =
    roots:
    map (e: e.key) (genericClosure {
      startSet = map (key: { inherit key; }) roots;
      operator =
        e: map (key: { inherit key; }) (graph.${e.key} or (throw "builder/: no module ${e.key}"));
    });
  below = builtins.stringLength (toString root);
  treeOf =
    roots:
    let
      wanted = listToAttrs (
        map (m: {
          name = "/${m}.luau";
          value = null;
        }) (reach roots)
      );
    in
    builtins.path {
      path = root;
      name = "build";
      filter =
        p: type:
        let
          rel = builtins.substring below (-1) p;
        in
        if type == "directory" then
          rel == "/systems"
        else
          wanted ? ${rel} || (match ".*\\.luau" rel == null);
    };
  # Most packages have one build system and require nothing themselves, so they share these
  plain = treeOf [ "main" ];
  ofSystem = listToAttrs (
    map (name: {
      inherit name;
      value = treeOf [
        "main"
        name
      ];
    }) (luauIn "systems/")
  );
in
# `texts`: the modules beside package.nix and the inline phases
{ uses, texts }:
let
  own = concatMap (
    n:
    let
      m = match "@builder/(.*)" n;
    in
    if m == null then [ ] else m
  ) (concatMap names texts);
  systems = map (u: "systems/${u}") uses;
in
if own == [ ] && uses == [ ] then
  plain
else if own == [ ] && builtins.length uses == 1 then
  ofSystem.${builtins.head systems}
else
  treeOf ([ "main" ] ++ systems ++ own)
