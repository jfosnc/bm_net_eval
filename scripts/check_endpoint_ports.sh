#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  ./scripts/check_endpoint_ports.sh -f <entries_file> [options]

Required:
  -f <file>            File containing address,port pairs

Optional:
  -o <output_dir>      Output directory (default: ./port_check_output)
  -w <seconds>         TCP connect timeout in seconds (default: 3)
  -h                   Show this help

Input file format:
  - One address,port pair per line
  - Blank lines are ignored
  - Lines beginning with # are treated as comments
  - Whitespace around the comma is allowed

Example:
  api.sno1.lab.local,6443
  apps.sno1.lab.local,443
  bastion.sno1.lab.local,22

Behavior:
  - Each run starts fresh and overwrites passed.txt, failed.txt, and summary.csv
  - Use ./scripts/reset_port_check_output.sh to clear output files without running checks
EOF
}

entries_file=""
output_dir="./port_check_output"
timeout_seconds="3"
PROBE_METHOD=""

require_command() {
  local cmd="$1"

  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "Error: Required command not found: ${cmd}" >&2
    exit 2
  fi
}

trim_value() {
  local value="$1"

  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"

  printf '%s' "${value}"
}

trim_entry() {
  local value="$1"

  value="${value%%#*}"
  trim_value "${value}"
}

join_lines() {
  tr '\n' ';' | sed 's/;*$//'
}

normalize_probe_stderr() {
  sed '/^Ncat: Version /d; /^Ncat: Trying next address\.\.\./d' | join_lines
}

csv_escape() {
  local value="$1"

  value="${value//\"/\"\"}"
  printf '"%s"' "${value}"
}

write_summary_row() {
  local address="$1"
  local port="$2"
  local status="$3"
  local details="$4"

  printf '%s,%s,%s,%s\n' \
    "$(csv_escape "${address}")" \
    "$(csv_escape "${port}")" \
    "$(csv_escape "${status}")" \
    "$(csv_escape "${details}")" >> "${summary_file}"
}

initialize_output_files() {
  mkdir -p "${output_dir}"

  : > "${pass_file}"
  : > "${fail_file}"
  printf 'address,port,status,details\n' > "${summary_file}"
}

select_probe_method() {
  if command -v nc >/dev/null 2>&1; then
    PROBE_METHOD="nc"
    return
  fi

  require_command "timeout"
  PROBE_METHOD="bash_tcp"
}

is_valid_port() {
  local port="$1"

  if ! [[ "${port}" =~ ^[0-9]+$ ]]; then
    return 1
  fi

  if (( port < 1 || port > 65535 )); then
    return 1
  fi

  return 0
}

parse_endpoint_line() {
  local line="$1"
  local raw_address
  local raw_port
  local extra

  PARSED_ADDRESS=""
  PARSED_PORT=""
  PARSE_ERROR=""

  IFS=, read -r raw_address raw_port extra <<< "${line}"

  PARSED_ADDRESS="$(trim_value "${raw_address:-}")"
  PARSED_PORT="$(trim_value "${raw_port:-}")"
  extra="$(trim_value "${extra:-}")"

  if [[ -z "${PARSED_ADDRESS}" || -z "${PARSED_PORT}" ]]; then
    PARSE_ERROR="expected address,port"
    return
  fi

  if [[ -n "${extra}" ]]; then
    PARSE_ERROR="too many fields; expected address,port"
    return
  fi

  if ! is_valid_port "${PARSED_PORT}"; then
    PARSE_ERROR="invalid port: ${PARSED_PORT}"
  fi
}

run_tcp_check() {
  local address="$1"
  local port="$2"
  local stderr_file
  local status

  stderr_file="$(mktemp)"

  set +e
  if [[ "${PROBE_METHOD}" == "nc" ]]; then
    nc -z -v -w "${timeout_seconds}" "${address}" "${port}" >/dev/null 2>"${stderr_file}"
    status=$?
  else
    timeout "${timeout_seconds}" bash -c 'exec 3<>"/dev/tcp/$1/$2"; exec 3>&-; exec 3<&-' _ "${address}" "${port}" >/dev/null 2>"${stderr_file}"
    status=$?
  fi
  set -e

  CHECK_LAST_STATUS="${status}"
  CHECK_LAST_STDERR=""

  if [[ -s "${stderr_file}" ]]; then
    CHECK_LAST_STDERR="$(normalize_probe_stderr < "${stderr_file}")"
  fi

  rm -f "${stderr_file}"
}

