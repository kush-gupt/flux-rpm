#!/bin/bash
# Discover files a new upstream release installs and add any that are
# missing from the spec's %files section.
#
# The daily update job previously only bumped Version / sources /
# changelog. New plugins, commands, and man-page sections then failed
# RPM packaging ("Installed (but unpackaged) file(s) found") — the
# same gap that needed a follow-up for flux-account-fairshare-emulate
# in 0.60.0 and that broke the 0.61.0 accounting bump.
#
# Top-level shared libraries are discovered in their versioned form
# (libfoo.so.<current-age> plus the full version name) from each
# library's -version-info, and pkg-config files from pkgconfig_DATA.
# The flux-core 0.91.0 bump proved both classes invisible to the
# earlier version: the unversioned .so candidate was swallowed by the
# devel subpackage's %{_libdir}/*.so glob, and pkgconfig was skipped
# outright, so libflux-resourcecount and flux-resourcecount.pc shipped
# unpackaged while the PR claimed %files was synced.
#
# The flux-accounting 0.64.0 bump exposed the generic *_DATA loop: it
# only ever emitted cron.daily destinations, so the new bash
# completion drop-in (dist_fluxbashcompletion_DATA, installed to
# ${datadir}/flux/bash-completion via a configure.ac @var@ dir) was
# seen and silently dropped. The generic loop now packages any
# install entry whose directory resolves (including @var@ dirs from
# configure.ac and the ${datadir} family), and reports the ones it
# cannot resolve to UNRESOLVED_FILE so the PR body can flag them
# instead of asserting %files was synced.
#
# Usage: sync-spec-files.sh SPEC SRC_TREE [NOTES_FILE] [UNRESOLVED_FILE]
#
# NOTES_FILE (default: /tmp/added_files.txt) receives changelog bullets
# for files added to or dropped from %files. The script is idempotent:
# a second run on the same spec/tree is a no-op.
set -euo pipefail

usage() {
    echo "Usage: $0 SPEC SRC_TREE [NOTES_FILE]" >&2
    exit 2
}

# Join automake / cmake backslash continuations so each assignment or
# install() call is a single line.
flatten_continuations() {
    awk '
        {
            line = $0
            sub(/[[:space:]]+$/, "", line)
            if (cont) {
                sub(/^[[:space:]]+/, "", line)
                buf = buf " " line
            } else {
                buf = line
            }
            if (buf ~ /\\$/) {
                sub(/\\$/, "", buf)
                sub(/[[:space:]]+$/, "", buf)
                cont = 1
                next
            }
            print buf
            buf = ""
            cont = 0
        }
        END { if (cont && buf != "") print buf }
    '
}

