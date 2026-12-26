#!/bin/bash
# Commits the files that `cargo package` packs of HEAD on top of the public branch `packaged`.
#
#     ci/packaged-branch.sh <address of the public repository>
#
# A Git dependency on any other branch makes Cargo fetch OpenSSL with its whole history and with the
# submodules it has for its tests, although the published crate contains none of that. A Git
# dependency on `packaged` gets what the published crate would have.
#
# Whoever depends on a commit of `packaged` needs it for as long as they build that version. So a
# new one follows the public branch, whatever this clone has under that name, and gets a tag, which
# still names it if the branch is ever lost. The script writes both here and pushes nothing.
#
# Every file is the one of HEAD or of OpenSSL's release, and only files are missing. The script
# checks that at the end. Anybody can do it again. Both of these print nothing:
#
#     git fetch --depth 1 https://github.com/openssl/openssl refs/tags/openssl-<version>
#     git diff --diff-filter=d FETCH_HEAD packaged-<version>:openssl
#     git diff --diff-filter=d <the commit that the message names> packaged-<version> -- ':!openssl'
set -euo pipefail
repository=${1:?Give the address of the public repository}
cd "$(dirname "$0")/.."

if [ -n "$(git status --porcelain)" ]; then
    echo "Commit or remove what differs from HEAD first." >&2
    exit 1
fi

crate=$(sed -nE 's/^version = "(.*)"$/\1/p' Cargo.toml | head -1)
name="packaged-${crate%%+*}"
if ! named=$(git ls-remote "$repository" "refs/tags/$name") ||
    ! git fetch --quiet --no-tags --no-recurse-submodules "$repository" refs/heads/packaged; then
    echo "The branch packaged of $repository cannot be read, and the new commit has to follow it." >&2
    exit 1
fi
parent=$(git rev-parse FETCH_HEAD)
if [ -n "$named" ]; then
    echo "$repository has a tag $name already. Raise the version in Cargo.toml first." >&2
    exit 1
fi

tag="openssl-${crate#*+}"
released=$(git ls-remote https://github.com/openssl/openssl "refs/tags/$tag^{}" | cut -f1)
if [ "$(git -C openssl rev-parse HEAD)" != "${released:?has no release $tag}" ]; then
    echo "The submodule is not at OpenSSL's $tag, which is $released." >&2
    exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Cargo writes these three while it packs. No commit has them.
cargo package --list |
    grep -vxE 'Cargo\.lock|Cargo\.toml\.orig|\.cargo_vcs_info\.json' >"$work/list"
mkdir "$work/files"
tar -cf - -T "$work/list" | tar -xf - -C "$work/files"

export GIT_INDEX_FILE="$work/index"
# No setting of this computer and no attribute may change a file.
git -c core.autocrlf=false -c core.attributesFile=/dev/null --work-tree="$work/files" add --all --force
tree=$(git write-tree)
unset GIT_INDEX_FILE

changed=$(
    GIT_ALTERNATE_OBJECT_DIRECTORIES="$(git -C openssl rev-parse --absolute-git-dir)/objects" \
        git diff --name-status --no-renames --diff-filter=d "$released" "$tree:openssl"
    git diff --name-status --no-renames --diff-filter=d HEAD "$tree" -- ':!openssl'
)
if [ -n "$changed" ]; then
    printf '%s\n' "These files are not those of $tag or of HEAD:" "$changed" >&2
    exit 1
fi

options=(-m "Package openssl-src $crate")
options+=(-m "The files that \`cargo package\` packs of commit $(git rev-parse HEAD), with OpenSSL from its tag $tag, which is commit $released.")
options+=(-p "$parent")
if [ "$(git config --bool commit.gpgsign)" = true ]; then options+=(-S); fi
commit=$(git commit-tree "$tree" "${options[@]}")
git update-ref refs/heads/packaged "$commit"
git update-ref "refs/tags/$name" "$commit"
echo "packaged and $name are $commit, with $(wc -l <"$work/list" | tr -d ' ') files."
echo "Push one after the other, and look whether both are there:"
echo "    git push $repository refs/heads/packaged"
echo "    git push $repository refs/tags/$name"
echo "    git ls-remote $repository refs/heads/packaged refs/tags/$name"
