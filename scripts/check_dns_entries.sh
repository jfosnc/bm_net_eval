#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  ./scripts/check_dns_entries.sh -f <entries_file> [options]

Required:
  -f <file>            File containing DNS entries, one per line

Optional:
  -m <mode>            Verification mode: auto, forward, or reverse (default: auto)
  -t <record_type>     Initial forward lookup record type (default: A)
  -s <dns_server>      DNS server to query (example: 8.8.8.8)
  -o <output_dir>      Output directory (default: ./dns_check_output)
  -w <seconds>         dig timeout in seconds (default: 3)
  -h                   Show this help

Input file format:
  - One hostname or IP address per line
  - Blank lines are ignored
  - Lines beginning with # are treated as comments

Behavior:
  - Every entry must pass a round-trip DNS verification
  - In auto mode, hostnames start with a forward lookup and IP addresses start with a reverse lookup
  - Forward checks resolve to IPs, then confirm each IP has PTR data that resolves back to that IP
  - Reverse checks resolve to PTR hostnames, then confirm at least one hostname resolves back to the original IP
  - Each run starts fresh and overwrites passed.txt, failed.txt, and summary.csv
  - Use ./scripts/reset_dns_check_output.sh to clear output files without running checks
EOF
}

entries_file=""
lookup_mode="auto"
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

join_by() {
  local delimiter="$1"
  shift
  local first=1
  local value

  for value in "$@"; do
    if [[ "${first}" -eq 1 ]]; then
      printf '%s' "${value}"
      first=0
    else
      printf '%s%s' "${delimiter}" "${value}"
    fi
  done
}

parse_answer_lines() {
  sed '/^[[:space:]]*;/d; /^[[:space:]]*$/d; s/^[[:space:]]*//; s/[[:space:]]*$//'
}

extract_answer_lines() {
  parse_answer_lines | join_lines
}

extract_info_lines() {
  sed -n '/^[[:space:]]*;/p' | sed 's/^[[:space:]]*;\{1,\}[[:space:]]*//' | join_lines
}

is_ipv4_address() {
  local value="$1"
  local -a octets
  local octet

  [[ "${value}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1

  IFS='.' read -r -a octets <<< "${value}"

  for octet in "${octets[@]}"; do
    if ! [[ "${octet}" =~ ^[0-9]+$ ]] || (( octet < 0 || octet > 255 )); then
      return 1
    fi
  done

  return 0
}

is_ipv6_address() {
  local value="$1"

  [[ "${value}" == *:* ]] || return 1
  [[ "${value}" =~ ^[0-9A-Fa-f:.]+$ ]] || return 1
  [[ "${value}" != *:::* ]] || return 1

  return 0
}

is_ip_address() {
  local value="$1"

  is_ipv4_address "${value}" || is_ipv6_address "${value}"
}

normalize_hostname() {
  local value="$1"

  value="${value%.}"
  printf '%s' "${value,,}"
}

normalize_ip() {
  local value="$1"

  printf '%s' "${value,,}"
}

record_type_for_ip() {
  local ip_address="$1"

  if is_ipv4_address "${ip_address}"; then
    printf 'A'
  else
    printf 'AAAA'
  fi
}

build_query_failure_details() {
  local failure_details="no answer"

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

  printf '%s' "${failure_details}"
}

answers_include_ip() {
  local expected_ip
  local answer

  expected_ip="$(normalize_ip "$1")"

  for answer in "${DIG_LAST_ANSWERS[@]}"; do
    if [[ "$(normalize_ip "${answer}")" == "${expected_ip}" ]]; then
      return 0
    fi
  done

  return 1
}

collect_ip_answers() {
  COLLECTED_VALUES=()
  local answer

  for answer in "${DIG_LAST_ANSWERS[@]}"; do
    if is_ip_address "${answer}"; then
      COLLECTED_VALUES+=("$(normalize_ip "${answer}")")
    fi
  done
}

collect_hostname_answers() {
  COLLECTED_VALUES=()
  local answer
  local normalized

  for answer in "${DIG_LAST_ANSWERS[@]}"; do
    normalized="$(normalize_hostname "${answer}")"

    if [[ -n "${normalized}" ]]; then
      COLLECTED_VALUES+=("${normalized}")
    fi
  done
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

while getopts ":f:m:t:s:o:w:h" opt; do
  case "${opt}" in
    f) entries_file="${OPTARG}" ;;
    m) lookup_mode="${OPTARG,,}" ;;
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

case "${lookup_mode}" in
  auto|forward|reverse)
    ;;
  *)
    echo "Error: Lookup mode must be one of: auto, forward, reverse." >&2
    exit 2
    ;;
