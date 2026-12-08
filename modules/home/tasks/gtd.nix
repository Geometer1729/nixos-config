{ lib, ... }:
let
  # Global mapping of column names to their display labels
  columnLabels = {
    id = "ID";
    "entry.age" = "Age";
    "start.age" = "Active";
    priority = "P";
    project = "Project";
    energy = "Energy";
    estimate = "Est";
    description = "Description";
    "description.count" = "Description";
    tags = "Tags";
    urgency = "Urg";
    annotations = "Waiting For";
    "opencode.indicator" = "S";
  };

  # Helper function to generate taskwarrior report configuration
  mkReport = { name, columns, filter, sort ? null, description ? "" }:
    {
      "report.${name}.description" = description;
      "report.${name}.columns" = lib.concatStringsSep "," columns;
      "report.${name}.labels" = lib.concatStringsSep "," (map (c: columnLabels.${c}) columns);
      "report.${name}.filter" = filter;
    } // lib.optionalAttrs (sort != null) {
      "report.${name}.sort" = sort;
    };

  # Convert reports attrset to taskwarrior config
  mkReports = reports:
    lib.foldl' lib.mergeAttrs { }
      (lib.mapAttrsToList (name: cfg: mkReport (cfg // { inherit name; })) reports);

  # Every report marks tasks that have a linked OpenCode session, after the ID.
  reports = lib.mapAttrs
    (_: report: report // { columns = [ "id" "opencode.indicator" ] ++ lib.remove "id" report.columns; })
    gtdReports;

  gtdReports = {
    # Everything with a linked OpenCode session (see opencode-start), except
    # what is blocked or waiting: those aren't in progress, whatever sessions they have.
    agents = {
      description = "Tasks with an OpenCode session, not blocked or waiting";
      columns = [ "id" "project" "description.count" "tags" "urgency" ];
      filter = "status:pending -BLOCKED -waiting opencode.any:";
      sort = "urgency-";
    };
    # What could be handed to an agent: the inbox and +agent tasks, without a session yet.
    startable = {
      description = "Inbox and agent tasks without an OpenCode session";
      columns = [ "id" "entry.age" "project" "description.count" "tags" "urgency" ];
      filter = "status:pending -BLOCKED -waiting opencode.none: ( ( -next -someday ) or +agent )";
      sort = "urgency-";
    };
    # What Brian can do away from the screen while agents work: home tasks
    # that are neither for an agent nor at the computer.
    idle = {
      description = "Home tasks away from the computer, for while agents work";
      columns = [ "id" "entry.age" "estimate" "project" "description.count" "urgency" ];
      filter = "status:pending +next +@home -@computer -agent -routine -waiting -BLOCKED";
      sort = "urgency-,entry+";
    };
    inbox = {
      description = "GTD Inbox - items to process";
      columns = [ "id" "entry.age" "description" ];
      filter = "status:pending -next -waiting -someday -BLOCKED";
      sort = "entry+";
    };
    next = {
      description = "GTD Next Actions";
      columns = [ "id" "start.age" "priority" "project" "energy" "estimate" "description.count" "tags" "urgency" ];
      filter = "+next -BLOCKED status:pending -@work";
      sort = "urgency-";
    };
    waiting = {
      description = "GTD Waiting For";
      columns = [ "id" "entry.age" "description.count" "annotations" ];
      filter = "+waiting status:pending";
      sort = "entry+";
    };
    someday = {
      description = "GTD Someday/Maybe";
      columns = [ "id" "entry.age" "project" "description.count" ];
      filter = "+someday status:pending -@work";
      sort = "entry+";
    };
    review = {
      description = "GTD Weekly Review";
      columns = [ "id" "project" "tags" "description.count" "urgency" ];
      filter = "status:pending";
      sort = "project+,urgency-";
    };
    computer = {
      description = "Tasks at computer";
      columns = [ "id" "priority" "energy" "estimate" "project" "description.count" "urgency" ];
      filter = "+next +@computer -BLOCKED status:pending";
      sort = "urgency-";
    };
    home = {
      description = "Tasks at home";
      columns = [ "id" "priority" "energy" "estimate" "project" "description.count" "urgency" ];
      filter = "+next +@home -BLOCKED status:pending";
      sort = "urgency-";
    };
    errands = {
      description = "Errands to run";
      columns = [ "id" "priority" "energy" "estimate" "project" "description.count" "urgency" ];
      filter = "+next +@errands -BLOCKED status:pending";
      sort = "urgency-";
    };
    work = {
      description = "Tasks at work";
      columns = [ "id" "priority" "energy" "estimate" "project" "description.count" "urgency" ];
      filter = "+next +@work -BLOCKED status:pending";
      sort = "urgency-";
    };
    high = {
      description = "High energy tasks";
      columns = [ "id" "estimate" "project" "description.count" "urgency" "tags" ];
      filter = "+next energy:H -BLOCKED status:pending";
      sort = "urgency-";
    };
    low = {
      description = "Low energy tasks";
      columns = [ "id" "estimate" "project" "description.count" "urgency" "tags" ];
      filter = "+next energy:L -BLOCKED status:pending";
      sort = "urgency-";
    };
  };
in
{
  # GTD helper scripts are packaged in scripts.nix alongside the task helpers.

  programs.taskwarrior.config = {
    # GTD User Defined Attributes
    "uda.energy.type" = "string";
    "uda.energy.label" = "Energy";
    "uda.energy.values" = "H,M,L";

    "uda.estimate.type" = "string";
    "uda.estimate.label" = "Est";

    # Urgency adjustments for GTD tags
    "urgency.user.tag.next.coefficient" = "5.0"; # Next actions are important
    "urgency.user.tag.waiting.coefficient" = "-2.0"; # Waiting items less urgent
    "urgency.user.tag.someday.coefficient" = "-5.0"; # Someday items not urgent

    # GTD Reports
  } // mkReports reports;

  # TODO these all feel kinda silly
  programs.zsh.shellAliases = {
    # GTD workflow aliases
    inbox = "task add"; # Quick capture to inbox
    review = "gtd-review"; # Weekly review
    stats = "gtd-stats"; # GTD overview stats



    # View specific lists
    tin-view = "task inbox"; # View inbox
    tnext = "task next"; # View next actions
    twait = "task waiting"; # View waiting items
    tsomeday = "task someday"; # View someday/maybe
    tproj = "task projects"; # View projects summary

    # Context-based views
    tcomputer = "task computer"; # Tasks at computer
    thome = "task home"; # Tasks at home
    terrands = "task errands"; # Errands to run
    twork = "task work"; # Tasks at work

    # Energy-based views
    thigh = "task high"; # High energy tasks
    tlow = "task low"; # Low energy tasks

    # Quick actions
    tnow = "task +next start"; # Start a next action
    tdone = "task done"; # Complete a task
  };
}
