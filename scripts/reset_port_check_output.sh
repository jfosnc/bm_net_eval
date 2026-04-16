#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  ./scripts/reset_port_check_output.sh [options]

Optional:
  -o <output_dir>      Output directory to reset (default: ./port_check_output)
  -h                   Show this help

Behavior:
  - Recreates passed.txt, failed.txt, and summary.csv
  - Empties any existing results so the next run starts clean
EOF
}

output_dir="./port_check_output"

while getopts ":o:h" opt; do
  case "${opt}" in
    o) output_dir="${OPTARG}" ;;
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

mkdir -p "${output_dir}"

pass_file="${output_dir}/passed.txt"
fail_file="${output_dir}/failed.txt"
summary_file="${output_dir}/summary.csv"

: > "${pass_file}"
: > "${fail_file}"
printf 'address,port,status,details\n' > "${summary_file}"

echo "Reset complete"
echo "Output: ${output_dir}"
