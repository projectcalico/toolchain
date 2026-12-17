#!/bin/bash
# Installs RPM packages with dnf, then copies every file those packages added
# (the packages that were not installed before, dependencies included) into
# OUTDIR, keeping their paths. The result can be COPY --link'ed onto the base
# image as its own layer, so a component installed with dnf (LLVM, mingw, the
# Google Cloud CLI) does not share a layer with anything else.
#
# Paths are canonicalised before copying: AlmaLinux's /lib64 and /bin are
# symlinks into /usr, and a real directory at one of those paths in a
# COPY --link layer would hide the symlink in the merged image.
#
# Files that the packages' scriptlets create are not owned by any package; list
# extra paths to copy as they are (whole directories included) in EXTRA_PATHS.
#
# If SOURCE_DATE_EPOCH is set, every exported file created during this run
# (rather than unpacked from a package with its packaged mtime) gets that
# mtime, so that rebuilding the stage gives the same layer digest.
#
# Usage: dnf-install-export.sh OUTDIR [dnf install args...]
set -euo pipefail

out=$1
shift
mkdir -p "${out}"

qf='%{NAME}-%{EPOCH}:%{VERSION}-%{RELEASE}.%{ARCH}\n'
rpm -qa --qf "${qf}" | sort >/tmp/rpms.before
dnf install -y "$@"
rpm -qa --qf "${qf}" | sort >/tmp/rpms.after
# gpg-pubkey entries are imported repo keys, not packages with files.
comm -13 /tmp/rpms.before /tmp/rpms.after | grep -v '^gpg-pubkey-' | sed 's/-(none):/-/; s/-0:/-/' >/tmp/rpms.new

echo "Packages added to this layer:"
sed 's/^/  /' /tmp/rpms.new

xargs -r rpm -ql </tmp/rpms.new | grep '^/' | sort -u >/tmp/files.pkg

# Resolve each distinct parent directory once, then rewrite the paths.
sed 's|/[^/]*$||' /tmp/files.pkg | sort -u | while IFS= read -r d; do
    printf '%s\t%s\n' "${d}" "$(readlink -f "${d:-/}")"
done >/tmp/dirs
awk -F'\t' '
    NR == FNR { dir[$1] = ($2 == "/") ? "" : $2; next }
    { d = $0; sub(/\/[^\/]*$/, "", d); print dir[d] substr($0, length(d) + 1) }
' /tmp/dirs /tmp/files.pkg >/tmp/files.canon

# %ghost and excluded files are listed but may not exist.
: >/tmp/files
while IFS= read -r f; do
    if [ -e "${f}" ] || [ -L "${f}" ]; then
        printf '%s\n' "${f}" >>/tmp/files
    fi
done </tmp/files.canon
for p in ${EXTRA_PATHS:-}; do
    find "${p}" >>/tmp/files
done

sort -u /tmp/files | sed 's|^/||' >/tmp/files.rel
tar -C / --no-recursion -cf - -T /tmp/files.rel | tar -C "${out}" -xpf -
if [ -n "${SOURCE_DATE_EPOCH:-}" ]; then
    find "${out}" -newer /tmp/rpms.before -exec touch -h -d "@${SOURCE_DATE_EPOCH}" {} +
fi
echo "Exported $(wc -l </tmp/files.rel) paths ($(du -sh "${out}" | cut -f1)) to ${out}"
