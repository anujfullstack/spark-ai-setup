#!/usr/bin/env bash
# Prints the hardware/OS facts needed to size models correctly. Read-only - changes nothing.
set -uo pipefail

echo "=== GPU / driver / CUDA ==="
nvidia-smi || echo "nvidia-smi not found - is this actually the Spark, or a different box?"

echo
echo "=== Memory ==="
free -h

echo
echo "=== Disk ==="
df -h

echo
echo "=== OS ==="
cat /etc/os-release

echo
echo "=== CPU cores ==="
nproc

echo
echo "=== Docker / NVIDIA container toolkit ==="
docker --version 2>&1 || echo "docker: not installed"
nvidia-ctk --version 2>&1 || echo "nvidia-ctk: not installed"

echo
echo "=== Done. Paste this whole output back so model sizes can be confirmed. ==="
