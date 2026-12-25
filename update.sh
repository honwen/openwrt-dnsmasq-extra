#!/bin/bash
#
# update.sh - Auto-check and upgrade versions in openwrt-dnsmasq-extra Makefiles
#
# Copyright (C) 2026 honwen <https://github.com/honwen>
#
# Usage:
#   ./update.sh                     # Check all packages for updates (dry-run)
#   ./update.sh --update            # Apply updates to all outdated packages
#   ./update.sh --pkg dnsproxy      # Check/update a specific package only
#   ./update.sh --update --pkg aiodns
#   ./update.sh --commit            # Check + auto-commit each update
#   ./update.sh --update --commit   # Update all + commit
#   ./update.sh --lock aiodns       # Pin a package (skip in future scans)
#   ./update.sh --unlock aiodns
#
# GitHub API token (optional, avoids rate limits):
#   export GITHUB_TOKEN=ghp_xxxx
#

set -euo pipefail

BASE_DIR="$(cd "$(dirname "$0")" && pwd)"
LOCK_FILE="${BASE_DIR}/.version-locks"
GITHUB_API="https://api.github.com"
TODAY_DASH="$(date +%Y-%m-%d)"

# ─── colours ───────────────────────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# ─── packages to skip entirely (no external upstream) ───────────────
SKIP_PACKAGES=()

# ─── version lock ──────────────────────────────────────────────────────────────
declare -A VERSION_LOCKS
load_locks() {
    VERSION_LOCKS=()
    if [[ -f "$LOCK_FILE" ]]; then
        while IFS= read -r line; do
            line="${line%%#*}"
            line="$(echo "$line" | xargs)"
            [[ -z "$line" ]] && continue
            local name="${line%%=*}"
            local ver="${line#*=}"
            [[ "$name" == "$ver" ]] && ver="*"
            VERSION_LOCKS["$name"]="$ver"
        done < "$LOCK_FILE"
    fi
}

is_locked() {
    local name="$1" current_ver="$2"
    local locked_ver="${VERSION_LOCKS[$name]:-}"
    [[ -z "$locked_ver" ]] && return 1
    [[ "$locked_ver" == "*" ]] && return 0
    [[ "$locked_ver" == "$current_ver" ]] && return 0
    return 1
}

lock_pkg() {
    local name="$1" ver="${2:-}"
    local entry="$name"
    [[ -n "$ver" ]] && entry="${name}=${ver}"
    if [[ -f "$LOCK_FILE" ]]; then
        grep -v "^${name}=" "$LOCK_FILE" | grep -v "^${name}$" > "${LOCK_FILE}.tmp" && mv "${LOCK_FILE}.tmp" "$LOCK_FILE"
    fi
    echo "$entry" >> "$LOCK_FILE"
    echo -e "${GREEN}locked${NC}  ${name}$([ -n "$ver" ] && echo " @ ${ver}")"
}

unlock_pkg() {
    local name="$1"
    if [[ -f "$LOCK_FILE" ]]; then
        grep -v "^${name}=" "$LOCK_FILE" | grep -v "^${name}$" > "${LOCK_FILE}.tmp" || true
        mv "${LOCK_FILE}.tmp" "$LOCK_FILE"
    fi
    echo -e "${YELLOW}unlocked${NC}  ${name}"
}

list_locks() {
    if [[ -f "$LOCK_FILE" ]] && [[ -s "$LOCK_FILE" ]]; then
        echo ""
        echo -e "${BOLD}version locks:${NC}"
        while IFS= read -r line; do
            line="${line%%#*}"
            line="$(echo "$line" | xargs)"
            [[ -z "$line" ]] && continue
            echo -e "  ${CYAN}🔒${NC} ${line}"
        done < "$LOCK_FILE"
        echo ""
    else
        echo ""
        echo -e "no version locks set."
        echo ""
    fi
}

# ─── flags ─────────────────────────────────────────────────────────────────────
DO_UPDATE=false
DO_COMMIT=false
TARGET_PKG=""
CHECK_ALL=true
DO_LOCK=false
DO_UNLOCK=false
LOCK_PKG_NAME=""
LOCK_PKG_VER=""

# ─── usage ─────────────────────────────────────────────────────────────────────
usage() {
    sed -n '2,15s/^# //p' "$0"
    exit 0
}

