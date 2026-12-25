#!/bin/zsh
set -eu

installer=${1:-"${0:A:h:h}/install.sh"}
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT

unset GIT_PAGER PAGER LESS
export TERM=xterm GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
git init -q -b main "$fixture/remote"
git -C "$fixture/remote" config user.name "Updater test"
git -C "$fixture/remote" config user.email "fixture@example.invalid"
touch "$fixture/remote/install.sh" "$fixture/remote/MIDI Mapper.command"
chmod +x "$fixture/remote/MIDI Mapper.command"
git -C "$fixture/remote" add .
git -C "$fixture/remote" commit -q -m "Installed baseline"

root="$fixture/installation"
app="$root/Resolve Control.app/Contents"
mkdir -p "$root/mappings" "$app/MacOS"
touch "$app/MacOS/ResolveControl"
chmod +x "$app/MacOS/ResolveControl"
plutil -create xml1 "$app/Info.plist"
plutil -insert CFBundleIdentifier -string io.github.bettertomorrow-dev.resolve-control "$app/Info.plist"
git clone -q "$fixture/remote" "$root/source"
export RESOLVE_CONTROL_REPO="$fixture/remote"
for revision in {1..8}; do
  git -C "$fixture/remote" commit -q --allow-empty -m "Update fixture $revision"
done

export UPDATER_TEST_SCRIPT="$installer" UPDATER_TEST_ROOT="$root"
/usr/bin/expect <<'EXPECT'
set timeout 5
# A short terminal forces Git's default less pager to stop on the changelog.
spawn /bin/zsh -c {stty rows 5 columns 80; exec /bin/zsh "$1" --destination "$2"} zsh $env(UPDATER_TEST_SCRIPT) $env(UPDATER_TEST_ROOT)
expect {
    -exact {Build and install this update? [y/N]} { send "n\r" }
    timeout { puts stderr "Update confirmation did not appear without pager input."; exit 1 }
    eof { puts stderr "Updater exited before confirmation."; exit 1 }
}
expect eof
exit [lindex [wait] 3]
EXPECT
