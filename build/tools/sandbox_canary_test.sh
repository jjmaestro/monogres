#!/usr/bin/env bash
#
# Fails outside the empty chroot of the hermetic sandbox. The sandbox never
# mounts /etc/os-release, so a test that can see it sees the host. It catches
# what the flags can't, such as an override in .bazelrc.user or on the command
# line, or linux-sandbox without the hermetic flag.

if [[ -e /etc/os-release ]]; then
    echo "/etc/os-release is visible: this test ran outside the empty chroot." >&2
    exit 1
fi