while getopts ":f:o:w:h" opt; do
  case "${opt}" in
    f) entries_file="${OPTARG}" ;;
    o) output_dir="${OPTARG}" ;;
    w) timeout_seconds="${OPTARG}" ;;
    h)
      usage
      exit 0
      ;;
    :)
      echo "Error: Option -${OPTARG} requires an argument." >&2
      usage
      exit 2
      ;;
    \?)
      echo "Error: Invalid option -${OPTARG}" >&2
      usage
      exit 2
      ;;
  esac
done

if [[ -z "${entries_file}" ]]; then
  echo "Error: -f <entries_file> is required." >&2
  usage
  exit 2
fi

if [[ ! -f "${entries_file}" ]]; then
  echo "Error: File not found: ${entries_file}" >&2
  exit 2
fi

if ! [[ "${timeout_seconds}" =~ ^[0-9]+$ ]] || [[ "${timeout_seconds}" -lt 1 ]]; then
  echo "Error: Timeout must be a positive integer (seconds)." >&2
  exit 2
fi

select_probe_method

pass_file="${output_dir}/passed.txt"
fail_file="${output_dir}/failed.txt"
summary_file="${output_dir}/summary.csv"
CHECK_LAST_STATUS=0
CHECK_LAST_STDERR=""

initialize_output_files

total=0
passed=0
failed=0

while IFS= read -r raw_line || [[ -n "${raw_line}" ]]; do
  line="$(trim_entry "${raw_line}")"

  if [[ -z "${line}" ]]; then
    continue
  fi

  total=$((total + 1))
  parse_endpoint_line "${line}"

  if [[ -n "${PARSE_ERROR}" ]]; then
    failed=$((failed + 1))
    echo "${line}" >> "${fail_file}"
    write_summary_row "${PARSED_ADDRESS}" "${PARSED_PORT}" "FAIL" "${PARSE_ERROR}"
    printf 'FAIL %s -> %s\n' "${line}" "${PARSE_ERROR}"
    continue
  fi

  target="${PARSED_ADDRESS}:${PARSED_PORT}"
  run_tcp_check "${PARSED_ADDRESS}" "${PARSED_PORT}"

  if [[ "${CHECK_LAST_STATUS}" -eq 0 ]]; then
    passed=$((passed + 1))
    echo "${target}" >> "${pass_file}"
    write_summary_row "${PARSED_ADDRESS}" "${PARSED_PORT}" "PASS" "tcp connect ok via ${PROBE_METHOD}"
    printf 'PASS %s -> tcp connect ok\n' "${target}"
  else
    failed=$((failed + 1))
    failure_details="tcp connect failed via ${PROBE_METHOD}"

    if [[ "${CHECK_LAST_STATUS}" -eq 124 ]]; then
      failure_details="timed out after ${timeout_seconds} seconds via ${PROBE_METHOD}"
    elif [[ -n "${CHECK_LAST_STDERR}" ]]; then
      failure_details="${CHECK_LAST_STDERR}"
    elif [[ "${CHECK_LAST_STATUS}" -ne 0 ]]; then
      failure_details="probe exited ${CHECK_LAST_STATUS} via ${PROBE_METHOD}"
    fi

    echo "${target}" >> "${fail_file}"
    write_summary_row "${PARSED_ADDRESS}" "${PARSED_PORT}" "FAIL" "${failure_details}"
    printf 'FAIL %s -> %s\n' "${target}" "${failure_details}"
  fi
done < "${entries_file}"

echo

echo "Port check complete"
echo "Method: ${PROBE_METHOD}"
echo "Total:  ${total}"
echo "Pass:   ${passed}"
echo "Fail:   ${failed}"
echo "Output: ${output_dir}"

if [[ "${failed}" -gt 0 ]]; then
  exit 1
fi

exit 0
