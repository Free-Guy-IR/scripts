#!/usr/bin/env bash
set -uo pipefail

SCRIPTS_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

for tool in python3 openssl curl; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "FAIL: $tool is needed to check how the scripts handle a stalled download"
        exit 1
    fi
done

PG_NODE_CALL="$WORK_DIR/pg-node-call.sh"
cat >"$PG_NODE_CALL" <<'EOF'
ROOT="$1"
WORK="$2"
shift 2
call=("$@")
set --
export PG_NODE_SOURCE_ONLY=true
export APP_NAME=pg-node-stall-test
export APP_DIR="$WORK/app" DATA_DIR="$WORK/data" APP_TMP_DIR="$WORK/tmp"
mkdir -p "$APP_DIR" "$DATA_DIR" "$APP_TMP_DIR"
unset PG_NODE_SCRIPT_DIR
curl() { return 7; }
source "$ROOT/pg-node.sh"
unset -f curl
if [ "$(type -t curl)" != file ]; then
    echo "curl is not the curl program"
    exit 99
fi
check_running_as_root() { :; }
identify_the_operating_system_and_architecture() { ARCH=64; }
"${call[@]}"
EOF

CASES=()

add_case() {
    local name="$1" mode="$2" shortest="$3" longest="$4"
    local case_dir="$WORK_DIR/cases/$name"
    mkdir -p "$case_dir/work"
    {
        printf 'set -u\n'
        printf 'ROOT=%q\n' "$SCRIPTS_ROOT"
        printf 'WORK=%q\n' "$case_dir/work"
        printf 'PG_NODE_CALL=%q\n' "$PG_NODE_CALL"
        cat
    } >"$case_dir/run.sh"
    CASES+=("$name" "$mode" "$shortest" "$longest" "$case_dir/run.sh")
}

for script in pg-node.sh pasarguard.sh; do
    add_case "${script%.sh}-every-command" stall 15 45 <<EOF
mkdir -p "\$WORK/installed"
cp "\$ROOT/$script" "\$WORK/installed/$script"
unset PG_NODE_SCRIPT_DIR
status=0
bash "\$WORK/installed/$script" version-script >"\$WORK/output" 2>&1 || status=\$?
echo "$script installed without its libraries next to it exited \$status: \$(tail -n 1 "\$WORK/output")"
EOF
done

for pair in pg-node.sh:bootstrap_pg_node_shared_libs pasarguard.sh:bootstrap_pasarguard_shared_libs; do
    script="${pair%%:*}"
    function_name="${pair#*:}"
    for mode in stall trickle; do
        if [ "$mode" = stall ]; then
            bounds=(15 45)
        else
            bounds=(50 85)
        fi
        add_case "${script%.sh}-library-refresh-$mode" "$mode" "${bounds[@]}" <<EOF
installed="\$WORK/installed-lib"
mkdir -p "\$installed"
definition="\$(sed -n '/^REQUIRED_SHARED_LIBS=/p;/^$function_name() {\$/,/^}\$/p' "\$ROOT/$script")"
case "\$definition" in
*'"/usr/local/lib/pasarguard-scripts/lib"'*) ;;
*)
    echo "$script no longer refreshes its libraries into /usr/local/lib/pasarguard-scripts/lib"
    exit 1
    ;;
esac
eval "\${definition//\/usr\/local\/lib\/pasarguard-scripts\/lib/\$installed}"
if ! declare -F $function_name >/dev/null || [ -z "\${REQUIRED_SHARED_LIBS:-}" ]; then
    echo "$script no longer defines $function_name and REQUIRED_SHARED_LIBS"
    exit 1
fi
for lib in \$REQUIRED_SHARED_LIBS; do
    printf 'installed copy of %s\n' "\$lib" >"\$installed/\$lib"
done
before="\$(cat "\$installed"/*)"
if $function_name; then
    echo "$function_name reported success although the server never sent a library"
    exit 1
fi
if [ "\$(cat "\$installed"/*)" != "\$before" ]; then
    echo "$function_name changed the installed libraries"
    exit 1
