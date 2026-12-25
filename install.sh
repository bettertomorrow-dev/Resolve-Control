#!/bin/zsh
# zsh parses this entire block before running it, including when piped from curl.
{
set -eu
setopt extended_glob

app_name='Resolve Control.app'
legacy_app_name='MIDI Mapper.app'
repo=${RESOLVE_CONTROL_REPO:-https://github.com/bettertomorrow-dev/Resolve-Control.git}
ref=
dry_run=false
mode=${0:t}
if [[ "$mode" == zsh && ! -t 0 ]]; then
  exec </dev/tty || { print -u2 'Run the installer in an interactive Terminal.'; exit 1; }
fi
approved=
destination=
repair=false
if [[ "$mode" == update.sh && ( "${1:-}" == --check || "${1:-}" == --check-details ) ]]; then
  root=${0:A:h}
  source_dir="$root/source"
  export GIT_TERMINAL_PROMPT=0
  if (( $# != 1 )) || [[ ! -d "$source_dir/.git" ]] ||
     ! current=$(git -C "$source_dir" rev-parse --verify HEAD) ||
     ! remote=$(git -C "$source_dir" ls-remote --exit-code origin refs/heads/main); then
    print error
    exit 1
  fi
  target=${remote%%$'\t'*}
  if [[ "$1" == --check-details ]]; then
    printf '%s %s\n' "$current" "$target"
  elif [[ "$target" == "$current" ]]; then
    print latest
  else
    print update_available
  fi
  exit 0
fi
while (( $# )); do
  case "$1" in
    --dry-run) dry_run=true ;;
    --destination)
      shift
      [[ "$mode" != update.sh && -n "${1:-}" ]] || exit 2
      destination=$1 ;;
    --repair-shortcut)
      [[ "$mode" != update.sh ]] || exit 2
      repair=true ;;
    --apply)
      shift
      if [[ "$mode" != update.sh || ${1:-} != [[:xdigit:]]## || ${#1} != 40 ]]; then
        print -u2 'Expected --apply followed by the approved 40-character commit ID.'
        exit 2
      fi
      approved=$1
      export GIT_TERMINAL_PROMPT=0 ;;
    --commit)
      shift
      if [[ "$mode" == update.sh || ${1:-} != [[:xdigit:]]## ]]; then
        print -u2 'Expected --commit followed by a full Git commit ID for installation.'
        exit 2
      fi
      ref=$1 ;;
    *) print -u2 "Unknown option: $1"; exit 2 ;;
  esac
  shift
done

die() { print -ru2 -- "$*"; exit 1; }

confirm() {
  local answer
  printf '%s ' "$1"
  IFS= read -r answer || return 1
  case "$answer" in
    [Yy]|[Yy][Ee][Ss]) return 0 ;;
    '') [[ "$2" == yes ]] ;;
    *) return 1 ;;
  esac
}

preflight() {
  [[ "$(uname -s)" == Darwin ]] || die 'Resolve Control requires macOS.'
  local compiler missing=0
  if ! compiler=$(xcrun --find swiftc 2>/dev/null) || ! "$compiler" --version >/dev/null 2>&1; then
    print -u2 'Swift is unavailable. Run xcode-select --install and finish Apple’s installation.'
    print -u2 'https://developer.apple.com/documentation/xcode/installing-the-command-line-tools/'
    missing=1
  fi
  if ! git --version >/dev/null 2>&1; then
    print -u2 'Git is unavailable. Install it with Apple’s Command Line Tools, then rerun the script.'
    missing=1
  fi
  (( missing == 0 ))
}

build() {
  local checkout=$1 destination=$2
  (cd "$checkout" && ./MIDI\ Mapper.command --self-test) || return
  # Keep the build artifact compatible with installers from the prerelease.
  mv "$checkout/.scratch/$legacy_app_name" "$destination"
}

installed_bundle() {
  local canonical="$root/$app_name"
  if [[ -d "$canonical" && ! -L "$canonical" ]]; then
    print -r -- "$canonical"
  elif [[ -d "$root/mappings/.app/$app_name" ]]; then
    print -r -- "$root/mappings/.app/$app_name"
  else
    print -r -- "$root/mappings/.app/$legacy_app_name"
  fi
}

require_app_closed() {
  local processes command
  local executable_dir="${live_app:A}/Contents/MacOS"
  processes=$(/bin/ps -axww -o command=) || die 'Could not check whether Resolve Control is open.'
  while IFS= read -r command; do
    case "$command" in
      "$executable_dir/ResolveControl"|"$executable_dir/ResolveControl "*|"$executable_dir/MIDIMapper"|"$executable_dir/MIDIMapper "*)
        die 'Quit the installed Resolve Control app before updating.' ;;
    esac
  done <<< "$processes"
}

