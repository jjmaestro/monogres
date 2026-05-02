#!/usr/bin/env bash
#
# Checks that every Bazel module under build/ imports the shared hermetic
# sandbox, build/.bazelrc.hermetic, through a symlink beside its .bazelrc. A
# module without the import runs on Bazel's default strategies, outside the
# empty chroot, and nothing else would say so.
#
# sysroots/examples stays outside on purpose: it is a standalone demo on its
# own toolchain.

set -euo pipefail

EXEMPT=" build/sysroots/examples "

status=0
while IFS= read -r module; do
    [[ ${EXEMPT} == *" ${module} "* ]] && continue
    if ! grep -qx 'import %workspace%/.bazelrc.hermetic' "${module}/.bazelrc" 2> /dev/null; then
        echo "${module}/.bazelrc: missing 'import %workspace%/.bazelrc.hermetic'" >&2
        status=1
    fi
    if [[ ! -f "${module}/.bazelrc.hermetic" ]]; then
        echo "${module}/.bazelrc.hermetic: missing, or not a link to build/.bazelrc.hermetic" >&2
        status=1
    fi
done < <(find build -name 'bazel-*' -prune -o -name MODULE.bazel -printf '%h\n' || true)

exit "${status}"
