{ lib, pkgs, ... }:

{
  # Set Zsh as the global system default shell
  users.defaultUserShell = pkgs.zsh;

  # --- CLI Tool Packages & Integrations ---
  programs.zoxide = {
    enable = true;
    enableZshIntegration = true;
  };

  programs.fzf = {
    fuzzyCompletion = true;
  };

  programs.direnv = {
    enable = true;
    nix-direnv.enable = true;
    enableZshIntegration = true;
  };

  # --- Zsh Configuration (System-Wide, WSL-Headless Optimized) ---
  programs.zsh = {
    enable = true;
    enableCompletion = true;
    enableGlobalCompInit = true;
    enableLsColors = true;
    vteIntegration = true;

    # Syntax Highlighting Configurations
    syntaxHighlighting.enable = true;

    # Smart Auto-suggestions
    autosuggestions = {
      enable = true;
      async = true;
    };

    # Oh My Zsh Engine Setup
    ohMyZsh = {
      enable = true;
      plugins = [
        "git"
        "sudo"
        "colored-man-pages" # Adds readable ANSI syntax colors to manual pages
        "extract" # Universal unarchiver shortcut (extracts any extension type)
      ];
      theme = ""; # Starship draws the prompt
    };

    # Global Shell Aliases
    shellAliases = {
      # NixOS Administrative Actions
      nixclean = "sudo nix-collect-garbage && sudo nix-collect-garbage -d";

      # Modernized Core Utilities (Requires eza package)
      ls = "eza --icons=always --group-directories-first";
      ll = "eza -lh --icons=always --group-directories-first";
      la = "eza -lah --icons=always --group-directories-first";
      tree = "eza --tree --icons=always";

      # Bat Enhancements (Requires bat package)
      cat = "bat --style=plain --paging=never";
      less = "bat";
      preview = "bat --style=numbers --color=always";
    };

    # Custom Shell Environment Tweaks
    setOptions = [
      "HIST_IGNORE_DUPS"
      "HIST_IGNORE_SPACE"
      "SHARE_HISTORY"
    ];

    shellInit = ''
      # Modern interactive tab-completion menu navigation via arrow keys
      zstyle ':completion:*' menu select

      # Skip the Zsh new user configuration wizard
      zsh-newuser-install() { : }
    '';

    interactiveShellInit = ''
      # Manually source the history-substring-search script from the Nix store path
      source ${pkgs.zsh-history-substring-search}/share/zsh-history-substring-search/zsh-history-substring-search.zsh

      # Dedicated keybindings to navigate history via typed strings (Up/Down arrows)
      bindkey '^[[A' history-substring-search-up
      bindkey '^[[B' history-substring-search-down

      # Configure FZF environment variables safely inside the interactive layer
      export FZF_CTRL_T_OPTS="--preview 'bat --color=always --line-range :50 {}'"
    '';

    # The NixOS default prompt; Starship replaces it.
    promptInit = "";
  };

  # Two-line prompt in the style of the Powerlevel10k "lean" theme: colored
  # text, no background. Icons need a Nerd Font in the terminal.
  programs.starship = {
    enable = true;
    presets = [ "nerd-font-symbols" ];
    settings = {
      add_newline = true;
      format = lib.concatStrings [
        "[╭─](fg:242) $os$directory$git_branch$git_status"
        "$fill"
        "$status$cmd_duration$jobs$direnv$nix_shell$username$hostname$time"
        "$line_break[╰─](fg:242)$character"
      ];

      fill = { symbol = "·"; style = "fg:242"; };
      os = { disabled = false; style = "bold white"; format = "[$symbol]($style) "; };
      directory = { style = "bold blue"; format = "[$path]($style)[$read_only]($read_only_style) "; };
      git_branch = { style = "bold green"; format = "[$symbol$branch]($style) "; };
      git_status = { style = "bold yellow"; format = "([$all_status$ahead_behind]($style) )"; };

      # Shown only after a failed command.
      status = { disabled = false; symbol = "✘ "; format = " [$symbol$status]($style)"; };
      cmd_duration = { style = "yellow"; format = " [⏱ $duration]($style)"; };
      jobs.format = " [$symbol$number]($style)";
      direnv = { disabled = false; format = " [$symbol$loaded]($style)"; };
      nix_shell.format = " [$symbol$state]($style)";
      username.format = " [$user]($style)";
      hostname.format = "[@$hostname]($style)";
      time = { disabled = false; style = "fg:244"; format = " [$time]($style)"; };
      character = { success_symbol = " [❯](bold green)"; error_symbol = " [❯](bold red)"; };
    };
  };
}
