#!/usr/bin/env bash
# mesh-roles.sh -- the roles a node may hold from its own setup (PROTOCOL 2).
# A node holds only the non-project roles: librarian, archiver and
# email-monitor (one node each) and the general worker roles (any number).
# Pod roles (swe.*) are never node roles: a pod task names its role in
# pod_role: (PROTOCOL 5), whatever the claiming node's setup lists.
#
# Usage: mesh-roles.sh <ROLES_CSV>
# Stdout: the list less every swe.* entry and every empty one, order kept,
#         comma-joined, spaces around an entry dropped (an empty line when
#         nothing is left).
# Stderr: one line per dropped pod role, exactly
#         `<role> is a pod role, which nodes no longer hold`.
# Exit:   0; 2 for a usage error.
# Read-only. Portable: bash 3.2+, no external tool beyond printf.
set -u

if [ $# -ne 1 ]; then
  echo "usage: mesh-roles.sh <ROLES_CSV>" >&2
  exit 2
fi

out=""
rest="$1,"
while [ -n "$rest" ]; do
  r=${rest%%,*}
  rest=${rest#*,}
  r=${r#"${r%%[![:space:]]*}"}  # spaces off the front
  r=${r%"${r##*[![:space:]]}"}  # and off the back
  case "$r" in
    "") ;;
    swe.*) printf '%s is a pod role, which nodes no longer hold\n' "$r" >&2 ;;
    *) out="$out${out:+,}$r" ;;
  esac
done
printf '%s\n' "$out"
exit 0
