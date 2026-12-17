#!/bin/bash
# Downloads, verifies and unpacks the official Go release for one architecture.
#
# Usage: install-go.sh GOARCH DESTDIR
# Needs GOLANG_VERSION and GOLANG_SHA256_<GOARCH> (upper case) in the environment.
set -euo pipefail

arch=$1
dest=$2

case "${arch}" in
amd64 | arm64 | ppc64le | s390x) ;;
*) echo >&2 "error: unsupported architecture '${arch}'"; exit 1 ;;
esac

sha_var="GOLANG_SHA256_${arch^^}"
sha256="${!sha_var:?${sha_var} is not set}"
url="https://dl.google.com/go/go${GOLANG_VERSION:?GOLANG_VERSION is not set}.linux-${arch}.tar.gz"

tmp=$(mktemp -d)
cd "${tmp}"
curl -sfL -o go.tgz.asc "${url}.asc"
curl -sfL -o go.tgz "${url}"
echo "${sha256} *go.tgz" | sha256sum -c -

# https://github.com/golang/go/issues/14739#issuecomment-324767697
GNUPGHOME="$(mktemp -d)"
export GNUPGHOME
# https://www.google.com/linuxrepositories/
gpg --batch --keyserver keyserver.ubuntu.com --recv-keys 'EB4C 1BFD 4F04 2F6D DDCC  EC91 7721 F63B D38B 4796'
# Also fetch the subkey that go.tgz.asc is expected to be signed by.
gpg --batch --keyserver keyserver.ubuntu.com --recv-keys '2F52 8D36 D67B 69ED F998  D857 78BD 6547 3CB3 BD13'
gpg --batch --verify go.tgz.asc go.tgz
gpgconf --kill all
rm -rf "${GNUPGHOME}"

mkdir -p "${dest}"
tar -C "${dest}" -xzf go.tgz
cd /
rm -rf "${tmp}"
