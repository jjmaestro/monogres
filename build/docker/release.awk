# Prints the active Debian release of build/MODULE.bazel, for the Makefile:
# "<version> <codename> <apt snapshot date> <its midnight UTC, in epoch secs>".
BEGIN { FS = "\"" }
/^RELEASES = \{$/ { table = 1 }
table && /^}$/ { table = 0 }
table && /^    "[0-9]+": \{$/ { version = $2 }
table && $2 == "codename" { codename[version] = $4 }
table && $2 == "apt_snapshot" { snapshot[version] = substr($4, 1, 8) }
/^RELEASE = RELEASES\["[0-9]+"\]$/ { active = $2 }

# Days from 1970-01-01 to a YYYYMMDD date, by Howard Hinnant's
# days_from_civil (http://howardhinnant.github.io/date_algorithms.html).
function days(ymd,   y, m, d, era, yoe, doy) {
  y = substr(ymd, 1, 4) + 0
  m = substr(ymd, 5, 2) + 0
  d = substr(ymd, 7, 2) + 0
  if (m <= 2) y--
  era = int(y / 400)
  yoe = y - era * 400
  doy = int((153 * (m > 2 ? m - 3 : m + 9) + 2) / 5) + d - 1
  return era * 146097 + yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy - 719468
}

END {
  if (!(active in codename) || !(active in snapshot)) exit 1
  print active, codename[active], snapshot[active], days(snapshot[active]) * 86400
}
