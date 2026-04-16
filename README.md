# DNS And Port Verification Scripts

This repository contains small verification workflows for DNS resolution and TCP port reachability.

## Files

- `scripts/check_dns_entries.sh`: Checks DNS entries one at a time
- `scripts/reset_dns_check_output.sh`: Clears prior run output files
- `dns_entries.txt`: Example input list
- `scripts/check_endpoint_ports.sh`: Checks TCP ports for address,port pairs
- `scripts/reset_port_check_output.sh`: Clears prior port-check output files
- `endpoint_ports.csv`: Example address,port input list
- `scripts/test_all.sh`: Runs the sample DNS and port tests together

## Requirements

- `bash`
- `dig` (usually available via `dnsutils` package on Linux)
- `nc` / `ncat` for TCP port checks
- `timeout` is used as a fallback if `nc` is not available

## Run a check

```bash
chmod +x scripts/check_dns_entries.sh
./scripts/check_dns_entries.sh -f dns_entries.txt
```

## Optional flags

```bash
./scripts/check_dns_entries.sh \
  -f dns_entries.txt \
  -t A \
  -s 8.8.8.8 \
  -o ./dns_check_output \
  -w 3
```

Each run automatically starts fresh by overwriting the output files in `dns_check_output`.

## Reset output for a new run

```bash
chmod +x scripts/reset_dns_check_output.sh
./scripts/reset_dns_check_output.sh
```

You can also reset a different output directory:

```bash
./scripts/reset_dns_check_output.sh -o ./custom_output
```

## Output

The script creates an output folder (default: `dns_check_output`) containing:

- `passed.txt`: Entries that resolved
- `failed.txt`: Entries that did not resolve
- `summary.csv`: Full per-entry status and dig response or failure reason

## Exit code

- `0`: All entries passed
- `1`: One or more entries failed
- `2`: Invalid usage or missing file

## Run a port check

```bash
chmod +x scripts/check_endpoint_ports.sh
./scripts/check_endpoint_ports.sh -f endpoint_ports.csv
```

## Port check optional flags

```bash
./scripts/check_endpoint_ports.sh \
  -f endpoint_ports.csv \
  -o ./port_check_output \
  -w 3
```

Input format for port checks:

- One `address,port` pair per line
- Repeat the same address on multiple lines if it needs multiple ports checked
- Blank lines and `#` comments are ignored

Each port-check run automatically starts fresh by overwriting the output files in `port_check_output`.

## Reset port-check output for a new run

```bash
chmod +x scripts/reset_port_check_output.sh
./scripts/reset_port_check_output.sh
```

You can also reset a different port output directory:

```bash
./scripts/reset_port_check_output.sh -o ./custom_port_output
```

Port checks write:

- `port_check_output/passed.txt`: Address and port combinations that accepted a TCP connection
- `port_check_output/failed.txt`: Address and port combinations that failed
- `port_check_output/summary.csv`: Full per-target status and failure reason

## Run all sample tests

```bash
chmod +x scripts/test_all.sh
./scripts/test_all.sh
```

This runs both sample workflows using temporary output directories under `/tmp` and verifies the expected sample result:

- DNS: 2 pass, 1 fail
- Port: 2 pass, 1 fail

You can also choose a different temporary base directory:

```bash
./scripts/test_all.sh -o /tmp/my_test_run
```
