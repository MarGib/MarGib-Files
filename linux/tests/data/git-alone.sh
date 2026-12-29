#!/bin/sh
# Git without the settings of the person who runs the tests
export HOME=/nonexistent XDG_CONFIG_HOME=/nonexistent GIT_CONFIG_NOSYSTEM=1
exec "${TEST_GIT:-/usr/bin/git}" "$@"