esac

require_command "dig"

pass_file="${output_dir}/passed.txt"
fail_file="${output_dir}/failed.txt"
summary_file="${output_dir}/summary.csv"
DIG_LAST_OUTPUT=""
DIG_LAST_INFO=""
DIG_LAST_STATUS=0
DIG_LAST_STDERR=""
declare -a DIG_LAST_ANSWERS=()
declare -a COLLECTED_VALUES=()
ENTRY_LAST_DIRECTION=""
ENTRY_LAST_DETAILS=""
VERIFY_LAST_DETAILS=""

initialize_output_files

total=0
passed=0
failed=0

run_dig_query() {
  local direction="$1"
  local entry="$2"
  local query_record_type="${3:-}"
  local stderr_file
  local output
  local status
  local -a dig_args

  stderr_file="$(mktemp)"
  dig_args=("+time=${timeout_seconds}" "+tries=1" "+short")

  if [[ -n "${dns_server}" ]]; then
    dig_args+=("@${dns_server}")
  fi

  if [[ "${direction}" == "reverse" ]]; then
    dig_args+=("-x" "${entry}")
  else
    dig_args+=("${entry}" "${query_record_type}")
  fi

  set +e
  output="$(dig "${dig_args[@]}" 2>"${stderr_file}")"
  status=$?
  set -e

  DIG_LAST_ANSWERS=()
  mapfile -t DIG_LAST_ANSWERS < <(printf '%s\n' "${output}" | parse_answer_lines)
  DIG_LAST_OUTPUT="$(printf '%s' "${output}" | extract_answer_lines)"
  DIG_LAST_INFO="$(printf '%s' "${output}" | extract_info_lines)"
  DIG_LAST_STATUS="${status}"
  DIG_LAST_STDERR=""

  if [[ -s "${stderr_file}" ]]; then
    DIG_LAST_STDERR="$(join_lines < "${stderr_file}")"
  fi

  rm -f "${stderr_file}"
}

verify_ip_round_trip() {
  local ip_address="$1"
  local forward_type
  local ptr_hostname
  local reverse_output
  local -a ptr_hostnames=()
  local -a confirmed_hostnames=()
  local -a attempt_details=()

  run_dig_query "reverse" "${ip_address}"

  if [[ -z "${DIG_LAST_OUTPUT}" ]]; then
    VERIFY_LAST_DETAILS="reverse lookup failed: $(build_query_failure_details)"
    return 1
  fi

  reverse_output="${DIG_LAST_OUTPUT}"
  collect_hostname_answers
  ptr_hostnames=("${COLLECTED_VALUES[@]}")

  if [[ "${#ptr_hostnames[@]}" -eq 0 ]]; then
    VERIFY_LAST_DETAILS="reverse lookup returned no hostnames: ${reverse_output}"
    return 1
  fi

  forward_type="$(record_type_for_ip "${ip_address}")"

  for ptr_hostname in "${ptr_hostnames[@]}"; do
    run_dig_query "forward" "${ptr_hostname}" "${forward_type}"

    if [[ -n "${DIG_LAST_OUTPUT}" ]]; then
      attempt_details+=("${ptr_hostname}=>${DIG_LAST_OUTPUT}")

      if answers_include_ip "${ip_address}"; then
        confirmed_hostnames+=("${ptr_hostname}")
      fi
    else
      attempt_details+=("${ptr_hostname}=>$(build_query_failure_details)")
    fi
  done

  if [[ "${#confirmed_hostnames[@]}" -eq 0 ]]; then
    VERIFY_LAST_DETAILS="reverse=${reverse_output}; forward confirmation failed (${forward_type}): $(join_by ';' "${attempt_details[@]}")"
    return 1
  fi

  VERIFY_LAST_DETAILS="reverse=${reverse_output}; forward-confirmed=$(join_by ';' "${confirmed_hostnames[@]}")"
  return 0
}

