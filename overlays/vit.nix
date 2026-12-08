_:
final: prev:
{
  # HACK: route taskwarrior2 package arguments to taskwarrior3 for this task setup:
  # nixpkgs' vit, tasklib and taskw (bugwarrior, modules/home/tasks/import.nix)
  # still take taskwarrior2.
  # Remove when: nixpkgs' vit, python3Packages.tasklib and python3Packages.taskw no
  # longer take a taskwarrior2 argument (nor anything else installed here).
  taskwarrior2 = final.taskwarrior3;

  # HACK: nixpkgs' tasklib still takes taskwarrior2; give it taskwarrior3.
  # Remove when: nixpkgs' python3Packages.tasklib no longer takes a taskwarrior2 argument.
  python3Packages = prev.python3Packages.override {
    overrides = _pythonSelf: pythonSuper: {
      tasklib = final.lib.warnIf (!(final.lib.functionArgs pythonSuper.tasklib.override ? taskwarrior2))
        "nixpkgs' tasklib no longer takes taskwarrior2: drop its override in overlays/vit.nix"
        (pythonSuper.tasklib.override {
          taskwarrior2 = final.taskwarrior3;
        });
    };
  };

  # HACK: nixpkgs' vit still takes taskwarrior2; give it taskwarrior3.
  # Remove when: nixpkgs' vit no longer takes a taskwarrior2 argument.
  vit = final.lib.warnIf (!(final.lib.functionArgs prev.vit.override ? taskwarrior2))
    "nixpkgs' vit no longer takes taskwarrior2: drop its override in overlays/vit.nix"
    ((prev.vit.override {
      taskwarrior2 = final.taskwarrior3;
    }).overrideAttrs (oldAttrs: {
      # HACK: vit's search (/ and ?) is case-sensitive; patch in re.IGNORECASE.
      # Upstream: vit-project/vit#208
      # Remove when: vit-project/vit#208 is closed with case-insensitive search released
      # in nixpkgs' vit (the patch then fails to apply or is redundant).
      patches = (oldAttrs.patches or [ ]) ++ [
        (final.writeText "vit-case-insensitive-search.patch" ''
          --- a/vit/application.py
          +++ b/vit/application.py
          @@ -538,7 +538,7 @@ class Application:

               def search_rows(self, term, start_index=0, reverse=False):
                   escaped_term = re.escape(term)
          -        search_regex = re.compile(escaped_term, re.MULTILINE)
          +        search_regex = re.compile(escaped_term, re.MULTILINE | re.IGNORECASE)
                   rows = self.table.rows
                   current_index = start_index
                   last_index = len(rows) - 1
        '')
      ];
    }));
}
