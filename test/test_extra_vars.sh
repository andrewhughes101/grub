#!/bin/sh
# test_extra_vars.sh — unit tests for --extra-vars key validation and env file generation
# Tests the logic in grub_client's extra-vars processing block in isolation.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "${SCRIPT_DIR}/lib/assert.sh"
. "${SCRIPT_DIR}/../bin/grub_yaml"

FIXTURES="${SCRIPT_DIR}/fixtures"

# ---------------------------------------------------------------------------
# Helper: run the same key validation logic used in grub_client
# Reads a vars file, validates keys, writes export statements to a temp file.
# Prints the temp file path on success. Exits non-zero if any key is invalid.
# ---------------------------------------------------------------------------
build_env_file() {
  _input="$1"
  _out="$(mktemp)"
  _pairs="$(mktemp)"
  _errors=0

  grub_yaml_iter_flat "$_input" > "$_pairs"

  while IFS= read -r pair; do
    _key="${pair%%=*}"
    if ! echo "$_key" | grep -qE '^[A-Za-z_][A-Za-z0-9_]*$'; then
      _errors=$((_errors + 1))
    else
      echo "export $pair" >> "$_out"
    fi
  done < "$_pairs"
  rm -f "$_pairs"

  if [ "$_errors" -gt 0 ]; then
    rm -f "$_out"
    return 1
  fi
  echo "$_out"
}

# ---------------------------------------------------------------------------
# Key validation
# ---------------------------------------------------------------------------
describe "key validation: valid identifiers accepted"
_env=$(build_env_file "${FIXTURES}/extra_vars.yml")
assert_not_empty "env file created" "$_env"
rm -f "$_env"

describe "key validation: invalid keys cause failure"
assert_exit_nonzero "bad keys rejected" build_env_file "${FIXTURES}/bad_keys.yml"

describe "key validation: leading digit rejected"
_tf=$(mktemp)
printf '123bad: value\n' > "$_tf"
assert_exit_nonzero "leading digit" build_env_file "$_tf"
rm -f "$_tf"

describe "key validation: hyphen rejected"
_tf=$(mktemp)
printf 'has-hyphen: value\n' > "$_tf"
assert_exit_nonzero "hyphen in key" build_env_file "$_tf"
rm -f "$_tf"

describe "key validation: space in key rejected"
_tf=$(mktemp)
printf 'has space: value\n' > "$_tf"
assert_exit_nonzero "space in key" build_env_file "$_tf"
rm -f "$_tf"

describe "key validation: underscore prefix accepted"
_tf=$(mktemp)
printf '_PRIVATE: value\n' > "$_tf"
_env=$(build_env_file "$_tf")
assert_not_empty "underscore prefix ok" "$_env"
rm -f "$_tf" "$_env"

describe "key validation: mixed valid and invalid fails overall"
_tf=$(mktemp)
printf 'GOOD: value\nbad-key: value\n' > "$_tf"
assert_exit_nonzero "mixed valid+invalid fails" build_env_file "$_tf"
rm -f "$_tf"

# ---------------------------------------------------------------------------
# Generated env file content
# ---------------------------------------------------------------------------
describe "env file: contains export statements"
_env=$(build_env_file "${FIXTURES}/extra_vars.yml")
_content=$(cat "$_env")
assert_contains "export keyword" "export MY_API_KEY=" "$_content"
assert_contains "export BUILD_FLAGS" "export BUILD_FLAGS=" "$_content"
rm -f "$_env"

describe "env file: is sourceable and sets variables"
_env=$(build_env_file "${FIXTURES}/extra_vars.yml")
# shellcheck disable=SC1090
. "$_env"
assert_eq "MY_API_KEY sourced" "s3cr3t" "$MY_API_KEY"
assert_eq "BUILD_FLAGS sourced" "--release --verbose" "$BUILD_FLAGS"
assert_eq "URL_VAR sourced" "https://example.com/path" "$URL_VAR"
assert_eq "QUOTED_SINGLE sourced" "hello world" "$QUOTED_SINGLE"
assert_eq "WITH_SINGLE_QUOTE sourced" "it's a value" "$WITH_SINGLE_QUOTE"
assert_empty "EMPTY_VAR sourced empty" "$EMPTY_VAR"
rm -f "$_env"

describe "env file: empty input file produces empty output"
_tf=$(mktemp)
printf '# only comments\n\n' > "$_tf"
_env=$(build_env_file "$_tf")
# build_env_file succeeds (no bad keys) but file is empty
if [ -n "$_env" ]; then
  assert_empty "no vars in output" "$(cat "$_env")"
  rm -f "$_env"
else
  _pass "no output file for comment-only input"
fi
rm -f "$_tf"

# ---------------------------------------------------------------------------
# Nested mappings handling
# ---------------------------------------------------------------------------
describe "env file: nested mapping produces empty parent and populated child vars"
_tf=$(mktemp)
printf 'parent_block:\n  child_var: child_value\n' > "$_tf"
_env=$(build_env_file "$_tf")
assert_not_empty "env file created for nested YAML" "$_env"
# shellcheck disable=SC1090
. "$_env"
assert_empty "parent key is empty string" "$parent_block"
assert_eq "child key is set to value" "child_value" "$child_var"
rm -f "$_tf" "$_env"

# ---------------------------------------------------------------------------
# Prologue transport: extra vars are sent in-memory via the ssh stdin prologue
# (no file on disk). Mirrors _qm in grub_client and the eval in grub_server.
# ---------------------------------------------------------------------------
_qm() { _sq="'"; _rep="'\\''"; printf "'%s'" "${1//$_sq/$_rep}"; }

describe "prologue: extra vars survive quoting through sh stdin and eval"
_env=$(build_env_file "${FIXTURES}/extra_vars.yml")
_block="$(cat "$_env")
"
rm -f "$_env"
_script="$(mktemp)"
{
  printf 'GRUB_EXTRA_ENV=%s\n' "$(_qm "$_block")"
  printf '%s\n' 'eval "$GRUB_EXTRA_ENV"' 'unset GRUB_EXTRA_ENV'
  printf '%s\n' 'echo "$MY_API_KEY|$BUILD_FLAGS|$WITH_SINGLE_QUOTE|${GRUB_EXTRA_ENV-unset}"'
} > "$_script"
_out=$(sh < "$_script")
assert_eq "values round-trip, prologue var removed" "s3cr3t|--release --verbose|it's a value|unset" "$_out"
rm -f "$_script"

print_summary
