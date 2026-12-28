#!/bin/sh
# Git without the settings of the person who runs the tests
export HOME=/nonexistent XDG_CONFIG_HOME=/nonexistent GIT_CONFIG_NOSYSTEM=1
for git in "$TEST_GIT" /Library/Developer/CommandLineTools/usr/bin/git /usr/bin/git; do [ -x "$git" ] && exec "$git" "$@"; done