# Resolve a directory variable whose value lives in configure.ac,
# e.g. fluxbashcompletiondir in:
#   AC_ARG_WITH([fluxbashcompletiondir],
#       [AS_HELP_STRING([--with-fluxbashcompletiondir=DIR], [...])],
#       [fluxbashcompletiondir=$withval],
#       [fluxbashcompletiondir='${datadir}/flux/bash-completion'])
# Prints the raw (unexpanded) value of the last assignment that is
# not just a passthrough of the --with value, or nothing.
resolve_ac_subst() {
    local cac=$1 var=$2 cand val=""
    [[ -f "$cac" ]] || return 0
    while IFS= read -r cand; do
        cand=${cand#*=}
        cand=${cand//\'/}
        cand=${cand//\"/}
        cand=${cand//[[:space:]]/}
        [[ -n "$cand" ]] || continue
        [[ "$cand" == *withval* || "$cand" == *with_* ]] && continue
        val=$cand
    done < <(grep -o "${var}=[^],)]*" "$cac" 2>/dev/null || true)
    # AS_VAR_SET(fluxsecuritycfdir, $sysconfdir/flux/security/conf.d)
    # The variable name may or may not be bracketed, and the value
    # may be bracketed too; strip the call's closing paren and any
    # value brackets after extracting it.
    while IFS= read -r cand; do
        cand=${cand#*,}
        cand=${cand//\'/}
        cand=${cand//\"/}
        cand=${cand//[[:space:]]/}
        cand=${cand%)}
        cand=${cand#"["}
        cand=${cand%"]"}
        [[ -n "$cand" ]] || continue
        [[ "$cand" == *withval* || "$cand" == *with_* ]] && continue
        val=$cand
    done < <(grep -oE "AS_VAR_SET\(\[?${var}\]?,[^)]*\)" "$cac" 2>/dev/null || true)
    # adl_RECURSIVE_EVAL(["$libdir/flux/modules"], [fluxmoddir])
    while IFS= read -r cand; do
        cand=${cand#*\"}
        cand=${cand%%\"*}
        [[ -n "$cand" ]] || continue
        val=$cand
    done < <(grep -o "adl_RECURSIVE_EVAL(\[\"[^\"]*\"\], \[${var}\])" "$cac" 2>/dev/null || true)
    [[ -n "$val" ]] && echo "$val"
    return 0
}

# Resolve a Makefile.am directory value to an RPM %files path.
# $2 (optional) is the source tree root, used to expand @var@
# autoconf substitutions from configure.ac (0.64.0: etc/Makefile.am
# sets fluxbashcompletiondir = @fluxbashcompletiondir@, a value that
# only exists as the AC_ARG_WITH default in configure.ac).
resolve_am_dir() {
    local raw=$1 src=${2:-}
    local var val guard=0
    while [[ "$raw" == *@*@* && $guard -lt 3 ]]; do
        guard=$((guard + 1))
        var=$(echo "$raw" | sed -n 's/.*@\([A-Za-z_][A-Za-z0-9_]*\)@.*/\1/p')
        [[ -n "$var" ]] || break
        val=$(resolve_ac_subst "$src/configure.ac" "$var")
        [[ -n "$val" ]] || return 1
        raw=${raw//@${var}@/$val}
    done
    [[ "$raw" == *@* ]] && return 1
    # Normalize bare $var (configure.ac shell style, e.g. the
    # AS_VAR_SET value $sysconfdir/flux/security/conf.d) to $(var)
    # so the mappings below apply.
    raw=$(echo "$raw" | sed -E 's/\$([A-Za-z_][A-Za-z0-9_]*)/\$\(\1\)/g')
    raw=${raw//\$\(fluxlibdir\)/%{_libdir\}\/flux}
    raw=${raw//\$\(fluxcmddir\)/%{_libexecdir\}\/flux\/cmd}
    raw=${raw//\$\(fluxrc1dir\)/%{_sysconfdir\}\/flux\/rc1.d}
    raw=${raw//\$\(fluxrc3dir\)/%{_sysconfdir\}\/flux\/rc3.d}
    raw=${raw//\$\(fluxmoddir\)/%{_libdir\}\/flux\/modules}
    raw=${raw//\$\(fluxconfdir\)/%{_sysconfdir\}\/flux}
    raw=${raw//\$\(fluxdatadir\)/%{_datadir\}\/flux}
    raw=${raw//\$\(fluxlibexecdir\)/%{_libexecdir\}\/flux}
    raw=${raw//\$\(libexecdir\)/%{_libexecdir\}}
    raw=${raw//\$\{libexecdir\}/%{_libexecdir\}}
    raw=${raw//\$\(libdir\)/%{_libdir\}}
    raw=${raw//\$\{libdir\}/%{_libdir\}}
    raw=${raw//\$\(sysconfdir\)/%{_sysconfdir\}}
    raw=${raw//\$\{sysconfdir\}/%{_sysconfdir\}}
    raw=${raw//\$\(datadir\)/%{_datadir\}}
    raw=${raw//\$\{datadir\}/%{_datadir\}}
    raw=${raw//\$\(datarootdir\)/%{_datadir\}}
    raw=${raw//\$\{datarootdir\}/%{_datadir\}}
    raw=${raw//\$\(includedir\)/%{_includedir\}}
    raw=${raw//\$\{includedir\}/%{_includedir\}}
    # Automake's per-package dirs (pkgdatadir = datadir/<name>, ...).
    if [[ -n "${SPEC_NAME:-}" ]]; then
        raw=${raw//\$\(pkgdatadir\)/%{_datadir\}\/$SPEC_NAME}
        raw=${raw//\$\{pkgdatadir\}/%{_datadir\}\/$SPEC_NAME}
        raw=${raw//\$\(pkglibdir\)/%{_libdir\}\/$SPEC_NAME}
        raw=${raw//\$\{pkglibdir\}/%{_libdir\}\/$SPEC_NAME}
        raw=${raw//\$\(pkglibexecdir\)/%{_libexecdir\}\/$SPEC_NAME}
        raw=${raw//\$\{pkglibexecdir\}/%{_libexecdir\}\/$SPEC_NAME}
        raw=${raw//\$\(pkgincludedir\)/%{_includedir\}\/$SPEC_NAME}
        raw=${raw//\$\{pkgincludedir\}/%{_includedir\}\/$SPEC_NAME}
    fi
    # %{_tmpfilesdir} is /usr/lib/tmpfiles.d, not %{_libdir} (/usr/lib64).
    raw=${raw//\$\(prefix\)\/lib\/tmpfiles.d/%{_tmpfilesdir\}}
    raw=${raw//\$\{prefix\}\/lib\/tmpfiles.d/%{_tmpfilesdir\}}
    raw=${raw//\$\(prefix\)\/libexec/%{_libexecdir\}}
    raw=${raw//\$\{prefix\}\/libexec/%{_libexecdir\}}
    raw=${raw//\$\(prefix\)\/lib/%{_libdir\}}
    raw=${raw//\$\{prefix\}\/lib/%{_libdir\}}
    raw=${raw//\$\(prefix\)\/etc/%{_sysconfdir\}}
    raw=${raw//\$\{prefix\}\/etc/%{_sysconfdir\}}
    raw=${raw%/}
    # Refuse anything we could not fully expand, and anything that is
    # not recognizably an RPM macro path or an absolute path (an
    # AC_ARG_WITH help-string placeholder like DIR must not leak
    # through as a destination).
    if [[ "$raw" == *'$'* || "$raw" == *'@'* ]]; then
        echo ""
        return 1
    fi
    case "$raw" in
        %\{*|/*) ;;
        *) echo ""; return 1 ;;
    esac
    echo "$raw"
}

# Normalize a raw install-dir value to the directory name it
# denotes: last path component, autoconf/shell punctuation stripped,
# and a trailing "dir" suffix dropped (luadir -> lua,
# fluxbashcompletiondir -> fluxbashcompletion).
unresolved_dir_name() {
    local name=${1##*/}
    name=$(printf '%s' "$name" | tr -d '$(){}@' | tr -d "\"'")
    if [[ ${#name} -gt 3 && $name == *dir ]]; then
        name=${name%dir}
    fi
    printf '%s' "$name"
}

# True if an existing %files entry covers a bare-basename item of an
# unresolved entry. A same-named file packaged somewhere else proves
# nothing: the entry's parent directory must be the directory the
# item installs to (the normalized install-dir name). A glob parent
# component (a version subdir, as in the lua tree) defers to the
# literal component before it. An entry that names the install
# directory itself also covers the item: RPM includes a listed
# directory recursively.
entry_covers_bare_item() {
    local entry=$1 base=$2 norm_dir=$3
    local last parent prev
    last="${entry##*/}"
    if [[ -n "$norm_dir" && "$last" == "$norm_dir" && "$last" != "$base" \
       && "$last" != *.* ]]; then
        return 0
    fi
    # The entry's final component may itself be a glob (e.g.
    # %{_datadir}/lua/*/*.lua covers any bare lua file in the tree).
    # The unquoted RHS is the point: bash [[ == ]] glob-matches.
    # shellcheck disable=SC2053
    [[ "$base" == $last ]] || return 1
    [[ "$entry" == */* ]] || return 1
    parent="${entry%/*}"
    parent="${parent##*/}"
    if [[ "$parent" == *'*'* ]]; then
        prev="${entry%/*}"
        prev="${prev%/*}"
        prev="${prev##*/}"
        [[ "$prev" == "$norm_dir" ]] && return 0
        return 1
    fi
    [[ "$parent" == "$norm_dir" ]]
}

# True if every item of an unresolved entry is covered by an
# existing %files line already. Coverage requires a path or
# directory match, never a basename alone:
#  * the entry names the item's exact relative path, or its tail
#    after the last glob component does (version-glob trees);
#  * the entry names the install directory itself, or the item's
#    parent directory (RPM includes a listed directory recursively);
#  * for a bare basename, entry_covers_bare_item requires the
#    entry's parent directory to be the install directory.
# This keeps genuinely unresolvable but covered entries quiet —
# e.g. flux-core's lua_DATA, whose $(luadir) depends on the lua
# version and which the spec covers with %{_datadir}/lua/*/...
# globs — without letting an unrelated same-named file elsewhere
# silence a real gap.
unresolved_items_covered() {
    local dir_val=$1 items=$2
    local item base raw entry tail parent covered norm_dir i lastglob
    local -a entries=() comps=()
    norm_dir=$(unresolved_dir_name "$dir_val")
    for raw in "${spec_lines[@]}"; do
        entry=$(normalize_files_entry "$raw")
        [[ -n "$entry" ]] || continue
        entries+=("$entry")
    done
    for item in $items; do
        item="${item%.in}"
        base="${item##*/}"
        covered=0
        for entry in "${entries[@]}"; do
            if [[ "$item" == */* ]]; then
                if [[ -n "$norm_dir" && "${entry##*/}" == "$norm_dir" \
                   && "${entry##*/}" != *.* ]]; then
                    covered=1
                    break
                fi
                if [[ "$entry" == */"$item" || "$entry" == "$item" ]]; then
                    covered=1
                    break
                fi
                if [[ "$entry" == *'*'* ]]; then
                    IFS='/' read -r -a comps <<< "$entry"
                    lastglob=-1
                    for i in "${!comps[@]}"; do
                        [[ "${comps[$i]}" == *'*'* ]] && lastglob=$i
                    done
                    if [[ $lastglob -ge 0 ]]; then
                        tail=$(printf '/%s' "${comps[@]:$((lastglob + 1))}")
                        if [[ "${tail#/}" == "$item" ]]; then
                            covered=1
                            break
                        fi
                    fi
                fi
                parent="${item%/*}"
                if [[ "$entry" == */"$parent" || "$entry" == "$parent" ]]; then
                    covered=1
                    break
                fi
            elif entry_covers_bare_item "$entry" "$base" "$norm_dir"; then
                covered=1
                break
            fi
        done
        [[ "$covered" -eq 1 ]] || return 1
    done
    return 0
}

# Record an install entry whose destination could not be resolved,
# so the caller (the check-updates workflow) can flag it in the PR
# body instead of the sync silently passing over it. When the dir is
# merely undefined in Makefile.am, only report when at least one of
# the entry's files exists in the tree: a generated nodist file that
# is absent from the tarball is not evidence of a packaging gap.
report_unresolved() {
    local src=$1 am=$2 prefix=$3 primary=$4 dir_val=$5 items=$6
    local item base found=0
    if [[ -n "$dir_val" ]]; then
        found=1
    else
        for item in $items; do
            base="${item##*/}"
            if [[ -f "$(dirname "$am")/$item" || -f "$(dirname "$am")/${item}.in" \
               || -f "$(dirname "$am")/$base" || -f "$(dirname "$am")/${base}.in" ]]; then
                found=1
                break
            fi
        done
    fi
    [[ "$found" -eq 1 ]] || return 0
    [[ -n "${UNRESOLVED_FILE:-}" ]] || return 0
    # When the dir value is unknown entirely, the primary's own dir
    # variable name (${prefix}dir, e.g. luadir for lua_DATA) still
    # names the tree the entry belongs to; use it for the coverage
    # check so a version-glob entry in that tree can cover the item.
    if unresolved_items_covered "${dir_val:-${prefix}dir}" "$items"; then
        return 0
    fi
    printf '%s: %s_%s (install dir %s could not be mapped to an RPM path); %%files coverage not verified\n' \
        "${am#$src/}" "$prefix" "$primary" "${dir_val:-not defined in Makefile.am}" \
        >> "$UNRESOLVED_FILE"
    echo "WARNING: unresolved install dir for ${prefix}_${primary} in ${am#$src/}" >&2
}

# Resolve an autoconf variable (e.g. LIBFLUX_IDSET_VERSION_INFO) from
# configure.ac, expanding $COMPONENT references. Prints the resolved
# value, or nothing when it cannot be fully resolved.
resolve_ac_var() {
    local cac=$1 var=$2 val name cval
    [[ -f "$cac" ]] || return 0
    val=$(sed -n "s/^${var}=//p" "$cac" | tail -n1)
    [[ -n "$val" ]] || return 0
    for _ in 1 2 3 4 5; do
        [[ "$val" == *'$'* ]] || break
        if [[ "$val" =~ \$[{]?([A-Za-z_][A-Za-z0-9_]*)[}]? ]]; then
            name=${BASH_REMATCH[1]}
        else
            return 0
        fi
        cval=$(sed -n "s/^${name}=//p" "$cac" | tail -n1)
        [[ -n "$cval" ]] || return 0
        val=${val//\$\{$name\}/$cval}
        val=${val//\$$name/$cval}
    done
    [[ "$val" == *'$'* ]] && return 0
    echo "$val"
}

# For a top-level libtool library <base> (e.g. libflux-idset), print
# the versioned %files candidates derived from its -version-info in
# the same Makefile.am: libtool installs lib<base>.so.<current-age>
# and lib<base>.so.<current-age>.<age>.<revision> alongside the
# unversioned devel symlink.
emit_versioned_lib() {
    local src=$1 vars=$2 base=$3
    local stem ldflags vi cur rev age major
    stem=${base//[!A-Za-z0-9]/_}
    ldflags=$(echo "$vars" | sed -n "s/^${stem}_la_LDFLAGS[[:space:]]*=[[:space:]]*//p" | tail -n1)
    [[ -n "$ldflags" ]] || return 0
    vi=$(echo "$ldflags" | sed -n 's/.*-version-info[[:space:]][[:space:]]*\([^[:space:]]\+\).*/\1/p')
    [[ -n "$vi" ]] || return 0
    if [[ "$vi" == @*@ ]]; then
        vi=$(resolve_ac_var "$src/configure.ac" "${vi//@/}")
    fi
    if [[ ! "$vi" =~ ^([0-9]+):([0-9]+):([0-9]+)$ ]]; then
        echo "WARNING: could not resolve -version-info for ${base}; versioned library files may be missed" >&2
        return 0
    fi
    cur=${BASH_REMATCH[1]}
    rev=${BASH_REMATCH[2]}
    age=${BASH_REMATCH[3]}
    major=$((cur - age))
    printf '%s\t%s\n' "%{_libdir}/${base}.so.${major}" library
    printf '%s\t%s\n' "%{_libdir}/${base}.so.${major}.${age}.${rev}" library
}

# Collect "path<TAB>kind" candidates from an extracted source tree.
# kind is plugin|command|rc|unit|cron|manN — used for insertion + changelog.
discover_candidates() {
    local src=$1
    local am vars prefix dir_val item base dest section stripped

    while IFS= read -r -d '' am; do
        vars=$(flatten_continuations < "$am")

        # *_LTLIBRARIES that actually get installed (not noinst_/check_).
        while IFS= read -r line; do
            [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)_LTLIBRARIES[[:space:]]*=[[:space:]]*(.*)$ ]] || continue
            prefix="${BASH_REMATCH[1]}"
            case "$prefix" in
                noinst|check|EXTRA) continue ;;
            esac
            dir_val=$(echo "$vars" | sed -n "s/^${prefix}dir[[:space:]]*=[[:space:]]*//p" | tail -n1)
            if [[ -n "$dir_val" ]]; then
                dest=$(resolve_am_dir "$dir_val" "$src") || continue
                [[ -n "$dest" ]] || continue
            else
                # Automake built-in install dirs are never defined in
                # Makefile.am itself. There is no libdir line to
                # resolve, which is why top-level libraries used to be
                # skipped by this loop entirely.
                case "$prefix" in
                    lib) dest="%{_libdir}" ;;
                    libexec) dest="%{_libexecdir}" ;;
                    *) continue ;;
                esac
            fi
            for item in ${BASH_REMATCH[2]}; do
                [[ "$item" == *.la ]] || continue
                base="${item##*/}"
                base="${base%.la}"
                printf '%s\t%s\n' "${dest}/${base}.so" plugin
                # A library installed into the top-level libdir also
                # lands in versioned form in the main package; the
                # unversioned .so above is only the devel symlink.
                if [[ "$dest" == "%{_libdir}" ]]; then
                    emit_versioned_lib "$src" "$vars" "$base"
                fi
            done
        done <<< "$vars"

        # flux cmd scripts / programs.
        # Optional automake `dist_` prefix is not a capturing group so
        # BASH_REMATCH indices stay stable under `set -u`.
        while IFS= read -r line; do
            [[ "$line" =~ fluxcmd_(SCRIPTS|PROGRAMS)[[:space:]]*=[[:space:]]*(.*)$ ]] || continue
            for item in ${BASH_REMATCH[2]}; do
                [[ "$item" == *'$( '* ]] && continue
                base="${item##*/}"
                [[ -n "$base" && "$base" != *'$'* ]] || continue
                printf '%s\t%s\n' "%{_libexecdir}/flux/cmd/${base}" command
            done
        done <<< "$vars"

        # rc1 / rc3 hooks.
        while IFS= read -r line; do
            [[ "$line" =~ fluxrc([13])_SCRIPTS[[:space:]]*=[[:space:]]*(.*)$ ]] || continue
            section="${BASH_REMATCH[1]}"
            for item in ${BASH_REMATCH[2]}; do
                base="${item##*/}"
                [[ -n "$base" && "$base" != *'$'* ]] || continue
                printf '%s\t%s\n' "%{_sysconfdir}/flux/rc${section}.d/${base}" rc
            done
        done <<< "$vars"

        # systemd units (strip .in).
        while IFS= read -r line; do
            [[ "$line" =~ systemdsystemunit_DATA[[:space:]]*=[[:space:]]*(.*)$ ]] || continue
            for item in ${BASH_REMATCH[1]}; do
                base="${item##*/}"
                base="${base%.in}"
                [[ -n "$base" && "$base" != *'$'* ]] || continue
                printf '%s\t%s\n' "%{_unitdir}/${base}" unit
            done
        done <<< "$vars"

        # Generic prefix_SCRIPTS / prefix_DATA pairs. 0.89.0 replaced
        # flux/system/cron.d/kvs-backup.cron with
        # /etc/cron.daily/{50-flux-dump,51-flux-gc}, which is all this
        # loop used to emit; every other destination was dropped on
        # the floor, including 0.64.0's bash completion drop-in whose
        # dir resolves fine once @var@ and ${datadir} are expanded.
        # Now any resolvable destination is packaged, nobase_ entries
        # keep their relative path (automake installs those verbatim;
        # plain entries install under their basename), and entries
        # whose dir cannot be resolved are reported as unresolved
        # instead of passing silently.
        while IFS= read -r line; do
            stripped=$line
            nobase=0
            case "$stripped" in
                nobase_*) nobase=1 ;;
            esac
            stripped=${stripped#nobase_dist_}
            stripped=${stripped#nobase_nodist_}
            stripped=${stripped#nobase_}
            stripped=${stripped#nodist_}
            stripped=${stripped#dist_}
            [[ "$stripped" =~ ^([A-Za-z_][A-Za-z0-9_]*)_(SCRIPTS|DATA)[[:space:]]*=[[:space:]]*(.*)$ ]] || continue
            prefix="${BASH_REMATCH[1]}"
            primary="${BASH_REMATCH[2]}"
            items="${BASH_REMATCH[3]}"
            case "$prefix" in
                noinst|check|EXTRA|pkgconfig|bashcomp|fluxhelp|fluxnodocs|man) continue ;;
                fluxcmd|fluxrc1|fluxrc3|systemdsystemunit) continue ;;
            esac
            dir_val=$(echo "$vars" | sed -n "s/^${prefix}dir[[:space:]]*=[[:space:]]*//p" | tail -n1)
            if [[ -z "$dir_val" ]]; then
                # flux defines most of its *dir variables centrally
                # in configure.ac (plain assignment, AS_VAR_SET, or
                # adl_RECURSIVE_EVAL), not in each Makefile.am.
                dir_val=$(resolve_ac_subst "$src/configure.ac" "${prefix}dir")
            fi
            dest=""
            if [[ -n "$dir_val" ]]; then
                dest=$(resolve_am_dir "$dir_val" "$src") || dest=""
            else
                # Automake built-in dirs are never defined in
                # Makefile.am itself.
                case "$prefix" in
                    bin) dest="%{_bindir}" ;;
                    sbin) dest="%{_sbindir}" ;;
                    libexec) dest="%{_libexecdir}" ;;
                    etc) dest="%{_sysconfdir}" ;;
                    data) dest="%{_datadir}" ;;
                    doc) [[ -n "${SPEC_NAME:-}" ]] && dest="%{_docdir}/${SPEC_NAME}" ;;
                    pkgdata) [[ -n "${SPEC_NAME:-}" ]] && dest="%{_datadir}/${SPEC_NAME}" ;;
                    pkglib) [[ -n "${SPEC_NAME:-}" ]] && dest="%{_libdir}/${SPEC_NAME}" ;;
                    pkglibexec) [[ -n "${SPEC_NAME:-}" ]] && dest="%{_libexecdir}/${SPEC_NAME}" ;;
                    pkginclude) [[ -n "${SPEC_NAME:-}" ]] && dest="%{_includedir}/${SPEC_NAME}" ;;
                esac
            fi
            if [[ -z "$dest" ]]; then
                # Last resort: the standard flux *dir mappings in
                # resolve_am_dir ($(fluxmoddir), $(fluxdatadir), ...).
                dest=$(resolve_am_dir "\$(${prefix}dir)" "$src") || dest=""
            fi
            if [[ -z "$dest" ]]; then
                report_unresolved "$src" "$am" "$prefix" "$primary" "$dir_val" "$items"
                continue
            fi
            for item in $items; do
                [[ "$item" != *'$'* && "$item" != *'('* ]] || continue
                if [[ "$nobase" -eq 1 ]]; then
                    rel="$item"
                else
                    rel="${item##*/}"
                fi
                rel="${rel%.in}"
                [[ -n "$rel" ]] || continue
                if [[ "$dest" == *cron* ]]; then
                    kind=cron
                elif [[ "$dest" == *bash-completion* ]]; then
                    kind=bashcomp
                elif [[ "$primary" == "DATA" ]]; then
                    kind=data
                else
                    kind=script
                fi
                printf '%s\t%s\n' "${dest}/${rel}" "$kind"
            done
        done <<< "$vars"

        # pkg-config files (devel subpackage). The generic DATA loop
        # below skips the pkgconfig prefix, which is how
        # flux-resourcecount.pc slipped through in flux-core 0.91.0.
        while IFS= read -r line; do
            [[ "$line" =~ ^(dist_|nodist_)?pkgconfig_DATA[[:space:]]*=[[:space:]]*(.*)$ ]] || continue
            items=${BASH_REMATCH[2]}
            dir_val=$(echo "$vars" | sed -n "s/^pkgconfigdir[[:space:]]*=[[:space:]]*//p" | tail -n1)
            dest="%{_libdir}/pkgconfig"
            if [[ -n "$dir_val" ]]; then
                dest=$(resolve_am_dir "$dir_val" "$src") || continue
                [[ -n "$dest" ]] || continue
            fi
            for item in $items; do
                base="${item##*/}"
                base="${base%.in}"
                [[ "$base" == *.pc ]] || continue
                [[ "$base" != *'$'* ]] || continue
                printf '%s\t%s\n' "${dest}/${base}" pc
            done
        done <<< "$vars"

        # man page sections from automake variables (man_MANS, MAN5_FILES, ...).
        while IFS= read -r line; do
            [[ "$line" =~ (man_MANS|MAN[0-9]_FILES_PRIMARY|MAN[0-9]_FILES)[[:space:]]*=[[:space:]]*(.*)$ ]] || continue
            for item in ${BASH_REMATCH[2]}; do
                section=""
                if [[ "$item" =~ \.([0-9])$ ]]; then
                    section="${BASH_REMATCH[1]}"
                elif [[ "$item" =~ man([0-9])/ ]]; then
                    section="${BASH_REMATCH[1]}"
                fi
                [[ -n "$section" ]] || continue
                printf '%s\t%s\n' "%{_mandir}/man${section}/*.${section}*" "man${section}"
            done
        done <<< "$vars"
    done < <(find "$src" -name Makefile.am -print0)

    # Source-tree manN directories (covers cmake / sphinx layouts that
    # don't list every page in an automake variable we parsed).
    while IFS= read -r -d '' dir; do
        section="${dir##*/man}"
        [[ "$section" =~ ^[0-9]$ ]] || continue
        printf '%s\t%s\n' "%{_mandir}/man${section}/*.${section}*" "man${section}"
    done < <(find "$src" -type d -name 'man[0-9]' -print0)

    # CMake install destinations (flux-sched).
    if grep -q . < <(find "$src" -name CMakeLists.txt -print -quit); then
        while IFS= read -r -d '' cmake; do
            flatten_continuations < "$cmake" | grep -E 'install\s*\(' | while IFS= read -r line; do
                if [[ "$line" =~ DESTINATION[[:space:]]+[^[:space:]]*man([0-9]) ]]; then
                    printf '%s\t%s\n' "%{_mandir}/man${BASH_REMATCH[1]}/*.${BASH_REMATCH[1]}*" "man${BASH_REMATCH[1]}"
                fi
                if [[ "$line" =~ DESTINATION[[:space:]]+[^[:space:]]*flux/cmd ]] && \
                   [[ "$line" =~ (FILES|PROGRAMS|TARGETS)[[:space:]]+([^[:space:]]+) ]]; then
                    base="${BASH_REMATCH[2]##*/}"
                    [[ -n "$base" && "$base" != *'$'* && "$base" != *'{'* ]] || continue
                    printf '%s\t%s\n' "%{_libexecdir}/flux/cmd/${base}" command
                fi
                if [[ "$line" =~ DESTINATION[[:space:]]+[^[:space:]]*flux/modules ]] && \
                   [[ "$line" =~ (TARGETS|FILES)[[:space:]]+([^[:space:]]+) ]]; then
                    base="${BASH_REMATCH[2]##*/}"
                    [[ -n "$base" && "$base" != *'$'* && "$base" != *'{'* ]] || continue
                    printf '%s\t%s\n' "%{_libdir}/flux/modules/${base}.so" plugin
                fi
            done
        done < <(find "$src" -name CMakeLists.txt -print0)
    fi
}

# Strip %files decorations so we can compare paths.
# %dir lines are kept (they own everything underneath).
normalize_files_entry() {
    local line=$1
    # Drop comments
    line="${line%%#*}"
    # Drop leading RPM directives / attributes
    line=$(echo "$line" | sed -E \
        -e 's/^[[:space:]]+//' \
        -e 's/[[:space:]]+$//' \
        -e 's/^%dir[[:space:]]+//' \
        -e 's/^%ghost[[:space:]]+//' \
        -e 's/^%config(\([^)]*\))?[[:space:]]+//' \
        -e 's/^%attr\([^)]*\)[[:space:]]+//' \
        -e 's/^%verify\([^)]*\)[[:space:]]+//')
    echo "$line"
}

# Every path listed in any %files section (main + subpackages).
collect_spec_paths() {
    local spec=$1
    awk '
        BEGIN { in_files = 0 }
        /^%files([[:space:]]|$)/ { in_files = 1; next }
        /^%changelog/ { in_files = 0 }
        /^%(prep|build|install|check|pre|post|preun|postun|trigger|transfiletrigger|package|description|prep)/ {
            if ($0 !~ /^%files/) in_files = 0
        }
        in_files { print }
    ' "$spec"
}

# Return 0 if candidate is already owned by an existing %files entry.
# Reads the global spec_lines array — never stdin, so a caller can
# safely invoke this from inside a pipeline.
spec_covers() {
    local candidate=$1
    local raw entry
    for raw in "${spec_lines[@]}"; do
        [[ -z "$raw" || "$raw" =~ ^[[:space:]]*# ]] && continue
        case "$raw" in
            %license*|%doc*|%defattr*) continue ;;
        esac
        entry=$(normalize_files_entry "$raw")
        [[ -n "$entry" ]] || continue
        # Specs spell the main library and pkg-config file with the
        # %{name} macro (lib%{name}.so.2, pkgconfig/%{name}.pc).
        # Expand it, or those files look perpetually unpackaged and
        # get duplicated into %files on every run.
        if [[ -n "${SPEC_NAME:-}" ]]; then
            entry=${entry//%\{name\}/$SPEC_NAME}
        fi

        # Exact path
        [[ "$entry" == "$candidate" ]] && return 0
        # Directory ownership: listing a dir owns everything under it
        [[ "$candidate" == "$entry"/* ]] && return 0
        # Glob on the spec side (e.g. %{_mandir}/man1/*.1*).
        # The unquoted RHS is the point: bash [[ == ]] glob-matches.
        # shellcheck disable=SC2053
        if [[ "$candidate" == $entry ]]; then
            return 0
        fi
        # Two globs in the same directory (man5/* covers man5/*.5*)
        if [[ "$entry" == *"*"* && "$candidate" == *"*"* ]]; then
            [[ "${entry%/*}" == "${candidate%/*}" ]] && return 0
        fi
    done
    return 1
}

# Insert a new %files line next to related entries. Most kinds belong
# to the *main* package's %files section; pkg-config files belong to
# the devel subpackage's section when the spec has one, and fall back
# to the main section otherwise. The entry lands just after the first
# run of related lines in the target section, or at the end of that
# section when nothing related is there.
insert_files_entry() {
    local spec=$1
    local path=$2
    local kind=$3
    local tmp
    tmp=$(mktemp)

    awk -v path="$path" -v kind="$kind" '
        {
            lines[NR] = $0
            if ($0 ~ /^%files([[:space:]]|$)/) {
                nsec++
                if (kind == "pc" && $0 ~ /devel/) has_devel = 1
            }
        }
        END {
            target = (kind == "pc" && has_devel) ? "devel" : "main"
            if (kind == "plugin") {
                needle = "job-manager/plugins/|flux/modules/.*\\.so"
            } else if (kind == "command") {
                needle = "libexecdir\\}/flux/cmd/"
            } else if (kind ~ /^man[0-9]$/) {
                needle = "\\{_mandir\\}/"
            } else if (kind == "rc") {
                needle = "sysconfdir\\}/flux/rc"
            } else if (kind == "unit") {
                needle = "\\{_unitdir\\}/"
            } else if (kind == "cron") {
                needle = "cron"
            } else if (kind == "bashcomp") {
                needle = "bash-completion"
            } else if (kind == "library") {
                needle = "\\.so\\.[0-9]"
            } else if (kind == "pc") {
                needle = "pkgconfig"
            } else {
                needle = ""
            }

            # Span [start, end) of the target %files section.
            start = 0
            end = NR + 1
            cur = 0
            for (i = 1; i <= NR; i++) {
                if (lines[i] ~ /^%files([[:space:]]|$)/) {
                    cur++
                    if (start && i < end) end = i
                    if ((target == "main" && cur == 1) || \
                        (target == "devel" && lines[i] ~ /devel/)) {
                        start = i
                    }
                }
                if (start && lines[i] ~ /^%changelog/ && i < end) end = i
            }
            if (!start) {
                print "ERROR: could not find insertion point for " path > "/dev/stderr"
                exit 1
            }

            # After the first run of related lines, else section end.
            insert_at = end - 1
            in_run = 0
            for (i = start + 1; i < end; i++) {
                if (needle != "" && lines[i] ~ needle) {
                    in_run = 1
                    insert_at = i
                } else if (in_run) {
                    break
                }
            }
            for (i = 1; i <= NR; i++) {
                print lines[i]
                if (i == insert_at) print path
            }
        }
    ' "$spec" > "$tmp" || { rm -f "$tmp"; return 1; }
    mv "$tmp" "$spec"
}

# Remove every %files line whose normalized path equals $path, plus a
# following blank line if that would leave a double blank. Preceding
# comment-only blocks that sit immediately above the dropped line are
# kept — callers that drop a whole group (file + its %dir parents)
# handle comments by leaving a still-accurate section header.
drop_files_entry() {
    local spec=$1
    local path=$2
    local tmp
    tmp=$(mktemp)
    awk -v path="$path" '
        function norm(line,   s) {
            s = line
            sub(/#.*/, "", s)
            sub(/^[[:space:]]+/, "", s)
            sub(/[[:space:]]+$/, "", s)
            sub(/^%dir[[:space:]]+/, "", s)
            sub(/^%ghost[[:space:]]+/, "", s)
            sub(/^%config(\([^)]*\))?[[:space:]]+/, "", s)
            sub(/^%attr\([^)]*\)[[:space:]]+/, "", s)
            return s
        }
        {
            if (norm($0) == path) next
            print
        }
    ' "$spec" > "$tmp"
    mv "$tmp" "$spec"
}

# True if $base or $base.in exists anywhere in the source tree.
source_has_basename() {
    local src=$1 base=$2
    grep -q . < <(find "$src" \( -name "$base" -o -name "${base}.in" \) -print -quit)
}

# Drop exact %{_sysconfdir} paths that the new tarball no longer ships
# (0.89.0: kvs-backup.cron replaced by cron.daily scripts). Globs and
# %dir ownership lines are left alone here; empty %dir parents of a
# dropped file are pruned next.
drop_stale_sysconf() {
    local spec=$1 src=$2
    local raw entry base p
    local -a stale=()
    mapfile -t spec_lines < <(collect_spec_paths "$spec")
    for raw in "${spec_lines[@]}"; do
        [[ -z "$raw" || "$raw" =~ ^[[:space:]]*# ]] && continue
        case "$raw" in
            %license*|%doc*|%defattr*|%dir*) continue ;;
        esac
        [[ "$raw" == *"*"* ]] && continue
        entry=$(normalize_files_entry "$raw")
        [[ "$entry" == "%{_sysconfdir}"/* ]] || continue
        base="${entry##*/}"
        [[ -n "$base" ]] || continue
        if source_has_basename "$src" "$base"; then
            continue
        fi
        echo "Dropping stale %files entry: $entry"
        stale+=("$entry")
        echo "- Drop ${base} (no longer installed)" >> "$NOTES"
    done
    ((${#stale[@]})) || return 0
    for p in "${stale[@]}"; do
        drop_files_entry "$spec" "$p"
    done
    # Prune %dir parents that only existed to hold dropped files.
    for p in "${stale[@]}"; do
        prune_empty_dir_parents "$spec" "$p"
    done
}

# Walk up from a dropped file's directory and remove %dir lines that
# no longer have any remaining %files children.
prune_empty_dir_parents() {
    local spec=$1
    local dropped=$2
    local parent found raw entry
    parent="${dropped%/*}"
    while [[ "$parent" == "%{_sysconfdir}"* ]]; do
        found=0
        mapfile -t spec_lines < <(collect_spec_paths "$spec")
        for raw in "${spec_lines[@]}"; do
            [[ -z "$raw" || "$raw" =~ ^[[:space:]]*# ]] && continue
            case "$raw" in
                %license*|%doc*|%defattr*) continue ;;
            esac
            entry=$(normalize_files_entry "$raw")
            [[ -n "$entry" ]] || continue
            if [[ "$entry" == "$parent" && "$raw" != %dir* ]]; then
                found=1
                break
            fi
            if [[ "$entry" == "$parent"/* ]]; then
                found=1
                break
            fi
        done
        if [[ "$found" -eq 0 ]]; then
            echo "Dropping empty %dir: $parent"
            drop_files_entry "$spec" "$parent"
        else
            break
        fi
        parent="${parent%/*}"
    done
}

changelog_note() {
    local path=$1
    local kind=$2
    local name=${path##*/}
    case "$kind" in
        plugin)  echo "- Package ${name} (new upstream plugin)" ;;
        command) echo "- Package ${name} (new upstream command)" ;;
        rc)      echo "- Package ${name} rc hook" ;;
        unit)    echo "- Package ${name} systemd unit" ;;
        cron)    echo "- Package ${name} (cron.daily)" ;;
        bashcomp) echo "- Package ${name} (bash completion drop-in)" ;;
        data)    echo "- Package ${name} (new upstream data file)" ;;
        script)  echo "- Package ${name} (new upstream script)" ;;
        library) echo "- Package ${name%.so.*} (new upstream library)" ;;
        pc)      echo "- Package ${name} (pkg-config file)" ;;
        man*)    echo "- Package ${kind} pages" ;;
        *)       echo "- Package ${name}" ;;
    esac
}

# Fedora/RHEL rpmlint errors on cron.daily scripts without an explicit
# Requires: crontabs (missing-dependency-to-crontabs). Add it when the
# spec ships anything under a cron path and the preamble lacks it.
ensure_crontabs_requires() {
    local spec=$1 tmp
    if awk '
        /^%(description|package|prep|build|install|files)/ { exit }
        /^Requires:[[:space:]]+crontabs([[:space:]]|$)/ { found=1 }
        END { exit !found }
    ' "$spec"; then
        return 0
    fi
    if ! awk '
        /^%files([[:space:]]|$)/ { in_files=1; next }
        /^%changelog/ { in_files=0 }
        /^%(prep|build|install|check|package|description)/ {
            if ($0 !~ /^%files/) in_files=0
        }
        in_files && /cron/ { found=1 }
        END { exit !found }
    ' "$spec"; then
        return 0
    fi

    tmp=$(mktemp)
    awk '
        {
            lines[NR]=$0
            if (!past && /^Requires:/) last_req=NR
            if (/^%(description|package|prep|build|install|files)/) past=1
        }
        END {
            inserted=0
            if (last_req) {
                for (i=1; i<=NR; i++) {
                    print lines[i]
                    if (i==last_req && !inserted) {
                        print "Requires: crontabs"
                        inserted=1
                    }
                }
            } else {
                for (i=1; i<=NR; i++) {
                    if (!inserted && lines[i] ~ /^%(description|package|prep|build|install|files)/) {
                        print "Requires: crontabs"
                        print ""
                        inserted=1
                    }
                    print lines[i]
                }
            }
            if (!inserted) {
                print "ERROR: could not insert Requires: crontabs" > "/dev/stderr"
                exit 1
            }
        }
    ' "$spec" > "$tmp"
    mv "$tmp" "$spec"
    echo "Adding Requires: crontabs"
    echo "- Require crontabs for cron.daily scripts" >> "$NOTES"
}

# ---------------------------------------------------------------------------
# self-test: the 0.61.0-shaped gap (new plugin + new man section) and
# the 0.60.0-shaped gap (new command), plus directory/glob coverage.
# ---------------------------------------------------------------------------
self_test() {
    local tmp spec src notes
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' RETURN

    spec="$tmp/test.spec"
    src="$tmp/src"
    notes="$tmp/notes.txt"
    mkdir -p "$src/src/plugins" "$src/doc/man5" "$src/src/cmd"

    cat > "$src/src/plugins/Makefile.am" <<'EOF'
jobtapdir = \
  $(fluxlibdir)/job-manager/plugins/

jobtap_LTLIBRARIES = mf_priority.la resource_quotas.la
EOF
    cat > "$src/src/Makefile.am" <<'EOF'
dist_fluxcmd_SCRIPTS = \
	cmd/flux-account.py \
	cmd/flux-account-fairshare-emulate.py
EOF
    cat > "$src/doc/Makefile.am" <<'EOF'
MAN5_FILES_PRIMARY = \
	man5/flux-config-accounting.5
man_MANS = $(MAN1_FILES) $(MAN5_FILES)
EOF
    : > "$src/doc/man5/flux-config-accounting.rst"

    # Starting spec: one plugin, one command, man1 only — the 0.60.0
    # packaged set before the 0.61.0 artifacts existed.
    cat > "$spec" <<'EOF'
Name: test
%files
%{_libdir}/flux/job-manager/plugins/mf_priority.so
%{_libexecdir}/flux/cmd/flux-account.py
%{_mandir}/man1/*.1*
%changelog
* Wed Sep 02 2026 test - 1-1
- initial
EOF

    "$0" "$spec" "$src" "$notes"

    grep -q '%{_libdir}/flux/job-manager/plugins/resource_quotas.so' "$spec" \
        || { echo "FAIL: plugin not added" >&2; return 1; }
    grep -q '%{_libexecdir}/flux/cmd/flux-account-fairshare-emulate.py' "$spec" \
        || { echo "FAIL: command not added" >&2; return 1; }
    grep -q '%{_mandir}/man5/\*\.5\*' "$spec" \
        || { echo "FAIL: man5 glob not added" >&2; return 1; }
    grep -q 'resource_quotas.so (new upstream plugin)' "$notes" \
        || { echo "FAIL: plugin changelog note missing" >&2; return 1; }

    # Idempotent.
    "$0" "$spec" "$src" "$notes"
    [[ ! -s "$notes" ]] || { echo "FAIL: second run was not a no-op" >&2; return 1; }

    # Directory ownership covers a new plugin.
    cat > "$spec" <<'EOF'
Name: test
%files
%{_libdir}/flux/job-manager
%{_libexecdir}/flux
%{_mandir}/man1/*.1*
%{_mandir}/man5/*.5*
%changelog
* Wed Sep 02 2026 test - 1-1
- initial
EOF
    "$0" "$spec" "$src" "$notes"
    [[ ! -s "$notes" ]] || { echo "FAIL: directory ownership not honored" >&2; return 1; }

    # 0.89.0-shaped gap: cron.daily scripts replace kvs-backup.cron,
    # and the now-empty cron.d / flux/system %dir lines go with it.
    mkdir -p "$src/etc/cron.daily"
    echo '#!/bin/sh' > "$src/etc/cron.daily/50-flux-dump"
    echo '#!/bin/sh' > "$src/etc/cron.daily/51-flux-gc"
    echo 'initrc' > "$src/etc/initrc.lua"
    cat > "$src/etc/Makefile.am" <<'EOF'
etc_DATA = initrc.lua
crondailydir = $(sysconfdir)/cron.daily
dist_crondaily_SCRIPTS = cron.daily/50-flux-dump cron.daily/51-flux-gc
EOF
    cat > "$spec" <<'EOF'
Name: test
%files
%{_libdir}/flux/job-manager
%{_libexecdir}/flux
%{_mandir}/man1/*.1*
%{_mandir}/man5/*.5*
%dir %{_sysconfdir}/flux
%dir %{_sysconfdir}/flux/system
%dir %{_sysconfdir}/flux/system/cron.d
%{_sysconfdir}/flux/system/cron.d/kvs-backup.cron
%{_sysconfdir}/flux/initrc.lua
%changelog
* Wed Sep 02 2026 test - 1-1
- initial
EOF
    "$0" "$spec" "$src" "$notes"
    grep -q '%{_sysconfdir}/cron.daily/50-flux-dump' "$spec" \
        || { echo "FAIL: 50-flux-dump not packaged" >&2; return 1; }
    grep -q '%{_sysconfdir}/cron.daily/51-flux-gc' "$spec" \
        || { echo "FAIL: 51-flux-gc not packaged" >&2; return 1; }
    grep -q 'kvs-backup.cron' "$spec" \
        && { echo "FAIL: stale kvs-backup.cron still listed" >&2; return 1; }
    grep -q 'flux/system/cron.d' "$spec" \
        && { echo "FAIL: empty cron.d dir still listed" >&2; return 1; }
    grep -E -q '%dir %\{_sysconfdir\}/flux/system$' "$spec" \
        && { echo "FAIL: empty flux/system dir still listed" >&2; return 1; }
    grep -E -q '%dir %\{_sysconfdir\}/flux$' "$spec" \
        || { echo "FAIL: flux sysconf dir should remain" >&2; return 1; }
    grep -q '%{_sysconfdir}/flux/initrc.lua' "$spec" \
        || { echo "FAIL: initrc.lua should remain" >&2; return 1; }
    grep -q -- '- Package 50-flux-dump (cron.daily)' "$notes" \
        || { echo "FAIL: cron.daily note missing" >&2; return 1; }
    grep -q -- '- Drop kvs-backup.cron (no longer installed)' "$notes" \
        || { echo "FAIL: drop note missing" >&2; return 1; }
    grep -qE '^Requires:[[:space:]]+crontabs$' "$spec" \
        || { echo "FAIL: Requires: crontabs not added" >&2; return 1; }
    grep -q -- '- Require crontabs for cron.daily scripts' "$notes" \
        || { echo "FAIL: crontabs require note missing" >&2; return 1; }

    # Idempotent after the swap.
    "$0" "$spec" "$src" "$notes"
    [[ ! -s "$notes" ]] || { echo "FAIL: cron swap second run was not a no-op" >&2; return 1; }

    # 0.91.0-shaped gap: a new top-level library split out upstream
    # (libbar, version-info 3:1:2, so .so.1 and .so.1.2.1) plus a new
    # pkg-config file. The devel %{_libdir}/*.so glob must not hide
    # the versioned library files, versioned files belong to the main
    # package, and the .pc file belongs to %files devel.
    local src2="$tmp/src2" spec2="$tmp/test2.spec" notes2="$tmp/notes2.txt"
    mkdir -p "$src2/src/common" "$src2/etc"
    cat > "$src2/src/common/Makefile.am" <<'EOF'
lib_LTLIBRARIES = libfoo.la libbar.la
libbar_la_LDFLAGS = \
	-version-info @LIBBAR_VERSION_INFO@
EOF
    cat > "$src2/configure.ac" <<'EOF'
LIBBAR_CURRENT=3
LIBBAR_REVISION=1
LIBBAR_AGE=2
LIBBAR_VERSION_INFO=$LIBBAR_CURRENT:$LIBBAR_REVISION:$LIBBAR_AGE
EOF
    cat > "$src2/etc/Makefile.am" <<'EOF'
pkgconfig_DATA = foo.pc bar.pc
EOF
    cat > "$spec2" <<'EOF'
Name: foo
%files
%{_libdir}/lib%{name}.so.1
%{_libdir}/lib%{name}.so.1.0.0
%files devel
%{_libdir}/*.so
%{_libdir}/pkgconfig/%{name}.pc
%changelog
* Wed Sep 02 2026 test - 1-1
- initial
EOF
    "$0" "$spec2" "$src2" "$notes2"
    awk '/^%files devel/{devel=1} !devel && /libbar\.so\.1$/{a=1} !devel && /libbar\.so\.1\.2\.1$/{b=1} devel && /pkgconfig\/bar\.pc$/{c=1} END{exit !(a&&b&&c)}' "$spec2" \
        || { echo "FAIL: 0.91-shaped library/pc placement wrong" >&2; return 1; }
    grep -q -- '- Package libbar (new upstream library)' "$notes2" \
        || { echo "FAIL: library changelog note missing" >&2; return 1; }
    [[ $(grep -c -- '- Package libbar (new upstream library)' "$notes2") -eq 1 ]] \
        || { echo "FAIL: library changelog note duplicated" >&2; return 1; }
    grep -q -- '- Package bar.pc (pkg-config file)' "$notes2" \
        || { echo "FAIL: pkg-config changelog note missing" >&2; return 1; }
    # The %{name} forms already package libfoo and foo.pc; neither may
    # be duplicated into %files under its literal name.
    grep -q 'pkgconfig/foo\.pc' "$spec2" \
        && { echo "FAIL: foo.pc duplicated despite %{name} entry" >&2; return 1; }
    grep -q '%{_libdir}/libfoo\.so\.1$' "$spec2" \
        && { echo "FAIL: libfoo.so.1 duplicated despite %{name} entry" >&2; return 1; }

    # Idempotent.
    "$0" "$spec2" "$src2" "$notes2"
    [[ ! -s "$notes2" ]] || { echo "FAIL: 0.91-shaped second run was not a no-op" >&2; return 1; }

    # 0.64.0-shaped gap: a new bash completion drop-in whose install
    # dir is an autoconf substitution (@fluxbashcompletiondir@) with
    # the real value only in configure.ac's AC_ARG_WITH default.
    local src3="$tmp/src3" spec3="$tmp/test3.spec" notes3="$tmp/notes3.txt" unres3="$tmp/unres3.txt"
    mkdir -p "$src3/etc/bash-completion"
    : > "$src3/etc/bash-completion/account"
    cat > "$src3/etc/Makefile.am" <<'EOF'
fluxbashcompletiondir = @fluxbashcompletiondir@
dist_fluxbashcompletion_DATA = bash-completion/account
EOF
    cat > "$src3/configure.ac" <<'EOF'
AC_ARG_WITH([fluxbashcompletiondir],
    [AS_HELP_STRING([--with-fluxbashcompletiondir=DIR],
        [Directory for flux bash completion drop-ins])],
    [fluxbashcompletiondir=$withval],
    [fluxbashcompletiondir='${datadir}/flux/bash-completion'])
AC_SUBST(fluxbashcompletiondir)
EOF
    cat > "$spec3" <<'EOF'
Name: test3
%files
%{_libdir}/flux/job-manager/plugins/mf_priority.so
%changelog
* Wed Sep 02 2026 test - 1-1
- initial
EOF
    "$0" "$spec3" "$src3" "$notes3" "$unres3"
    grep -q '%{_datadir}/flux/bash-completion/account' "$spec3" \
        || { echo "FAIL: bash completion drop-in not packaged" >&2; return 1; }
    grep -q -- '- Package account (bash completion drop-in)' "$notes3" \
        || { echo "FAIL: bash completion changelog note missing" >&2; return 1; }
    [[ ! -s "$unres3" ]] \
        || { echo "FAIL: resolved bash completion entry reported unresolved" >&2; return 1; }

    # Idempotent.
    "$0" "$spec3" "$src3" "$notes3" "$unres3"
    [[ ! -s "$notes3" ]] || { echo "FAIL: bash completion second run was not a no-op" >&2; return 1; }

    # An install dir that cannot be mapped at all (@var@ with no
    # configure.ac value) is reported as unresolved and NOT packaged,
    # instead of being silently dropped like 0.64.0's was.
    mkdir -p "$src3/whatsit"
    : > "$src3/whatsit/thing.conf"
    cat > "$src3/whatsit/Makefile.am" <<'EOF'
whatsitdir = @whatsitdir@
dist_whatsit_DATA = thing.conf
EOF
    "$0" "$spec3" "$src3" "$notes3" "$unres3"
    grep -q 'whatsit_DATA' "$unres3" \
        || { echo "FAIL: unresolvable entry not reported" >&2; return 1; }
    grep -q 'thing.conf' "$spec3" \
        && { echo "FAIL: unresolvable entry was packaged" >&2; return 1; }

    # Unresolved but covered: lua_DATA whose $(luadir) cannot be
    # resolved (the version-dependent lua tree). The spec covers it
    # with version-glob entries, so nothing is packaged and nothing
    # is reported.
    local src4="$tmp/src4" spec4="$tmp/test4.spec" notes4="$tmp/notes4.txt" unres4="$tmp/unres4.txt"
    mkdir -p "$src4/Test"
    : > "$src4/fluxometer.lua"
    : > "$src4/foo.lua"
    : > "$src4/Test/Builder.lua"
    : > "$src4/Test/More.lua"
    cat > "$src4/Makefile.am" <<'EOF'
luadir = @luadir@
dist_lua_DATA = fluxometer.lua
fluxluadir = @luadir@/flux
dist_fluxlua_DATA = foo.lua
fluxometerdir = @luadir@/fluxometer
nobase_dist_fluxometer_DATA = Test/Builder.lua Test/More.lua
EOF
    cat > "$spec4" <<'EOF'
Name: test4
%files
%{_datadir}/lua/*/fluxometer.lua
%{_datadir}/lua/*/flux
%{_datadir}/lua/*/fluxometer
%changelog
* Wed Sep 02 2026 test - 1-1
- initial
EOF
    "$0" "$spec4" "$src4" "$notes4" "$unres4"
    [[ ! -s "$unres4" ]] \
        || { echo "FAIL: covered lua entry reported unresolved" >&2; return 1; }
    [[ ! -s "$notes4" ]] \
        || { echo "FAIL: covered lua entry changed the spec" >&2; return 1; }

    # Same lua coverage when the dir variable is not defined in the
    # Makefile.am at all (the t/ shape: luadir comes from configure
    # macros the sync cannot see). The primary's own name still
    # identifies the tree, so the version-glob entry covers it.
    local src6="$tmp/src6" spec6="$tmp/test6.spec" notes6="$tmp/notes6.txt" unres6="$tmp/unres6.txt"
    mkdir -p "$src6"
    : > "$src6/fluxometer.lua"
    cat > "$src6/Makefile.am" <<'EOF'
lua_DATA = fluxometer.lua
EOF
    cat > "$spec6" <<'EOF'
Name: test6
%files
%{_datadir}/lua/*/fluxometer.lua
%changelog
* Wed Sep 02 2026 test - 1-1
- initial
EOF
    "$0" "$spec6" "$src6" "$notes6" "$unres6"
    [[ ! -s "$unres6" ]] \
        || { echo "FAIL: undefined-dir lua entry reported unresolved" >&2; return 1; }
    [[ ! -s "$notes6" ]] \
        || { echo "FAIL: undefined-dir lua entry changed the spec" >&2; return 1; }

    # A same-named file packaged in a different directory must NOT
    # silence an unresolved entry: the account file below lives in
    # the flux libdir, while the unresolved entry installs its own
    # account file to a directory the sync cannot map.
    local src5="$tmp/src5" spec5="$tmp/test5.spec" notes5="$tmp/notes5.txt" unres5="$tmp/unres5.txt"
    mkdir -p "$src5"
    : > "$src5/account"
    cat > "$src5/Makefile.am" <<'EOF'
otherdir = @otherdir@
dist_other_DATA = account
EOF
    cat > "$spec5" <<'EOF'
Name: test5
%files
%{_libdir}/flux/account
%changelog
* Wed Sep 02 2026 test - 1-1
- initial
EOF
    "$0" "$spec5" "$src5" "$notes5" "$unres5"
    grep -q 'other_DATA' "$unres5" \
        || { echo "FAIL: same-basename entry falsely counted as coverage" >&2; return 1; }

    # flux-security shape: the install dir is defined only in
    # configure.ac via an unbracketed AS_VAR_SET. It must resolve
    # and package the file at the real destination, not fall back
    # to an unresolved report.
    local src7="$tmp/src7" spec7="$tmp/test7.spec" notes7="$tmp/notes7.txt" unres7="$tmp/unres7.txt"
    mkdir -p "$src7/etc"
    : > "$src7/etc/sign.toml"
    cat > "$src7/etc/Makefile.am" <<'EOF'
dist_fluxsecuritycf_DATA = sign.toml
EOF
    cat > "$src7/configure.ac" <<'EOF'
AS_VAR_SET(fluxsecuritycfdir, $sysconfdir/flux/security/conf.d)
AC_SUBST(fluxsecuritycfdir)
EOF
    cat > "$spec7" <<'EOF'
Name: test7
%files
%{_libdir}/libflux-security.so.1
%changelog
* Wed Sep 02 2026 test - 1-1
- initial
EOF
    "$0" "$spec7" "$src7" "$notes7" "$unres7"
    grep -q '%{_sysconfdir}/flux/security/conf.d/sign.toml' "$spec7" \
        || { echo "FAIL: AS_VAR_SET dir not resolved / sign.toml not packaged" >&2; return 1; }
    [[ ! -s "$unres7" ]] \
        || { echo "FAIL: AS_VAR_SET entry reported unresolved" >&2; return 1; }

    echo "self-test passed"
}

# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------
[[ ${1:-} == "-h" || ${1:-} == "--help" ]] && usage
[[ ${1:-} == "--self-test" ]] && { self_test; exit $?; }
[[ $# -ge 2 ]] || usage

SPEC=$1
SRC=$2
NOTES=${3:-/tmp/added_files.txt}
UNRESOLVED_FILE=${4:-/tmp/unresolved_files.txt}
SPEC_NAME=$(sed -n 's/^Name:[[:space:]]*//p' "$SPEC" | head -n1)

[[ -f "$SPEC" ]] || { echo "ERROR: spec not found: $SPEC" >&2; exit 1; }
[[ -d "$SRC" ]] || { echo "ERROR: source tree not found: $SRC" >&2; exit 1; }

: > "$NOTES"
: > "$UNRESOLVED_FILE"

mapfile -t spec_lines < <(collect_spec_paths "$SPEC")

# Deduplicate candidates (man sections especially show up many times).
declare -A seen=()
added=0

while IFS=$'\t' read -r path kind; do
    [[ -n "$path" ]] || continue
    [[ -z "${seen[$path]:-}" ]] || continue
    seen[$path]=1

    if spec_covers "$path"; then
        echo "Already packaged: $path"
        continue
    fi

    echo "Adding to %files: $path ($kind)"
    insert_files_entry "$SPEC" "$path" "$kind"
    note=$(changelog_note "$path" "$kind")
    grep -qxF -e "$note" "$NOTES" || echo "$note" >> "$NOTES"
    added=$((added + 1))

    # Re-read %files so a just-added man5 glob covers later man5 hits.
    mapfile -t spec_lines < <(collect_spec_paths "$SPEC")
done < <(discover_candidates "$SRC" | sort -u)

drop_stale_sysconf "$SPEC" "$SRC"
dropped=$(grep -c '^- Drop ' "$NOTES" || true)
ensure_crontabs_requires "$SPEC"
required=$(grep -c '^- Require crontabs' "$NOTES" || true)

if [[ "$added" -eq 0 && "$dropped" -eq 0 && "$required" -eq 0 ]]; then
    echo "No %files changes needed"
else
    echo "Added ${added} %files entr$( [[ "$added" -eq 1 ]] && echo y || echo ies ), dropped ${dropped} stale"
    echo "Changelog notes:"
    cat "$NOTES"
fi

if [[ -s "$UNRESOLVED_FILE" ]]; then
    echo "WARNING: install entries below could not be mapped to an RPM path; %files coverage is NOT fully verified:"
    cat "$UNRESOLVED_FILE"
fi