# ─── parse args ────────────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
    case "$1" in
        --update|-u)    DO_UPDATE=true ;;
        --commit|-c)    DO_COMMIT=true ;;
        --pkg|-p)       TARGET_PKG="$2"; CHECK_ALL=false; shift ;;
        --lock|-l)      DO_LOCK=true; LOCK_PKG_NAME="$2"; shift ;;
        --unlock|-k)    DO_UNLOCK=true; LOCK_PKG_NAME="$2"; shift ;;
        --help|-h)      usage ;;
        *)              echo -e "${RED}Unknown option: $1${NC}"; usage ;;
    esac
    shift
done

load_locks

# ─── helpers ───────────────────────────────────────────────────────────────────

# Extract the first uncommented value of a Makefile variable.
make_get_var() {
    local f="$1" var="$2"
    awk -F':=' -v key="$var" '$1 == key {print $2; exit}' "$f"
}

# Extract GitHub owner/repo from the Makefile.
# Handles both:
#   "https://github.com/AdguardTeam/dnsproxy/releases/download/v$(PKG_UPSTREAM_VERSION)/"
#   "https://github.com/pymumu/smartdns.git"
make_get_github_repo() {
    local f="$1"
    local url raw_repo pkg_name

    url=$(grep -m1 '^PKG_SOURCE_URL:=https\?://github\.com/' "$f" 2>/dev/null)
    if [[ -z "$url" ]]; then
        echo ""
        return
    fi

    # Extract owner/repo from releases/download URL
    raw_repo=$(echo "$url" | sed -n 's|.*github\.com/\([^/]*/[^/]*\)/releases/download/.*|\1|p')
    if [[ -z "$raw_repo" ]]; then
        # Try git URL pattern: github.com/owner/repo.git
        raw_repo=$(echo "$url" | sed -n 's|.*github\.com/\([^/]*/[^/]*\)\.git.*|\1|p')
    fi

    # Expand $(PKG_NAME) if present
    if echo "$raw_repo" | grep -q '\$(PKG_NAME)'; then
        pkg_name=$(make_get_var "$f" "PKG_NAME")
        local search='$(PKG_NAME)'
        raw_repo="${raw_repo//$search/$pkg_name}"
    fi

    echo "$raw_repo"
}

# Determine package source type: "releases", "git", "generate", or "none"
make_get_source_type() {
    local f="$1"
    local dir
    dir="$(dirname "$f")"
    local url

    # Check for generate.sh first (generated data packages)
    if [[ -x "${dir}/generate.sh" ]]; then
        echo "generate"
        return
    fi

    url=$(grep -m1 '^PKG_SOURCE_URL:=' "$f" 2>/dev/null)

    if echo "$url" | grep -q '/releases/download/'; then
        echo "releases"
    elif echo "$url" | grep -q '\.git'; then
        echo "git"
    elif grep -qm1 '^PKG_SOURCE_PROTO:=git' "$f" 2>/dev/null; then
        echo "git"
    else
        echo "none"
    fi
}

