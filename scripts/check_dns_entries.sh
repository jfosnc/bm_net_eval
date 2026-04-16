#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  ./scripts/check_dns_entries.sh -f <entries_file> [options]

Required:
  -f <file>            File containing DNS entries, one per line

Optional:
  -t <record_type>     DNS record type to query (default: A)
  -s <dns_server>      DNS server to query (example: 8.8.8.8)
  -o <output_dir>      Output directory (default: ./dns_check_output)
  -w <seconds>         dig timeout in seconds (default: 3)
  -h                   Show this help

Input file format:
  - One DNS entry per line
  - Blank lines are ignored
  - Lines beginning with # are treated as comments

Behavior:
  - Each run starts fresh and overwrites passed.txt, failed.txt, and summary.csv
  - Use ./scripts/reset_dns_check_output.sh to clear output files without running checks
EOF
}

entries_file=""
record_type="A"
dns_server=""
output_dir="./dns_check_output"
timeout_seconds="3"

require_command() {
  local cmd="$1"

  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "Error: Required command not found: ${cmd}" >&2
    exit 2
  fi
}

trim_entry() {
  local value="$1"

  value="${value%%#*}"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"

  printf '%s' "${value}"
}

join_lines() {
  tr '\n' ';' | sed 's/;*$//'
}

extract_answer_lines() {
  sed '/^[[:space:]]*;/d; /^[[:space:]]*$/d' | join_lines
}

extract_info_lines() {
  sed -n '/^[[:space:]]*;/p' | sed 's/^[[:space:]]*;\{1,\}[[:space:]]*//' | join_lines
}

csv_escape() {
  local value="$1"

  value="${value//\"/\"\"}"
  printf '"%s"' "${value}"
}

write_summary_row() {
  local entry="$1"
  local status="$2"
  local details="$3"

  printf '%s,%s,%s\n' \
    "$(csv_escape "${entry}")" \
    "$(csv_escape "${status}")" \
    "$(csv_escape "${details}")" >> "${summary_file}"
}

initialize_output_files() {
  mkdir -p "${output_dir}"

  : > "${pass_file}"
  : > "${fail_file}"
  printf 'entry,status,details\n' > "${summary_file}"
}

while getopts ":f:t:s:o:w:h" opt; do
  case "${opt}" in
    f) entries_file="${OPTARG}" ;;
    t) record_type="${OPTARG}" ;;
    s) dns_server="${OPTARG}" ;;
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

require_command "dig"

pass_file="${output_dir}/passed.txt"
fail_file="${output_dir}/failed.txt"
summary_file="${output_dir}/summary.csv"
DIG_LAST_OUTPUT=""
DIG_LAST_INFO=""
DIG_LAST_STATUS=0
DIG_LAST_STDERR=""

initialize_output_files

total=0
passed=0
failed=0

run_dig_query() {
  local entry="$1"
  local stderr_file
  local output
  local status
  local -a dig_args

  stderr_file="$(mktemp)"
  dig_args=("+time=${timeout_seconds}" "+tries=1" "+short")

  if [[ -n "${dns_server}" ]]; then
    dig_args+=("@${dns_server}")
  fi

  dig_args+=("${entry}" "${record_type}")

  set +e
  output="$(dig "${dig_args[@]}" 2>"${stderr_file}")"
  status=$?
  set -e

  DIG_LAST_OUTPUT="$(printf '%s' "${output}" | extract_answer_lines)"
  DIG_LAST_INFO="$(printf '%s' "${output}" | extract_info_lines)"
  DIG_LAST_STATUS="${status}"
  DIG_LAST_STDERR=""

  if [[ -s "${stderr_file}" ]]; then
    DIG_LAST_STDERR="$(join_lines < "${stderr_file}")"
  fi

  rm -f "${stderr_file}"
}

while IFS= read -r raw_line || [[ -n "${raw_line}" ]]; do
  entry="$(trim_entry "${raw_line}")"

  if [[ -z "${entry}" ]]; then
    continue
  fi

  total=$((total + 1))

  run_dig_query "${entry}"
  result="${DIG_LAST_OUTPUT}"

  if [[ -n "${result}" ]]; then
    passed=$((passed + 1))
    echo "${entry}" >> "${pass_file}"
    write_summary_row "${entry}" "PASS" "${result}"
    printf 'PASS %s -> %s\n' "${entry}" "${result}"
  else
    failure_details="no answer"

    if [[ "${DIG_LAST_STATUS}" -ne 0 ]]; then
      failure_details="dig exited ${DIG_LAST_STATUS}"

      if [[ -n "${DIG_LAST_STDERR}" ]]; then
        failure_details="${failure_details}: ${DIG_LAST_STDERR}"
      elif [[ -n "${DIG_LAST_INFO}" ]]; then
        failure_details="${failure_details}: ${DIG_LAST_INFO}"
      fi
    elif [[ -n "${DIG_LAST_STDERR}" ]]; then
      failure_details="${DIG_LAST_STDERR}"
    elif [[ -n "${DIG_LAST_INFO}" ]]; then
      failure_details="${DIG_LAST_INFO}"
    fi

    failed=$((failed + 1))
    echo "${entry}" >> "${fail_file}"
    write_summary_row "${entry}" "FAIL" "${failure_details}"
    printf 'FAIL %s -> %s\n' "${entry}" "${failure_details}"
  fi
done < "${entries_file}"

echo

echo "DNS check complete"
echo "Total:  ${total}"
echo "Pass:   ${passed}"
echo "Fail:   ${failed}"
echo "Output: ${output_dir}"

if [[ "${failed}" -gt 0 ]]; then
  exit 1
fi

exit 0