offer_shortcut() {
  local applications="$HOME/Applications"
  local shortcut="$applications/$app_name"
  local bundle
  bundle=$(installed_bundle)
  if [[ -e "$shortcut" || -L "$shortcut" ]]; then
    print -r -- "Existing shortcut or app kept: $shortcut"
    print 'After moving the installation, check the old shortcut target. Remove the stale shortcut yourself, then rerun repair.'
  elif confirm "Create a shortcut at $shortcut? No sudo required. [y/N]" no; then
    mkdir -p "$applications"
    ln -sh "$bundle" "$shortcut" || die 'Could not create the shortcut.'
  fi
}

if [[ "$mode" == update.sh ]]; then
  root=${0:A:h}
  print -r -- "Update: $root"
else
  if [[ -z "$destination" ]] && ! $dry_run; then
    printf 'Installation folder [%s/Resolve Control] (enter . for this folder): ' "$HOME"
    IFS= read -r destination || exit 0
  fi
  destination=${destination:-"$HOME/Resolve Control"}
  if [[ "$destination" == '~/'* ]]; then destination="$HOME/${destination#\~/}"; fi
  root=${destination:A}
  print -r -- "Install: $root"
fi

if [[ -n "$ref" && ( ${#ref} != 40 || "$ref" != [[:xdigit:]]## ) ]]; then
  die 'Use a full 40-character commit ID.'
fi
if $repair; then
  bundle_dir="$(installed_bundle)/Contents/MacOS"
  [[ -x "$bundle_dir/ResolveControl" || -x "$bundle_dir/MIDIMapper" ]] ||
    die 'No installed Resolve Control bundle at this destination.'
  if ! $dry_run; then offer_shortcut; fi
  exit 0
fi
preflight || exit 1
if $dry_run; then
  print 'Preflight passed. No files written.'
  exit 0
fi

stage=
lock=
backup=
updater_backup=
launcher_backup=
live_app=
canonical_app=
cleanup() {
  if [[ -n "$backup" || -n "$updater_backup" || -n "$launcher_backup" ]] &&
     [[ "$(git -C "$source_dir" rev-parse HEAD 2>/dev/null)" == "$target" ]]; then
    backup= updater_backup= launcher_backup=
  fi
  if [[ -n "$updater_backup" && -e "$updater_backup" ]]; then
    mv -f -- "$updater_backup" "$root/update.sh" || return
  fi
  if [[ -n "$backup" && -e "$backup" ]]; then
    if [[ "$live_app" != "$canonical_app" && -L "$live_app" ]]; then
      rm -- "$live_app" || return
    fi
    if [[ -e "$canonical_app" ]]; then mv "$canonical_app" "$stage/rejected.app" || return; fi
    mv "$backup" "$live_app" || return
  fi
  if [[ -n "$launcher_backup" && -L "$launcher_backup" ]]; then
    mv -h "$launcher_backup" "$canonical_app" || return
  fi
  if [[ -n "$stage" ]]; then rm -rf -- "$stage"; fi
  if [[ -n "$lock" ]]; then rmdir "$lock"; fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ "$mode" == update.sh ]]; then
  source_dir="$root/source"
  live_app=$(installed_bundle)
  canonical_app="$root/$app_name"
  [[ -d "$source_dir/.git" && -d "$live_app" ]] || die 'Installation is incomplete.'
  mkdir "$root/.update-lock" || die 'Another update is running or left a lock.'
  lock="$root/.update-lock"
  [[ -z "$(git -C "$source_dir" status --porcelain --untracked-files=all)" ]] ||
    die 'Source has local edits. Back them up or stash them before updating.'
  current=$(git -C "$source_dir" rev-parse HEAD)
  git -C "$source_dir" fetch --no-tags origin refs/heads/main
  target=$(git -C "$source_dir" rev-parse FETCH_HEAD)
  print "Installed: $current"
  print "Stable main: $target"
  [[ "$current" != "$target" ]] || { print 'Already current.'; exit 0; }
  git -C "$source_dir" merge-base --is-ancestor "$current" "$target" ||
    die 'Source has local commits or main was rewritten. Update requires a fast-forward.'
  git --no-pager -C "$source_dir" log --oneline "$current..$target"
  print 'Each build has a new ad-hoc signature. After installation, the updater resets Accessibility for Resolve Control only.'
  print 'You must grant access again manually to use the bridge.'
  if [[ -n "$approved" ]]; then
    [[ "$approved" == "$target" ]] || die 'Stable main changed. Review the new commit before retrying.'
  else
    confirm 'Build and install this update? [Y/n]' yes || exit 0
  fi
  require_app_closed
  stage=$(mktemp -d "$root/.update.XXXXXXXX")
  git clone --quiet --no-checkout -- "$source_dir" "$stage/source"
  git -C "$stage/source" fetch --quiet "$source_dir" "$target"
  git -C "$stage/source" checkout --quiet --detach "$target"
  target_installer="$stage/source/install.sh"
  [[ -f "$target_installer" && ! -L "$target_installer" ]] ||
    die 'The selected revision does not contain an installer file.'
  cp -- "$target_installer" "$stage/new-updater" &&
    chmod +x "$stage/new-updater" &&
    /bin/zsh -n "$stage/new-updater" ||
    die 'The selected revision has an invalid updater.'
  build "$stage/source" "$stage/new.app" || die 'Mapper build or self-test failed.'
  [[ "$(git -C "$source_dir" rev-parse HEAD)" == "$current" &&
     -z "$(git -C "$source_dir" status --porcelain --untracked-files=all)" ]] ||
    die 'Source changed during the build. Rerun the updater.'
  require_app_closed
  cp -p -- "$root/update.sh" "$stage/previous-updater" || die 'Could not back up the updater.'
  if [[ "$live_app" != "$canonical_app" && ( -e "$canonical_app" || -L "$canonical_app" ) ]]; then
    [[ -L "$canonical_app" && "${canonical_app:A}" == "${live_app:A}" ]] ||
      die 'The new app path is occupied.'
    launcher_backup="$stage/previous-launcher"
    mv -h "$canonical_app" "$launcher_backup" || die 'Could not back up the app shortcut.'
  fi
  backup="$stage/previous.app"
  mv "$live_app" "$backup" || die 'Could not back up the app.'
  mv "$stage/new.app" "$canonical_app" || die 'Could not replace the app.'
  if [[ "$live_app" != "$canonical_app" ]]; then
    ln -s "../../$app_name" "$live_app" || die 'Could not preserve shortcuts to the previous app path.'
  fi
  updater_backup="$stage/previous-updater"
  mv -f -- "$stage/new-updater" "$root/update.sh" || die 'Could not replace the updater.'
  git -C "$source_dir" merge --ff-only --no-overwrite-ignore "$target" || die 'Could not update the source checkout.'
  backup= updater_backup= launcher_backup=
  print "Updated to $target."
  if ! /usr/bin/tccutil reset Accessibility io.github.bettertomorrow-dev.resolve-control; then
    print -u2 'Update installed, but Accessibility reset failed. Before opening Resolve Control, run:'
    print -u2 '/usr/bin/tccutil reset Accessibility io.github.bettertomorrow-dev.resolve-control'
    print -ru2 -- "Then open $canonical_app and click Request Accessibility Access."
    exit 1
  fi
  print 'Accessibility reset. Click Request Accessibility Access and grant access manually.'
  /usr/bin/open -n "$canonical_app" ||
    print -ru2 -- "Update installed. Open $canonical_app manually to launch it."
  exit 0
fi

check_destination() {
  if [[ -e "$root" || -L "$root" ]]; then
    local -a contents=( "$root"/*(DN) )
    [[ -d "$root" && ${#contents} == 0 ]] ||
      die "Destination is occupied: $root. Use its update.sh or choose an empty folder."
  fi
}

check_destination
if [[ -z "$ref" ]]; then
  remote=$(git ls-remote --exit-code "$repo" refs/heads/main) ||
    die 'Could not resolve the latest commit on main.'
  ref=${remote%%$'\t'*}
fi
print -r -- "Version: $ref"
confirm 'Install here? [Y/n]' yes || exit 0
mkdir -p "${root:h}"
stage=$(mktemp -d "${root:h}/.resolve-control.XXXXXXXX")
git clone --no-checkout --branch main -- "$repo" "$stage/source"
git -C "$stage/source" checkout --detach "$ref"
mkdir -p "$stage/mappings"
build "$stage/source" "$stage/$app_name" || die 'Mapper build or self-test failed.'
[[ -f "$stage/source/install.sh" && ! -L "$stage/source/install.sh" ]] ||
  die 'The selected revision does not contain an installer file.'
cp -- "$stage/source/install.sh" "$stage/update.sh"
chmod +x "$stage/update.sh"
check_destination
mkdir -p "$root"
mv -n "$stage/"* "$root/"
local_remaining=( "$stage"/*(DN) )
(( ${#local_remaining} == 0 )) || die 'Destination changed during installation.'
print -r -- "Installed: $root"
offer_shortcut
print 'For bridge setup and Accessibility, see source/README.md. Bridge activation is manual.'
if confirm 'Open Resolve Control now? [y/N]' no; then
  /usr/bin/open "$root/$app_name"
fi
exit 0
}