fi
echo "$function_name gave up and kept the installed libraries"
EOF
    done
done

add_case library-update stall 25 60 <<'EOF'
export APP_TMP_DIR="$WORK/tmp"
export SHARED_LIB_INSTALL_DIR="$WORK/installed-lib"
mkdir -p "$APP_TMP_DIR" "$SHARED_LIB_INSTALL_DIR"
source "$ROOT/lib/common.sh"
source "$ROOT/lib/github.sh"
for lib in common.sh system.sh docker.sh github.sh; do
    printf 'installed copy of %s\n' "$lib" >"$SHARED_LIB_INSTALL_DIR/$lib"
done
before="$(cat "$SHARED_LIB_INSTALL_DIR"/*)"
if install_shared_libs_from_repo Free-Guy-IR/scripts common.sh system.sh docker.sh github.sh; then
    echo "install_shared_libs_from_repo reported success although the server never sent a library"
    exit 1
fi
if [ "$(cat "$SHARED_LIB_INSTALL_DIR"/*)" != "$before" ]; then
    echo "install_shared_libs_from_repo changed the installed libraries"
    exit 1
fi
echo "install_shared_libs_from_repo gave up and kept the installed libraries"
EOF

add_case script-update stall 25 60 <<'EOF'
export APP_TMP_DIR="$WORK/tmp"
mkdir -p "$APP_TMP_DIR"
source "$ROOT/lib/common.sh"
source "$ROOT/lib/github.sh"
if github_install_script_from_repo Free-Guy-IR/scripts pg-node.sh pg-node-stall-test; then
    echo "github_install_script_from_repo reported success although the server never sent the script"
    exit 1
fi
echo "github_install_script_from_repo gave up"
EOF

add_case node-version-latest stall 25 60 <<'EOF'
status=0
bash "$PG_NODE_CALL" "$ROOT" "$WORK" check_node_version_exists latest || status=$?
[ "$status" -ne 99 ] || exit 1
echo "check_node_version_exists latest returned $status"
EOF

add_case node-version-pre-release stall 50 90 <<'EOF'
status=0
bash "$PG_NODE_CALL" "$ROOT" "$WORK" check_node_version_exists pre-release || status=$?
[ "$status" -ne 99 ] || exit 1
echo "check_node_version_exists pre-release returned $status"
EOF

add_case node-version-tag stall 25 60 <<'EOF'
status=0
bash "$PG_NODE_CALL" "$ROOT" "$WORK" check_node_version_exists v0.8.20 || status=$?
[ "$status" -ne 99 ] || exit 1
echo "check_node_version_exists v0.8.20 returned $status"
EOF

add_case core-update-release-list stall 25 60 <<'EOF'
status=0
bash "$PG_NODE_CALL" "$ROOT" "$WORK" get_xray_core latest "$WORK/core" >"$WORK/output" 2>&1 || status=$?
if [ "$status" -eq 0 ] || [ "$status" -eq 99 ]; then
    echo "get_xray_core exited $status: $(tail -n 1 "$WORK/output")"
    exit 1
fi
if [ -n "$(ls -A "$WORK/core" 2>/dev/null)" ]; then
    echo "get_xray_core left files in its target directory"
    exit 1
fi
echo "get_xray_core gave up on the release list with exit $status"
EOF

add_case geofiles stall 25 60 <<'EOF'
status=0
bash "$PG_NODE_CALL" "$ROOT" "$WORK" geofiles_command --iran >"$WORK/output" 2>&1 || status=$?
if [ "$status" -eq 0 ] || [ "$status" -eq 99 ]; then
    echo "geofiles_command exited $status: $(tail -n 1 "$WORK/output")"
    exit 1
fi
if grep -q 'Restarting node services' "$WORK/output"; then
    echo "geofiles_command restarted the node after a failed download"
    exit 1
fi
echo "geofiles_command gave up on the download with exit $status"
EOF

mkdir -p "$WORK_DIR/runner"
python3 -I "$SCRIPTS_ROOT/tests/stalled_https.py" "$WORK_DIR/runner" "${CASES[@]}"
