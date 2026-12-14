#!/usr/bin/env bash
# Create an isolated Emacs configuration with Workbench.
#
#   curl -fsSL https://raw.githubusercontent.com/bes-dev/emacs-harness.el/main/modules/workbench/bootstrap.sh | bash
#
# Creates the directory (refusing to touch an existing config), writes a
# minimal init.el and the first extension — workbench on C-c g — and makes the
# directory a git repository: every extension is a commit, so the root must be one.
# Override the target with EMACS_D=/path.

set -euo pipefail

EMACS_D="${EMACS_D:-$HOME/.emacs.d}"

# Emacs reads the first of these it finds, so a config in any of them is a
# living one — and a new ~/.emacs.d would be read instead of ~/.config/emacs.
if [ -e "$EMACS_D/init.el" ] || [ -e "$HOME/.emacs" ] || [ -e "$HOME/.emacs.el" ] ||
   { [ "$EMACS_D" = "$HOME/.emacs.d" ] && [ -e "${XDG_CONFIG_HOME:-$HOME/.config}/emacs" ]; }; then
  echo "workbench: an Emacs configuration already exists here — refusing to touch a living config." >&2
  echo "workbench: to try the empty-dashboard experiment anyway: EMACS_D=/tmp/dashboard $0 && emacs --init-directory /tmp/dashboard" >&2
  exit 1
fi

command -v git >/dev/null || { echo "workbench: git is required." >&2; exit 1; }
command -v emacs >/dev/null || { echo "workbench: emacs not found on PATH." >&2; exit 1; }
emacs --batch --eval '(kill-emacs (if (< emacs-major-version 29) 1 0))' ||
  echo "workbench: warning — this init.el uses package-vc-install (Emacs 29+); on 28 clone the repo and use load-path instead." >&2
command -v elmee >/dev/null ||
  echo "workbench: warning — elmee is not on PATH; install it from https://github.com/bes-dev/elmee." >&2

mkdir -p "$EMACS_D/workbench.d"
cat > "$EMACS_D/init.el" <<'EOF'
;;; init.el --- An empty dashboard -*- lexical-binding: t; -*-

;;; Commentary:
;; Workbench loads managed extensions from workbench.d/.

;;; Code:

(require 'package)
;; Enable MELPA for optional packages.
(add-to-list 'package-archives '("melpa" . "https://melpa.org/packages/") t)
(unless (bound-and-true-p package--initialized) (package-initialize))

;; What Emacs writes for itself goes in a file of its own, not in this one.
(setq custom-file (locate-user-emacs-file "custom.el"))
(load custom-file t t)

EOF

# A development checkout can be used without publishing either package.
workbench_dir="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
harness_dir="${HARNESS_DIR:-$workbench_dir/../..}"
if [[ -f "$workbench_dir/workbench.el" && -f "$harness_dir/emacs-harness.el" ]]; then
  WORKBENCH_DIR="$workbench_dir" HARNESS_DIR="$harness_dir" emacs -Q --batch --eval '
    (dolist (name (list "HARNESS_DIR" "WORKBENCH_DIR"))
      (prin1 (list (quote add-to-list) (quote (quote load-path))
                   (expand-file-name (getenv name))))
      (terpri))' >> "$EMACS_D/init.el"
else
  cat >> "$EMACS_D/init.el" <<'EOF'
(unless (package-installed-p 'emacs-harness)
  (package-vc-install
   (or (getenv "EMACS_HARNESS_URL")
       "https://github.com/bes-dev/emacs-harness.el")))
(require 'emacs-harness)
(emacs-harness-use 'workbench)
EOF
fi

cat >> "$EMACS_D/init.el" <<'EOF'

;; Keep the default confirmation policy for configuration changes.

;; Load managed configuration files.
(require 'workbench-extension)
(workbench-extension-load)

;;; init.el ends here
EOF

cat > "$EMACS_D/workbench.d/workbench-keys.el" <<'EOF'
;;; workbench-keys.el --- the first extension -*- lexical-binding: t; -*-

(autoload 'workbench-command-map "workbench" nil t 'keymap)

(workbench-extension workbench-keys
  "Workbench on C-c g. Use g for requests, c for chat, l for the dashboard and u for undo."
  (workbench-key global-map "C-c g" 'workbench-command-map))
EOF

# What Emacs writes for itself is not configuration, and not git's to keep.
cat > "$EMACS_D/.gitignore" <<'EOF'
# What Emacs and its packages write for themselves; not configuration.
/elpa/
/eln-cache/
/straight/
/elpaca/
/auto-save-list/
/transient/
/url/
/.cache/
/tramp
/recentf
/places
/history
/savehist
/bookmarks
/projects
/network-security.data
*.elc
*~
\#*#
# Written by Custom, which this dashboard keeps out of init.el.
/custom.el
EOF

# Extensions are commits: the config root must be a git repository.
git -C "$EMACS_D" init -q
git -C "$EMACS_D" add .gitignore init.el workbench.d/workbench-keys.el
git -C "$EMACS_D" commit -qm "workbench: an empty dashboard" ||
  git -C "$EMACS_D" -c user.name=workbench -c user.email=workbench@localhost \
      commit -qm "workbench: an empty dashboard"

cat <<EOF
workbench: dashboard ready at $EMACS_D

Next:
  1. Make sure elmee is installed: https://github.com/bes-dev/elmee
  2. Launch Emacs. The first start loads Workbench and Emacs Harness.
  3. Open the dashboard with C-c g l or start a request with C-c g g.
EOF
