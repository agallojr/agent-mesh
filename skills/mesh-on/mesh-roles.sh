#!/usr/bin/env bash
# mesh-roles.sh -- the roles a node may hold from its own setup (PROTOCOL 2).
# A node holds only the mesh's own roles: mesh.librarian (or
# mesh.librarian.<label>, a space's own librarian) and mesh.email-monitor,
# one node each. Pod roles (swe.*) are never node roles: a pod task names its
# role in pod_role: (PROTOCOL 5), whatever the claiming node's setup lists.
# A node is addressed by name through its inbox, never by a role.
#
# Usage: mesh-roles.sh <ROLES_CSV>
# Stdout: the mesh roles of the list, order kept, comma-joined, spaces around
#         an entry dropped (an empty line when nothing is left).
# Stderr: one line per dropped entry: a pod role gives exactly
#         `<role> is a pod role, which nodes no longer hold`; any other
#         non-mesh role gives exactly `<role> is an unknown role`.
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
    mesh.librarian|mesh.librarian.?*|mesh.email-monitor)
      out="$out${out:+,}$r" ;;
    swe.*) printf '%s is a pod role, which nodes no longer hold\n' "$r" >&2 ;;
    *) printf '%s is an unknown role\n' "$r" >&2 ;;
  esac
done
printf '%s\n' "$out"
exit 0