# Fetch the latest stable release tag for a GitHub repo.
# Uses git ls-remote (no rate limit) with GitHub API fallback.
# Returns the tag name as-is (caller handles prefix stripping).
github_latest_tag() {
    local owner_repo="$1" hint_prefix="${2:-}" hint_shape="${3:-}"
    local tag="" all_tags=""

    # ── method 1: git ls-remote ──────────────────────────────────────────
    # Use a temp variable to avoid pipefail issues with empty results
    all_tags=$(git ls-remote --tags "https://github.com/${owner_repo}.git" 2>/dev/null \
        | sed -n 's|.*refs/tags/||p' \
        | sed 's|\^{}||' \
        | grep -vE '(rc|alpha|beta|dev|pre|canary|nightly|not-quite|test|experimental|unstable|draft)' || true)

    if [[ -n "$all_tags" ]]; then
        # First, prefer tags matching the current version's shape (e.g. vYYYY.MMDD),
        # so legacy tags in a different format (v20220524) don't win sort -V
        if [[ -n "$hint_shape" ]]; then
            tag=$(echo "$all_tags" \
                | grep -E "^${hint_shape}$" \
                | sort -V | tail -1 2>/dev/null || true)
            tag="${tag:-}"
        fi

        # Next, try to match version-like tags (digits or v+digit)
        if [[ -z "$tag" ]]; then
            tag=$(echo "$all_tags" \
                | grep -E '^(v?[0-9]|[0-9])' \
                | sort -V | tail -1 2>/dev/null || true)
            tag="${tag:-}"
        fi

        # If no numeric tags, try the hint prefix (e.g., "Release", "build-")
        if [[ -z "$tag" ]] && [[ -n "$hint_prefix" ]]; then
            tag=$(echo "$all_tags" \
                | grep "^${hint_prefix}" \
                | sort -V | tail -1 2>/dev/null || true)
            tag="${tag:-}"
        fi

        # Last resort: take the last tag from sort -V of all tags
        if [[ -z "$tag" ]]; then
            tag=$(echo "$all_tags" | sort -V | tail -1 2>/dev/null || true)
            tag="${tag:-}"
        fi
    fi

    # ── method 2: fallback to GitHub API ─────────────────────────────────
    if [[ -z "$tag" ]]; then
        local url="${GITHUB_API}/repos/${owner_repo}/releases/latest"
        local curl_opts=(-s -f -L --connect-timeout 10 --max-time 15)
        local header=()

        if [[ -n "${GITHUB_TOKEN:-}" ]]; then
            header=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
        fi

        local resp http_code
        resp=$(curl "${curl_opts[@]}" "${header[@]}" -w '\n%{http_code}' "$url" 2>/dev/null) || true
        resp="${resp:-}"
        http_code=$(echo "$resp" | tail -1)
        resp=$(echo "$resp" | sed '$d')

        if [[ "$http_code" != "200" ]]; then
            echo ""
            return 0
        fi

        tag=$(echo "$resp" | grep -m1 '"tag_name"' | sed 's/.*"tag_name": *"\([^"]*\)".*/\1/')
        tag="${tag:-}"
    fi

    [[ -z "$tag" ]] && { echo ""; return 0; }
    echo "$tag"
}

# Get the HEAD commit hash for a GitHub repo (default branch).
github_head_commit() {
    local owner_repo="$1"
    git ls-remote "https://github.com/${owner_repo}.git" HEAD 2>/dev/null \
        | awk '{print $1}' \
        | head -1
}

# Get the UTC committer date (YYYY-MM-DD) of a commit via the GitHub API.
# Prints "" on failure (caller falls back to TODAY_DASH).
github_commit_date() {
    local owner_repo="$1" commit="$2"
    local curl_opts=(-s -f -L --connect-timeout 10 --max-time 15)
    local header=()
    [[ -n "${GITHUB_TOKEN:-}" ]] && header=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
    local resp
    resp=$(curl "${curl_opts[@]}" "${header[@]}" \
        "${GITHUB_API}/repos/${owner_repo}/commits/${commit}" 2>/dev/null) || true
    [[ -z "$resp" ]] && { echo ""; return 0; }
    local date
    date=$(echo "$resp" | grep -m1 -A3 '"committer"' | grep -m1 '"date"' | sed 's/.*"date": *"\([^"]*\)".*/\1/')
    [[ -z "$date" ]] && date=$(echo "$resp" | grep -m1 '"date"' | sed 's/.*"date": *"\([^"]*\)".*/\1/')
    echo "${date%%T*}"
}

# Get the commit hash for a specific tag from git ls-remote.
# Annotated tags are dereferenced (refs/tags/X^{}) to the commit they point to.
github_tag_commit() {
    local owner_repo="$1" tag="$2"
    local out commit
    # Query the tag and its ^{} peel explicitly: an exact tag pattern alone
    # does not return the deref line of annotated tags
    out=$(git ls-remote --tags "https://github.com/${owner_repo}.git" "refs/tags/${tag}^{}" "refs/tags/${tag}" 2>/dev/null)
    commit=$(echo "$out" | grep -F '^{}' | awk '{print $1}' | head -1)
    [[ -z "$commit" ]] && commit=$(echo "$out" | awk '{print $1}' | head -1)
    echo "$commit"
}

