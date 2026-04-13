#!/usr/bin/env bash
#
# Check each flavor's introspect JSONs against the `metadata.introspect` map in
# its repo.json. A flavor that maps any must map every version, each with the
# same option sets; every mapped file must exist; and every JSON must be mapped,
# a `+test` variant through its base file.
#
#   introspect-coverage.sh <jq>

set -euo pipefail

jq=$1
status=0

problem() {
  echo "$1: $2" >&2
  status=1
}

shopt -s nullglob
for dir in build/catalog/*/introspect; do
  flavor=${dir%/introspect}
  repo=${flavor}/repo.json
  files=("${dir}"/*.json)
  if [[ ! -f ${repo} ]]; then
    ((${#files[@]} == 0)) || problem "${dir}" "introspect JSONs, but no ${repo}"
    continue
  fi

  # shellcheck disable=SC2016 # jq variables, not shell ones
  mismatches=$("${jq}" -r '
    (.metadata.introspect // {}) as $map
    | select($map != {})
    | ([$map[] | keys] | add | unique) as $sets
    | (.versions | keys[] | select($map[.] == null)
        | "version \(.) maps no introspect JSON"),
      ($map | to_entries[] | select((.value | keys) != $sets)
        | "version \(.key) maps \(.value | keys | join(", ")), not \($sets | join(", "))")
  ' "${repo}")
  while IFS= read -r line; do
    [[ -z ${line} ]] || problem "${repo}" "${line}"
  done <<< "${mismatches}"

  mapped=$("${jq}" -r '.metadata.introspect // {} | .[][] | sub(".*:"; "")' "${repo}")
  while IFS= read -r name; do
    [[ -z ${name} || -f ${dir}/${name} ]] || problem "${repo}" "maps ${name}, which does not exist"
  done <<< "${mapped}"
  for file in "${files[@]}"; do
    base=${file##*/}
    grep -qxF "${base/+test.json/.json}" <<< "${mapped}" || problem "${file}" "not in ${repo}"
  done
done

exit "${status}"
