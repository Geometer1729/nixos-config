{ pkgs, lib, nixpkgsSource ? null, pluginSources }:
{
  # HACK: silences nixvim's warning that its release differs from nixpkgs'.
  # Remove when: the nixvim input follows the same release branch as nixpkgs
  # (both nixos-26.11 now) and the check passes for the standalone nvim too
  # (modules/flake-parts/neovim.nix).
  version.enableNixpkgsReleaseCheck = false;
  nixpkgs = lib.optionalAttrs (nixpkgsSource != null) {
    source = nixpkgsSource;
  };
  viAlias = true;
  vimAlias = true;
  opts.sessionoptions = [
    "blank"
    "buffers"
    "curdir"
    "folds"
    "help"
    "tabpages"
    "winsize"
    "winpos"
    "terminal"
    "localoptions"
  ];
  extraFiles."syntax/nbt.vim".source = ./syntax/nbt.vim;
  extraPackages = with pkgs; [
    tree-sitter # Required by nvim-treesitter for grammar compilation
    fd # Required by telescope for faster file finding
    curl # Required by nvim-treesitter for downloading parsers
    ripgrep # Required by telescope for live-grep
  ];
  # HACK: neovim (nixpkgs>=2026-03-24) uses luajit-env for require() resolution
  # instead of runtimepath, and nixvim dropped plugins' Lua dependencies from
  # it, so telescope could not find plenary; declare it here.
  # Upstream: nix-community/nixvim#4224
  # Remove when: the locked nixvim adds plugins' luaDependencies to the Lua env
  # (nix-community/nixvim#4224, closed 2026-03-29) and nvim-config-check passes without this.
  extraLuaPackages = ps: with ps; [ plenary-nvim ];
  # taskwiki runs on the python3 provider
  extraPython3Packages = ps: with ps; [ tasklib six packaging ];
  extraConfigLua =
    lib.strings.concatStrings
      (map
        (name: builtins.readFile "${./lua}/${name}")
        (builtins.attrNames (builtins.readDir ./lua))
      );
  plugins = {
    auto-session = {
      enable = true;
      settings = {
        args_allow_files_auto_save = true;
        auto_restore.__raw = ''vim.env.NVIM_AUTO_RESTORE == "1"'';
      };
    };
    telescope = {
      enable = true;
      extensions = {
        fzf-native.enable = true; # fzf query syntax: 'exact ^prefix suffix$ !negate
        live-grep-args.enable = true; # pass rg flags in live_grep: "foo" -t nix
      };
    };
    which-key.enable = true;
    web-devicons.enable = true;
    vim-surround.enable = true;
    direnv.enable = true;
    undotree.enable = true;
    fugitive.enable = true;
    startify.enable = true;
    vimtex = {
      enable = true;
      settings.view_method = "zathura_simple";
    };
    trouble.enable = true;
    tmux-navigator.enable = true;
    lazygit.enable = true;
    lualine.enable = true;
    treesitter = {
      enable = true;
      nixvimInjections = true;
      folding.enable = false;
      settings = {
        highlight.enable = true;
        indent.enable = true;
        ensureInstalled = [
          "lean"
          "lua"
          "vim"
          "vimdoc"
          "rust"
          "haskell"
          "nix"
          "typescript"
          "markdown"
          "markdown_inline"
          "c"
          "ocaml"
          "dhall"
        ];
      };
    };
  };
  extraPlugins = with pkgs.vimPlugins;
    [
      vim-hoogle
      vimwiki
      taskwiki
      render-markdown-nvim
      nerdtree
      purescript-vim
      (pkgs.vimUtils.buildVimPlugin
        {
          name = "telescope-vimwiki";
          src = pluginSources.telescope-vimwiki-nvim;
        })
      (pkgs.vimUtils.buildVimPlugin
        {
          name = "nvim-luaref";
          src = pluginSources.nvim-luaref;
        })
      (pkgs.vimUtils.buildVimPlugin
        {
          name = "ocaml.nvim";
          src = pluginSources.ocaml-nvim;
        })

      (pkgs.vimUtils.buildVimPlugin
        {
          name = "Recover.vim";
          src = pluginSources.recover-vim;
        })

      # LSP
      nvim-lspconfig
      # cmp
      nvim-cmp
      cmp-vsnip
      vim-vsnip
      cmp-nvim-lsp
      cmp-buffer
      cmp-path
      cmp-cmdline
      cmp-omni
    ];
}