# Find the highest (sort -V) tag pointing at the given commit.
# Optional hint_prefix restricts matches (e.g. "Release"); pre-release-style
# tags (nightly, rc, ...) are excluded. Prints "" if no tag matches.
github_tag_at_commit() {
    local owner_repo="$1" commit="$2" hint_prefix="${3:-}"
    local tags
    tags=$(git ls-remote --tags "https://github.com/${owner_repo}.git" 2>/dev/null \
        | awk -v c="$commit" '$1 == c {print $2}' \
        | sed -n 's|refs/tags/||p' \
        | sed 's|\^{}||' \
        | grep -vE '(rc|alpha|beta|dev|pre|canary|nightly|not-quite|test|experimental|unstable|draft)' || true)
    [[ -z "$tags" ]] && { echo ""; return 0; }
    if [[ -n "$hint_prefix" ]]; then
        tags=$(echo "$tags" | grep "^${hint_prefix}" || true)
    fi
    [[ -z "$tags" ]] && { echo ""; return 0; }
    echo "$tags" | sort -V | tail -1
}

# Strip leading 'v'/'V' from a version string (for releases-based packages).
# For git-based packages or non-standard tags, returns the tag as-is.
strip_version_prefix() {
    local tag="$1"
    # Only strip 'v'/'V' if the tag looks like a version (v+digits)
    if [[ "$tag" =~ ^[vV][0-9] ]]; then
        tag="${tag#v}"
        tag="${tag#V}"
    fi
    echo "$tag"
}

# Build a regex matching tags of the same "shape" as the given version:
# digit runs become [0-9]+, dots escaped, leading v/V made optional.
# E.g. "v2025.1121" -> "[vV]?[0-9]+\.[0-9]+"  (excludes old "v20220524"-style tags)
version_shape_re() {
    local ver="${1#[vV]}"
    ver="${ver//./\\.}"
    ver=$(echo "$ver" | sed 's/[0-9]\+/[0-9]+/g')
    echo "[vV]?${ver}"
}

# Compare two version strings using sort -V.
# Returns 0 (true) if $1 < $2 (i.e. an update is available).
version_lt() {
    local a="$1" b="$2"
    [[ "$a" != "$b" ]] && [[ "$(printf '%s\n%s\n' "$a" "$b" | sort -V | head -1)" == "$a" ]]
}

# ─── API cache ─────────────────────────────────────────────────────────────────
declare -A TAG_CACHE
declare -A COMMIT_CACHE

# ─── process a "generate" type package (data generated by generate.sh) ──────────
# Returns: 0 = up-to-date, 1 = error, 2 = update available, 3 = locked
process_generate() {
    local dir="$1" mf="$2" pkg_name="$3" pkg_dir="$4"
    local gen_script="${dir}/generate.sh"

    local current_date
    current_date=$(make_get_var "$mf" "PKG_SOURCE_DATE")

    if [[ -z "$current_date" ]]; then
        echo -e "  ${YELLOW}skip${NC}  ${pkg_dir} (${pkg_name}): PKG_SOURCE_DATE not found"
        return 1
    fi

    # Check version lock
    if is_locked "$pkg_name" "$current_date"; then
        local lock_info="🔒"
        [[ "${VERSION_LOCKS[$pkg_name]}" != "*" ]] && lock_info="🔒 @${VERSION_LOCKS[$pkg_name]}"
        echo -e "  ${CYAN}lock${NC}  ${pkg_dir} (${pkg_name}): ${current_date} ${lock_info}"
        return 3
    fi

    # Compare date stamps: YYYY-MM-DD format
    if [[ "$current_date" != "$TODAY_DASH" ]]; then
        echo -e "  ${GREEN}UPDATE${NC} ${pkg_dir} (${pkg_name}): data ${current_date} -> ${BOLD}${TODAY_DASH}${NC}  [generate.sh]"

        if $DO_UPDATE; then
            echo -e "         -> running ${gen_script}..."
            if bash "$gen_script"; then
                echo -e "         -> ${GREEN}generate.sh completed, PKG_SOURCE_DATE -> ${TODAY_DASH}${NC}"

                if $DO_COMMIT; then
                    local msg="update data: ${pkg_name} @${TODAY_DASH}"
                    git -C "$BASE_DIR" add "${dir}/"
                    if git -C "$BASE_DIR" diff --cached --quiet; then
                        echo -e "         -> ${YELLOW}no changes to commit${NC}"
                    else
                        git -C "$BASE_DIR" commit -m "${msg}" \
                            -m "Regenerated data files via generate.sh" \
                            -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>" \
                            >/dev/null 2>&1
                        echo -e "         -> ${GREEN}committed: ${msg}${NC}"
                    fi
                fi
            else
                echo -e "         -> ${RED}generate.sh failed${NC}"
                return 1
            fi
        fi
        return 2
    else
        echo -e "  ok     ${pkg_dir} (${pkg_name}): ${current_date}  [generate.sh]"
        return 0
    fi
}