verify_hostname_entry() {
  local entry="$1"
  local ip_address
  local forward_output
  local -a forward_ips=()
  local -a reverse_details=()

  ENTRY_LAST_DIRECTION="forward"

  run_dig_query "forward" "${entry}" "${record_type}"

  if [[ -z "${DIG_LAST_OUTPUT}" ]]; then
    ENTRY_LAST_DETAILS="forward lookup failed: $(build_query_failure_details)"
    return 1
  fi

  forward_output="${DIG_LAST_OUTPUT}"
  collect_ip_answers
  forward_ips=("${COLLECTED_VALUES[@]}")

  if [[ "${#forward_ips[@]}" -eq 0 ]]; then
    ENTRY_LAST_DETAILS="forward lookup returned no IP addresses to reverse verify: ${forward_output}"
    return 1
  fi

  for ip_address in "${forward_ips[@]}"; do
    if ! verify_ip_round_trip "${ip_address}"; then
      ENTRY_LAST_DETAILS="forward=${forward_output}; ${ip_address}: ${VERIFY_LAST_DETAILS}"
      return 1
    fi

    reverse_details+=("${ip_address}{${VERIFY_LAST_DETAILS}}")
  done

  ENTRY_LAST_DETAILS="forward=${forward_output}; reverse-confirmed=$(join_by ';' "${reverse_details[@]}")"
  return 0
}

verify_reverse_entry() {
  local entry="$1"

  ENTRY_LAST_DIRECTION="reverse"

  if ! verify_ip_round_trip "${entry}"; then
    ENTRY_LAST_DETAILS="${VERIFY_LAST_DETAILS}"
    return 1
  fi

  ENTRY_LAST_DETAILS="${VERIFY_LAST_DETAILS}"
  return 0
}

verify_entry() {
  local entry="$1"

  case "${lookup_mode}" in
    auto)
      if is_ip_address "${entry}"; then
        verify_reverse_entry "${entry}"
      else
        verify_hostname_entry "${entry}"
      fi
      ;;
    forward)
      if is_ip_address "${entry}"; then
        ENTRY_LAST_DIRECTION="forward"
        ENTRY_LAST_DETAILS="forward mode expects hostnames, got IP address"
        return 1
      fi

      verify_hostname_entry "${entry}"
      ;;
    reverse)
      if ! is_ip_address "${entry}"; then
        ENTRY_LAST_DIRECTION="reverse"
        ENTRY_LAST_DETAILS="reverse mode expects IP addresses, got hostname"
        return 1
      fi

      verify_reverse_entry "${entry}"
      ;;
  esac
}

while IFS= read -r raw_line || [[ -n "${raw_line}" ]]; do
  entry="$(trim_entry "${raw_line}")"

  if [[ -z "${entry}" ]]; then
    continue
  fi

  total=$((total + 1))

  if verify_entry "${entry}"; then
    passed=$((passed + 1))
    echo "${entry}" >> "${pass_file}"
    write_summary_row "${entry}" "PASS" "${ENTRY_LAST_DETAILS}"
    printf 'PASS [%s] %s -> %s\n' "${ENTRY_LAST_DIRECTION}" "${entry}" "${ENTRY_LAST_DETAILS}"
  else
    failed=$((failed + 1))
    echo "${entry}" >> "${fail_file}"
    write_summary_row "${entry}" "FAIL" "${ENTRY_LAST_DETAILS}"
    printf 'FAIL [%s] %s -> %s\n' "${ENTRY_LAST_DIRECTION}" "${entry}" "${ENTRY_LAST_DETAILS}"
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
