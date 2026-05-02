# Prints the active Debian release of build/MODULE.bazel, for the Makefile:
# "<version> <codename> <apt snapshot date>".
BEGIN { FS = "\"" }
/^RELEASES = \{$/ { table = 1 }
table && /^}$/ { table = 0 }
table && /^    "[0-9]+": \{$/ { version = $2 }
table && $2 == "codename" { codename[version] = $4 }
table && $2 == "apt_snapshot" { snapshot[version] = substr($4, 1, 8) }
/^RELEASE = RELEASES\["[0-9]+"\]$/ { active = $2 }
END {
  if (!(active in codename) || !(active in snapshot)) exit 1
  print active, codename[active], snapshot[active]
}
