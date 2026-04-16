#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  ./scripts/test_all.sh [options]

Optional:
  -o <base_output_dir> Base directory for temporary test output
                       (default: /tmp/bm_install_tools_test_run)
  -h                   Show this help

Behavior:
  - Runs the sample DNS, reverse-only DNS, and TCP port checks
  - Uses temporary output directories so normal output folders are untouched
  - Verifies the expected sample outcome for each workflow

Expected sample results:
  - DNS: 3 PASS, 1 FAIL
  - Reverse-only DNS: 1 PASS, 0 FAIL
  - Port: 2 PASS, 1 FAIL
EOF
}

base_output_dir="/tmp/bm_install_tools_test_run"
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${script_dir}/.." && pwd)"

count_summary_rows() {
  local file="$1"
  local pattern="$2"

  grep -c "${pattern}" "${file}" || true
}

assert_file_contains() {
  local label="$1"
  local file="$2"
  local pattern="$3"

  if ! grep -q "${pattern}" "${file}"; then
    echo "Error: ${label} missing pattern ${pattern} in ${file}" >&2
    exit 1
  fi
}

assert_equals() {
  local label="$1"
  local expected="$2"
  local actual="$3"

  if [[ "${expected}" != "${actual}" ]]; then
    echo "Error: ${label} expected ${expected}, got ${actual}" >&2
    exit 1
  fi
}

run_check_and_capture_status() {
  local cmd=("$@")

  set +e
  "${cmd[@]}"
  CHECK_EXIT_CODE=$?
  set -e
}

while getopts ":o:h" opt; do
  case "${opt}" in
    o) base_output_dir="${OPTARG}" ;;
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

dns_output_dir="${base_output_dir}/dns"
reverse_dns_output_dir="${base_output_dir}/dns_reverse"
port_output_dir="${base_output_dir}/ports"

echo "Running sample DNS test..."
bash "${repo_root}/scripts/reset_dns_check_output.sh" -o "${dns_output_dir}"
run_check_and_capture_status bash "${repo_root}/scripts/check_dns_entries.sh" \
  -f "${repo_root}/dns_entries.txt" \
  -o "${dns_output_dir}"
dns_exit_code="${CHECK_EXIT_CODE}"

dns_summary_file="${dns_output_dir}/summary.csv"
dns_pass_count="$(count_summary_rows "${dns_summary_file}" ',"PASS",')"
dns_fail_count="$(count_summary_rows "${dns_summary_file}" ',"FAIL",')"

assert_equals "DNS script exit code" "1" "${dns_exit_code}"
assert_equals "DNS PASS count" "3" "${dns_pass_count}"
assert_equals "DNS FAIL count" "1" "${dns_fail_count}"
assert_file_contains "DNS summary" "${dns_summary_file}" 'reverse-confirmed='

echo
echo "Running reverse-only DNS test..."
bash "${repo_root}/scripts/reset_dns_check_output.sh" -o "${reverse_dns_output_dir}"
run_check_and_capture_status bash "${repo_root}/scripts/check_dns_entries.sh" \
  -f "${repo_root}/dns_reverse_entries.txt" \
  -m reverse \
  -o "${reverse_dns_output_dir}"
reverse_dns_exit_code="${CHECK_EXIT_CODE}"

reverse_dns_summary_file="${reverse_dns_output_dir}/summary.csv"
reverse_dns_pass_count="$(count_summary_rows "${reverse_dns_summary_file}" ',"PASS",')"
reverse_dns_fail_count="$(count_summary_rows "${reverse_dns_summary_file}" ',"FAIL",')"

assert_equals "Reverse DNS script exit code" "0" "${reverse_dns_exit_code}"
assert_equals "Reverse DNS PASS count" "1" "${reverse_dns_pass_count}"
assert_equals "Reverse DNS FAIL count" "0" "${reverse_dns_fail_count}"
assert_file_contains "Reverse DNS summary" "${reverse_dns_summary_file}" 'forward-confirmed='

echo
echo "Running sample port test..."
bash "${repo_root}/scripts/reset_port_check_output.sh" -o "${port_output_dir}"
run_check_and_capture_status bash "${repo_root}/scripts/check_endpoint_ports.sh" \
  -f "${repo_root}/endpoint_ports.csv" \
  -o "${port_output_dir}"
port_exit_code="${CHECK_EXIT_CODE}"

port_summary_file="${port_output_dir}/summary.csv"
port_pass_count="$(count_summary_rows "${port_summary_file}" ',"PASS",')"
port_fail_count="$(count_summary_rows "${port_summary_file}" ',"FAIL",')"

assert_equals "Port script exit code" "1" "${port_exit_code}"
assert_equals "Port PASS count" "2" "${port_pass_count}"
assert_equals "Port FAIL count" "1" "${port_fail_count}"

echo
echo "Sample test suite passed"
echo "DNS output:  ${dns_output_dir}"
echo "Reverse DNS output: ${reverse_dns_output_dir}"
echo "Port output: ${port_output_dir}"
exit 0
