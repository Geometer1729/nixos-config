{ config, lib, pkgs, ... }:
let
  cfg = config.tasks.import;
  py = pkgs.python3Packages;

  # HACK: nixpkgs builds taskw against Taskwarrior 2, so bugwarrior would write
  # pending.data files that Taskwarrior 3 never reads. overlays/vit.nix already
  # routes taskwarrior2 to taskwarrior3, so this is redundant while that stays.
  # Remove when: nixpkgs' python3Packages.taskw takes taskwarrior3 instead of taskwarrior2.
  taskw = (py.taskw.override { taskwarrior2 = config.programs.taskwarrior.package; }).overridePythonAttrs (old: {
    # HACK: taskw's bracket-matching filter test fails against Taskwarrior 3;
    # bugwarrior only filters on URLs.
    # Remove when: taskw's test_filtering_brace passes against the
    # Taskwarrior 3 nixpkgs ships (a taskw release newer than 2.0.0).
    disabledTests = (old.disabledTests or [ ]) ++ [ "test_filtering_brace" ];
  });
  bugwarrior = py.bugwarrior.override { inherit taskw; };
  slackTodos = py.buildPythonPackage {
    pname = "bugwarrior-slack-todos";
    version = "0.1.0";
    pyproject = true;
    src = ./slack-todos;
    build-system = [ py.setuptools ];
    dependencies = [ bugwarrior ];
    # Importing bugwarrior creates a cache directory in HOME.
    preBuild = "export HOME=$TMPDIR";
    pythonImportsCheck = [ "bugwarrior_slack_todos" ];
  };
  # Bugwarrior finds services through entry points, so the plugin has to share its environment.
  bugwarriorEnv = py.python.withPackages (_: [ slackTodos ]);

  # Imports skip the inbox: each lands already triaged into a GTD list, with
  # contexts, and +agent so the startable report offers it to an agent.
  contexts = [ "agent" "@computer" "@home" ];
  # A ready PR waits on its reviewers; a draft is still mine to finish.
  prTags = contexts ++ [ "{{ 'next' if githubdraft else 'waiting' }}" ];

  github = {
    service = "github";
    login = "Geometer1729";
    # gh's own login token. A narrower one buys nothing: narvi can already
    # SSH into every host as root.
    token = "@oracle:eval:cat /run/secrets/github_token";
    include_user_repos = false;
    include_user_issues = false;
    default_priority = "";
    description_template = "{{githubrepo}}#{{githubnumber}}: {{githubtitle}}";
  };

  settings = {
    general = {
      targets = [ "linear" "work_prs" "work_reviews" "personal_prs" "slack_todos" ];
      annotation_comments = false;
      # Set on import only, so triage edits stick.
      static_fields = [ "priority" "project" ];
      merge_tags = false;
    };
    linear = {
      service = "linear";
      api_token = "@oracle:eval:cat /run/secrets/linear_api_key";
      # task-import fills this in; this repo is public.
      only_if_assigned = "@LINEAR_EMAIL@";
      status_types = [ "unstarted" "started" ];
      add_tags = [ "@work" "next" ] ++ contexts;
      default_priority = "";
      description_template = "{{linearidentifier}}: {{lineartitle}}";
    };
    # Slack's To-dos tab. task-import checks a to-do off in Slack once its
    # task is done, so the pull doesn't reopen it.
    slack_todos = {
      service = "slacktodos";
      # HACK: Slack has no public API for To-dos, so the slacktodos service
      # (slack-todos/) reads them with the client's internal saved.list method,
      # which needs a browser session copied out of the desktop app by
      # slack-session-save; bot and OAuth tokens get not_allowed_token_type.
      # Remove when: Slack's public Web API lists To-dos for an OAuth or bot token.
      token = "@oracle:eval:cat /run/secrets/slack_session_token";
      cookie = "@oracle:eval:cat /run/secrets/slack_session_cookie";
      # Older to-dos were reviewed by hand on 2026-12-03.
      since = "2026-11-19";
      add_tags = [ "@work" "next" ] ++ contexts;
      default_priority = "";
      # The first line of a message is a poor task name, so a rename has to stick.
      static_fields = [ "description" ];
    };
    # Scoped by owner: author:@me alone also finds stale PRs at old jobs.
    work_prs = github // {
      query = "is:open is:pr author:@me org:geosurge-ai";
      add_tags = [ "@work" ] ++ prTags;
    };
    # Completes by itself once reviewed, by dropping out of the query.
    work_reviews = github // {
      query = "is:open is:pr review-requested:@me org:geosurge-ai";
      add_tags = [ "@work" "next" ] ++ contexts;
      description_template = "Review ${github.description_template}";
    };
    personal_prs = github // {
      query = "is:open is:pr author:@me user:Geometer1729";
      add_tags = prTags;
      project_template = "{{ 'conf' if githubrepo == 'Geometer1729/nixos-config' else project }}";
    };
  };
  configFile = (pkgs.formats.toml { }).generate "bugwarrior.toml" settings;

  udas = pkgs.runCommand "bugwarrior-udas" { nativeBuildInputs = [ bugwarriorEnv ]; } ''
    touch taskrc
    HOME=$PWD TASKRC=$PWD/taskrc BUGWARRIORRC=${configFile} bugwarrior uda > $out
  '';
in
{
  options.tasks.import.enable = lib.mkEnableOption "importing Linear issues, GitHub PRs and Slack To-dos into Taskwarrior";

  config = lib.mkMerge [
    {
      # Every host, so imported tasks can be filtered and shown anywhere.
      programs.taskwarrior.extraConfig = "include ${udas}";
      # When task-import tagged an issue +waiting on sub-issues assigned to
      # other people; a +waiting without it was set by hand and stays.
      programs.taskwarrior.config = {
        "uda.importwaiting.type" = "date";
        "uda.importwaiting.label" = "Import Waiting";
      };

      scripts.tasks.overrides.slack-session-save.extras = with pkgs; [
        (python3.withPackages (p: [ p.plyvel p.cryptography ]))
        jq
        sops
        ssh-to-age
      ];

      scripts.tasks.overrides.task-import = {
        inherit (cfg) enable;
        extras = [ bugwarriorEnv ];
        runtimeEnv.BUGWARRIOR_CONFIG = "${configFile}";
      };
    }
    (lib.mkIf cfg.enable {
      systemd.user.services.task-import = {
        Unit = {
          Description = "Import Linear issues, GitHub PRs and Slack To-dos into Taskwarrior";
          After = [ "network-online.target" ];
          # Three tries, then fail: a GitHub blip passes unseen, an outage
          # or a revoked token still fails. Timer starts are 10min apart,
          # so at most two fall in the window.
          StartLimitIntervalSec = "15min";
          StartLimitBurst = 3;
        };
        Service = {
          Type = "oneshot";
          ExecStart = "${config.scripts.tasks.packages.task-import}/bin/task-import";
          Restart = "on-failure";
          RestartSec = "2min";
        };
      };

      systemd.user.timers.task-import = {
        Unit.Description = "Import Linear issues, GitHub PRs and Slack To-dos every 10 minutes";
        Timer = {
          OnBootSec = "2min";
          OnUnitActiveSec = "10min";
        };
        Install.WantedBy = [ "timers.target" ];
      };
    })
  ];
}