# ─── process one Makefile ──────────────────────────────────────────────────────
# Returns: 0 = up-to-date, 1 = skipped/error, 2 = update available, 3 = locked
process_makefile() {
    local dir="$1"
    local mf="${dir}/Makefile"
    local pkg_dir
    pkg_dir="$(basename "$dir")"

    # Parse Makefile
    local pkg_name source_type github_repo
    pkg_name=$(make_get_var "$mf" "PKG_NAME")
    source_type=$(make_get_source_type "$mf")
    github_repo=$(make_get_github_repo "$mf")

    if [[ -z "$pkg_name" ]]; then
        echo -e "  ${YELLOW}skip${NC}  ${pkg_dir}: PKG_NAME not found"
        return 1
    fi

    # Skip internal packages
    for skip in "${SKIP_PACKAGES[@]}"; do
        if [[ "$pkg_name" == "$skip" ]]; then
            echo -e "  ${YELLOW}skip${NC}  ${pkg_dir} (${pkg_name}): internal package, no external upstream"
            return 1
        fi
    done

    # ── handle "generate" type (data packages with generate.sh) ─────────
    if [[ "$source_type" == "generate" ]]; then
        process_generate "$dir" "$mf" "$pkg_name" "$pkg_dir"
        return $?
    fi

    if [[ "$source_type" == "none" ]]; then
        echo -e "  ${YELLOW}skip${NC}  ${pkg_dir} (${pkg_name}): no GitHub source URL found"
        return 1
    fi

    if [[ -z "$github_repo" ]]; then
        echo -e "  ${YELLOW}skip${NC}  ${pkg_dir} (${pkg_name}): unable to parse GitHub repo"
        return 1
    fi

    local upstream revision source_date current_ver lock_ver
    upstream=$(make_get_var "$mf" PKG_UPSTREAM_VERSION)
    revision=$(make_get_var "$mf" PKG_SOURCE_VERSION)
    source_date=$(make_get_var "$mf" PKG_SOURCE_DATE)
    current_ver="$upstream"
    [[ "$source_type" == git ]] && current_ver="$revision"
    if [[ -z "$current_ver" ]]; then
        echo -e "  ${RED}fail${NC}  $pkg_dir: missing upstream version or commit"
        return 1
    fi

    # Retain locks on release tags, Git revisions and dcompass dates.
    lock_ver="${upstream:-$revision}"
    if [[ "$lock_ver" == build-* ]]; then
        lock_ver="${lock_ver#build-}"
        lock_ver="${lock_ver%_*}"
    fi
    if is_locked "$pkg_name" "$lock_ver"; then
        echo -e "  ${CYAN}lock${NC}  $pkg_dir ($pkg_name): $lock_ver"
        return 3
    fi

    local new_upstream="$upstream" new_revision="$revision" new_date="$source_date"
    local latest_tag="" latest_ver="" cache_key
    if [[ "$source_type" == git ]]; then
        cache_key="$github_repo|HEAD"
        if [[ -z "${COMMIT_CACHE[$cache_key]:-}" ]]; then
            COMMIT_CACHE[$cache_key]=$(github_head_commit "$github_repo")
        fi
        new_revision="${COMMIT_CACHE[$cache_key]}"
        if [[ ! "$new_revision" =~ ^[0-9a-f]{40}$ ]]; then
            echo -e "  ${RED}fail${NC}  $pkg_dir: missing HEAD for $github_repo"
            return 1
        fi
        latest_ver="$new_revision"
        # SmartDNS tracks a release label as well as a Git commit.
        if [[ -n "$upstream" ]]; then
            latest_tag=$(github_tag_at_commit "$github_repo" "$new_revision" "${upstream%%[0-9]*}")
            if [[ -n "$latest_tag" ]]; then
                [[ "$latest_tag" =~ ^Release[0-9]+(\.[0-9]+)*(-RC[0-9]+)?$ ]] || {
                    echo -e "  ${RED}fail${NC}  $pkg_dir: unsupported release $latest_tag"
                    return 1
                }
                new_upstream="$latest_tag"
            fi
        fi
        if [[ -n "$source_date" ]]; then
            new_date=$(github_commit_date "$github_repo" "$new_revision")
            [[ "$new_revision" != "$revision" ]] && new_date="${new_date:-$TODAY_DASH}"
        fi
    else
        local hint_shape hint_prefix="v" tag_commit
        [[ "$upstream" == build-* ]] && hint_prefix="build-"
        hint_shape=$(version_shape_re "$upstream")
        cache_key="$github_repo|$hint_prefix|$hint_shape"
        if [[ -z "${TAG_CACHE[$cache_key]:-}" ]]; then
            TAG_CACHE[$cache_key]=$(github_latest_tag "$github_repo" "$hint_prefix" "$hint_shape")
        fi
        latest_tag="${TAG_CACHE[$cache_key]}"
        latest_ver=$(strip_version_prefix "$latest_tag")
        if [[ "$upstream" == build-* ]]; then
            [[ "$latest_tag" =~ ^build-[0-9]+_[0-9]+$ ]] || {
                echo -e "  ${RED}fail${NC}  $pkg_dir: invalid build tag $latest_tag"
                return 1
            }
        elif [[ ! "$latest_ver" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
            echo -e "  ${RED}fail${NC}  $pkg_dir: invalid release tag $latest_tag"
            return 1
        fi
        local current
        current=$(strip_version_prefix "$upstream")
        if version_lt "$current" "$latest_ver"; then
            new_upstream="$latest_ver"
            [[ "$upstream" == v* ]] && new_upstream="$latest_tag"
            # An asset with @<commit> must use the new tag's commit.
            if [[ -n "$revision" ]]; then
                tag_commit=$(github_tag_commit "$github_repo" "$latest_tag")
                if [[ ! "$tag_commit" =~ ^[0-9a-f]{40}$ ]]; then
                    echo -e "  ${RED}fail${NC}  $pkg_dir: cannot resolve $latest_tag"
                    return 1
                fi
                new_revision="${tag_commit:0:${#revision}}"
            fi
        fi
        # Never take a date from an older release.
        if [[ -n "$source_date" && "$(strip_version_prefix "$new_upstream")" == "$latest_ver" ]]; then
            tag_commit=$(github_tag_commit "$github_repo" "$latest_tag")
            new_date=""
            [[ -n "$tag_commit" ]] && new_date=$(github_commit_date "$github_repo" "$tag_commit")
            [[ "$new_upstream" != "$upstream" ]] && new_date="${new_date:-$TODAY_DASH}"
        fi
        latest_ver="$new_upstream"
    fi

    new_date="${new_date:-$source_date}"
    if [[ -n "$new_date" && ! "$new_date" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
        echo -e "  ${RED}fail${NC}  $pkg_dir: invalid source date $new_date"
        return 1
    fi
    if [[ "$new_upstream" == "$upstream" && "$new_revision" == "$revision" && "$new_date" == "$source_date" ]]; then
        echo -e "  ok     $pkg_dir ($pkg_name): $current_ver  [$github_repo]"
        return 0
    fi

    echo -e "  ${GREEN}UPDATE${NC} $pkg_dir ($pkg_name): $current_ver -> $latest_ver  [$github_repo]"
    [[ "$new_upstream" == "$upstream" ]] || echo "         tag: $upstream -> $new_upstream"
    [[ "$new_date" == "$source_date" ]] || echo "         date: $source_date -> $new_date"
    $DO_UPDATE || return 2

    sed -i -e "s/^PKG_UPSTREAM_VERSION:=.*/PKG_UPSTREAM_VERSION:=$new_upstream/" \
           -e "s/^PKG_SOURCE_VERSION:=.*/PKG_SOURCE_VERSION:=$new_revision/" \
           -e "s/^PKG_SOURCE_DATE:=.*/PKG_SOURCE_DATE:=$new_date/" "$mf" || return 1

    if $DO_COMMIT; then
        local msg="bump $pkg_name ${current_ver:0:10} -> ${latest_ver:0:10}"
        if [[ "$current_ver" == "$latest_ver" ]]; then
            msg="sync $pkg_name $new_upstream $new_date"
        fi
        git -C "$BASE_DIR" add "${dir}/Makefile"
        if git -C "$BASE_DIR" diff --cached --quiet; then
            echo -e "         -> ${YELLOW}no changes to commit${NC}"
        else
            local source_ref="Source: https://github.com/${github_repo}/releases/tag/${latest_tag}"
            if [[ "$source_type" == "git" ]]; then
                source_ref="Source: https://github.com/${github_repo}/commit/${latest_ver}"
            fi
            git -C "$BASE_DIR" commit -m "${msg}" \
                -m "${source_ref}" \
                -m "Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>" \
                >/dev/null 2>&1
            echo -e "         -> ${GREEN}committed: ${msg}${NC}"
        fi
    fi
    return 2
}

# ─── main ──────────────────────────────────────────────────────────────────────
main() {
    if $DO_LOCK; then
        load_locks
        lock_pkg "$LOCK_PKG_NAME"
        exit 0
    fi
    if $DO_UNLOCK; then
        load_locks
        unlock_pkg "$LOCK_PKG_NAME"
        exit 0
    fi

    list_locks

    echo -e "${BOLD}openwrt-dnsmasq-extra :: version check${NC}"
    echo -e "date: ${TODAY_DASH}  |  mode: $($DO_UPDATE && echo 'update' || echo 'dry-run')$($DO_COMMIT && echo ' + commit')"
    echo ""

    local dirs=()
    if $CHECK_ALL; then
        for d in "$BASE_DIR"/*/; do
            local name
            name="$(basename "$d")"
            # Skip hidden directories and deprecated
            [[ "$name" == .* ]] && continue
            [[ "$name" == ".deprecated" ]] && continue
            [[ -f "${d}/Makefile" ]] && dirs+=("$d")
        done
    else
        local d="${BASE_DIR}/${TARGET_PKG}"
        if [[ -d "$d" ]] && [[ -f "${d}/Makefile" ]]; then
            dirs+=("$d")
        else
            echo -e "${RED}Error: package '${TARGET_PKG}' not found${NC}"
            exit 1
        fi
    fi

    # Split into regular and generate dirs; generate (dnsmasq-extra) runs last
    local regular_dirs=() generate_dirs=()
    for d in "${dirs[@]}"; do
        if [[ -x "${d}/generate.sh" ]]; then
            generate_dirs+=("$d")
        else
            regular_dirs+=("$d")
        fi
    done

    # Sort each group for consistent output
    ((${#regular_dirs[@]} == 0)) || readarray -t regular_dirs < <(printf '%s\n' "${regular_dirs[@]}" | sort)
    ((${#generate_dirs[@]} == 0)) || readarray -t generate_dirs < <(printf '%s\n' "${generate_dirs[@]}" | sort)

    local total=0 skipped=0 updates=0 locked=0
    for d in "${regular_dirs[@]}" "${generate_dirs[@]}"; do
        local rc=0
        process_makefile "$d" || rc=$?
        total=$((total + 1))
        case $rc in
            0)  ;;
            1)  skipped=$((skipped + 1)) ;;
            2)  updates=$((updates + 1)) ;;
            3)  locked=$((locked + 1)) ;;
        esac
    done

    echo ""
    echo -e "${BOLD}Summary:${NC} ${total} packages scanned, ${GREEN}${updates}${NC} update(s) available"
    if [[ $locked -gt 0 ]]; then
        echo -e "         ${CYAN}${locked}${NC} locked (skipped)"
    fi
    if [[ $skipped -gt 0 ]]; then
        echo -e "         ${YELLOW}${skipped}${NC} skipped (no releases source / internal package / API error)"
    fi

    if [[ $updates -gt 0 ]] && ! $DO_UPDATE; then
        echo ""
        echo -e "Run ${CYAN}./update.sh --update${NC} to apply these updates."
    fi
    echo ""
}

main