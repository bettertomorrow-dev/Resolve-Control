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
git -C "$fixture/remote" commit -q --allow-empty -m "Installed baseline"

root="$fixture/installation"
mkdir -p "$root/mappings/.app/Resolve Control.app"
git clone -q "$fixture/remote" "$root/source"
cp -- "$installer" "$root/update.sh"
for revision in {1..8}; do
  git -C "$fixture/remote" commit -q --allow-empty -m "Update fixture $revision"
done

export UPDATER_TEST_SCRIPT="$root/update.sh"
/usr/bin/expect <<'EXPECT'
set timeout 5
# A short terminal forces Git's default less pager to stop on the changelog.
spawn /bin/zsh -c {stty rows 5 columns 80; exec /bin/zsh "$1"} zsh $env(UPDATER_TEST_SCRIPT)
expect {
    -exact {Build and install this update? [Y/n]} { send "n\r" }
    timeout { puts stderr "Update confirmation did not appear without pager input."; exit 1 }
    eof { puts stderr "Updater exited before confirmation."; exit 1 }
}
expect eof
exit [lindex [wait] 3]
EXPECT
