#!/usr/bin/env bash
# test-in-docker.sh - run test-femu-sd.sh on Linux, in a Docker container.
#
#   tests/test-in-docker.sh [image] [-- test options]   default image: debian:stable-slim
#
# For testing femu-sd's Linux code from a Mac (or any machine with Docker).
# The container is --privileged so it can loop-mount the test FAT image.
# The tests run as a normal user with sudo (like a desktop Linux user), so
# file permissions behave as they would for a real person, not root. The
# repo is mounted read-only; the container is removed afterwards.

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)
IMAGE=debian:stable-slim
if [ $# -gt 0 ] && [ "$1" != -- ]; then IMAGE="$1"; shift; fi
[ "${1:-}" = -- ] && shift

command -v docker >/dev/null || { echo "docker not found"; exit 2; }
docker info >/dev/null 2>&1 || { echo "docker isn't running"; exit 2; }

echo "==> running the Linux tests in $IMAGE"
exec docker run --rm --privileged -v "$REPO:/femu:ro" "$IMAGE" bash -c '
    set -e
    if command -v apt-get >/dev/null; then
        apt-get update -qq && apt-get install -y -qq dosfstools rsync sudo util-linux diffutils python3 >/dev/null
    elif command -v dnf >/dev/null; then
        dnf install -y -q dosfstools rsync sudo util-linux diffutils python3 findutils >/dev/null
    elif command -v apk >/dev/null; then
        apk add -q bash dosfstools rsync sudo util-linux diffutils python3 findutils coreutils
    fi
    useradd -m tester 2>/dev/null || adduser -D tester
    echo "tester ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/tester
    set +e
    su tester -c "/femu/tests/test-femu-sd.sh $*"
' bash "$@"
