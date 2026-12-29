#!/usr/bin/env bash
# modules/sec-fleet/lib/fleet-analyze.sh
# Language rules, version extraction, Python stdlib/3rd-party classification,
# hygiene risk rules, and OSV.dev CVE lookups for `rigz sec fleet`.

# shellcheck disable=SC2034  # the lang_* settings are read by fleet.sh, which sources this file
configure_lang_filter() {
    lang_file_regex=""
    lang_code_regex=""
    lang_exclude_ext=""

    [[ -z "$lang_filter" ]] && return 0

    case "$lang_filter" in
        py|python)
            lang_filter="python"
            lang_file_regex='(^|/)(pyproject\.toml|requirements[^/]*\.txt|Pipfile(\.lock)?|poetry\.lock|uv\.lock|setup\.(py|cfg)|\.python-version|tox\.ini)$|\.py$'
            lang_code_regex='(^|[^a-zA-Z0-9_-])(python3?(\.[0-9]+)?([[:space:]]|:|$)|pip3?[[:space:]]|pipenv|poetry[[:space:]]|pytest|uvicorn|gunicorn|uv[[:space:]]+(run|sync|pip|tool|venv|lock|init|add)|check[[:space:]]+uv([[:space:]]|$)|astral\.sh/uv)'
            lang_exclude_ext=':!*.py :!*.js :!*.mjs :!*.cjs :!*.ts :!*.tsx :!*.css :!*.scss :!*.html :!*.go :!*.tf'
            ;;
        js|ts|node)
            lang_filter="node"
            lang_file_regex='(^|/)(package\.json|package-lock\.json|pnpm-lock\.yaml|yarn\.lock|\.nvmrc)$|\.(m?js|cjs|tsx?)$'
            lang_code_regex='(^|[^a-zA-Z0-9_])(node|npm|npx|pnpm|yarn|nvm)([^a-zA-Z0-9_]|$)'
            lang_exclude_ext=':!*.js :!*.ts :!*.tsx :!*.mjs :!*.cjs'
            ;;
        go|golang)
            lang_filter="go"
            lang_file_regex='(^|/)(go\.mod|go\.sum)$|\.go$'
            lang_code_regex='(^|[^a-zA-Z0-9_])(golang|go[0-9]+\.[0-9]+)([^a-zA-Z0-9_]|$)'
            lang_exclude_ext=':!*.go'
            ;;
        java|jvm|gradle|maven)
            lang_filter="java"
            lang_file_regex='(^|/)(pom\.xml|build\.gradle(\.kts)?|gradlew)$|\.(java|kt)$'
            lang_code_regex='(^|[^a-zA-Z0-9_])(java|javac|mvn|gradle|temurin|openjdk)([^a-zA-Z0-9_]|$)'
            lang_exclude_ext=':!*.java :!*.kt'
            ;;
        rs|rust|cargo)
            lang_filter="rust"
            lang_file_regex='(^|/)(Cargo\.toml|Cargo\.lock)$|\.rs$'
            lang_code_regex='(^|[^a-zA-Z0-9_])(cargo|rustc|rustup)([^a-zA-Z0-9_]|$)'
            lang_exclude_ext=':!*.rs'
            ;;
        tf|terraform)
            lang_filter="terraform"
            lang_file_regex='\.(tf|tfvars)$|(^|/)\.terraform\.lock\.hcl$'
            lang_code_regex='(^|[^a-zA-Z0-9_])(terraform|tofu|terragrunt)([^a-zA-Z0-9_]|$)'
            lang_exclude_ext=':!*.tf :!*.tfvars'
            ;;
        docker|container)
            lang_filter="docker"
            lang_file_regex='(^|/)([Dd]ockerfile[^/]*|docker-compose[^/]*\.ya?ml|Containerfile)$'
            lang_code_regex='(^|[^a-zA-Z0-9_])(docker|buildx|podman)([^a-zA-Z0-9_]|$)'
            ;;
        *)
            echo "❌ Unsupported --lang '$lang_filter' (expected: python|node|go|java|rust|terraform|docker)" >&2
            exit 1
            ;;
    esac
}

classify_tier() {
    local files="$1" refs="$2"
    if [[ -z "$files" && -z "$refs" ]]; then
        printf 'none'
        return
    fi
    # Here-strings, not printf | grep -q: on a large file list grep -q exits at the first match,
    # printf hits a broken pipe, and pipefail turns the match into a miss.
    if grep -qE '(^|/)(pyproject\.toml|requirements[^/]*\.txt|Pipfile|poetry\.lock|uv\.lock|setup\.(py|cfg)|package\.json|go\.mod|pom\.xml|build\.gradle|Cargo\.toml)$' <<<"$files"; then
        printf 'service-or-pkg'
        return
    fi
    if grep -qE '(^\.github/workflows|^\.gitlab-ci|[Dd]ockerfile|Containerfile)' <<<"$refs"; then
        printf 'ci-or-container'
        return
    fi
    if [[ -n "$files" ]]; then
        printf 'helper-script'
        return
    fi
    if awk '!/^\.tool-versions:/ && /./ { found = 1 } END { exit !found }' <<<"$refs"; then
        printf 'inline-script'
        return
    fi
    printf 'toolchain-pin'
}

ver_cmp() {
    awk -v a="$1" -v b="$2" 'BEGIN {
        gsub(/^[^0-9]*/, "", a); gsub(/[^0-9.].*$/, "", a);
        gsub(/^[^0-9]*/, "", b); gsub(/[^0-9.].*$/, "", b);
        na = split(a, pa, ".");
        nb = split(b, pb, ".");
        n = (na > nb ? na : nb);
        for (i = 1; i <= n; i++) {
            va = (i <= na && pa[i] != "" ? pa[i] + 0 : 0);
            vb = (i <= nb && pb[i] != "" ? pb[i] + 0 : 0);
            if (va < vb) { print -1; exit }
            if (va > vb) { print 1; exit }
        }
        print 0
    }'
}

is_py_stdlib() {
    case "$1" in
        __future__|_thread|abc|argparse|array|ast|asyncio|atexit|base64|bdb|binascii|bisect|builtins|bz2|\
        calendar|cmath|cmd|code|codecs|codeop|collections|colorsys|compileall|concurrent|configparser|\
        contextlib|contextvars|copy|copyreg|cProfile|csv|ctypes|curses|dataclasses|datetime|dbm|decimal|\
        difflib|dis|doctest|email|encodings|ensurepip|enum|errno|faulthandler|fcntl|filecmp|fileinput|\
        fnmatch|fractions|ftplib|functools|gc|getopt|getpass|gettext|glob|graphlib|grp|gzip|hashlib|\
        heapq|hmac|html|http|idlelib|imaplib|importlib|inspect|io|ipaddress|itertools|json|keyword|\
        linecache|locale|logging|lzma|mailbox|marshal|math|mimetypes|mmap|modulefinder|multiprocessing|\
        netrc|numbers|operator|optparse|os|pathlib|pdb|pickle|pickletools|pkgutil|platform|plistlib|\
        poplib|posix|pprint|profile|pstats|pty|pwd|py_compile|pyclbr|pydoc|queue|quopri|random|re|\
        readline|reprlib|resource|rlcompleter|runpy|sched|secrets|select|selectors|shelve|shlex|shutil|\
        signal|site|smtplib|socket|socketserver|sqlite3|ssl|stat|statistics|string|stringprep|struct|\
        subprocess|symtable|sys|sysconfig|syslog|tabnanny|tarfile|tempfile|termios|test|textwrap|\
        threading|time|timeit|tkinter|token|tokenize|tomllib|trace|traceback|tracemalloc|tty|turtle|\
        turtledemo|types|typing|unicodedata|unittest|urllib|uuid|venv|warnings|wave|weakref|webbrowser|\
        winreg|winsound|wsgiref|xml|xmlrpc|zipapp|zipfile|zipimport|zlib|zoneinfo)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

extract_py_imports() {
    local repo_dir="$1" files="$2"
    local py_files
    py_files="$(printf '%s\n' "$files" | grep -E '\.py$' || true)"
    [[ -z "$py_files" ]] && return 0

    local imports=""
    while IFS= read -r f; do
        [[ -z "$f" || ! -f "$repo_dir/$f" ]] && continue
        local mods
        mods="$(awk '
            /^[[:space:]]*import[[:space:]]+[a-zA-Z0-9_]+/ {
                sub(/^[[:space:]]*import[[:space:]]+/, "");
                sub(/[[:space:],;].*/, "");
                sub(/\..*/, "");
                print $1
            }
            /^[[:space:]]*from[[:space:]]+[a-zA-Z0-9_]+[[:space:]]+import/ {
                sub(/^[[:space:]]*from[[:space:]]+/, "");
                sub(/[[:space:]].*/, "");
                sub(/\..*/, "");
                print $1
            }
        ' "$repo_dir/$f" 2>/dev/null || true)"
        imports+="$mods"$'\n'
    done <<< "$py_files"

    printf '%s' "$imports" | sed '/^$/d' | sort -u | tr '\n' ',' | sed 's/,$//'
}

extract_py_third_party() {
    local files="$1" imports_csv="$2"
    [[ -z "$imports_csv" ]] && return 0

    local local_mods=""
    while IFS= read -r f; do
        [[ -z "$f" ]] && continue
        if [[ "$f" == *.py ]]; then
            local base
            base="$(basename "$f" .py)"
            local_mods+=":$base:"
        fi
    done <<< "$files"

    local third_party=""
    local IFS=','
    for mod in $imports_csv; do
        [[ -z "$mod" ]] && continue
        if is_py_stdlib "$mod"; then
            continue
        fi
        if [[ "$local_mods" == *":$mod:"* ]]; then
            continue
        fi
        third_party+="${third_party:+,}$mod"
    done
    printf '%s' "$third_party"
}

detect_fleet_max_version() {
    local root="$1" d_regex="$2" lang="$3"
    [[ -z "$lang" ]] && return 0
    local tool_key=""
    case "$lang" in
        python) tool_key="python" ;;
        node)   tool_key="(nodejs|node)" ;;
        go)     tool_key="golang" ;;
        java)   tool_key="java" ;;
        rust)   tool_key="rust" ;;
        terraform) tool_key="terraform" ;;
        *) return 0 ;;
    esac

    local max_v=""
    for gd in "$root"/*/.git; do
        [[ -e "$gd" ]] || continue
        local rdir
        rdir="$(dirname "$gd")"
        if [[ -n "$d_regex" ]]; then
            local rurl
            rurl="$(git -C "$rdir" config --get remote.origin.url 2>/dev/null || true)"
            grep -qE "$d_regex" <<<"$rurl" || continue
        fi
        if [[ -f "$rdir/.tool-versions" ]]; then
            local v
            v="$(awk -v pat="^${tool_key}[[:space:]]+" '$0 ~ pat { print $2; exit }' "$rdir/.tool-versions" 2>/dev/null || true)"
            if [[ -n "$v" && "$v" =~ ^[0-9]+\.[0-9]+ ]]; then
                if [[ -z "$max_v" || "$(ver_cmp "$v" "$max_v")" == "1" ]]; then
                    max_v="$v"
                fi
            fi
        fi
    done
    printf '%s' "$max_v"
}

# shellcheck disable=SC2034  # VERSIONS_OUT and RISKS_OUT are read by fleet.sh, which sources this file
extract_versions_and_risks() {
    local repo_dir="$1" lang="$2" files="$3" refs="$4" third_party="$5" fleet_max="$6"
    VERSIONS_OUT=""
    RISKS_OUT=""
    [[ -z "$lang" ]] && return 0

    local has_pin=false
    local versions_list=""
    local risks_list=""

    if [[ "$lang" == "python" ]]; then
        if [[ -f "$repo_dir/.tool-versions" ]]; then
            local tv
            tv="$(awk '/^python[[:space:]]+/ { print $2; exit }' "$repo_dir/.tool-versions" 2>/dev/null || true)"
            if [[ -n "$tv" ]]; then
                has_pin=true
                versions_list+=".tool-versions:$tv"$'\n'
                if [[ "$(ver_cmp "$tv" "3.11.0")" == "-1" ]]; then
                    risks_list+="eol-version (.tool-versions pins Python $tv <= 3.10 EOL)"$'\n'
                elif [[ "$(ver_cmp "$tv" "3.14.0")" == "-1" ]]; then
                    risks_list+="outdated-branch (.tool-versions pins Python $tv < 3.14)"$'\n'
                elif [[ -n "$fleet_max" && "$(ver_cmp "$tv" "$fleet_max")" == "-1" ]]; then
                    risks_list+="version-drift (.tool-versions $tv lags fleet max $fleet_max)"$'\n'
                fi
            fi
        fi

        if [[ -f "$repo_dir/.python-version" ]]; then
            local pv
            pv="$(head -n 1 "$repo_dir/.python-version" 2>/dev/null | tr -d '[:space:]' || true)"
            if [[ -n "$pv" ]]; then
                has_pin=true
                versions_list+=".python-version:$pv"$'\n'
                if [[ "$(ver_cmp "$pv" "3.11.0")" == "-1" ]]; then
                    risks_list+="eol-version (.python-version pins Python $pv <= 3.10 EOL)"$'\n'
                elif [[ -n "$fleet_max" && "$(ver_cmp "$pv" "$fleet_max")" == "-1" ]]; then
                    risks_list+="version-drift (.python-version $pv lags fleet max $fleet_max)"$'\n'
                fi
            fi
        fi

        if [[ -f "$repo_dir/pyproject.toml" ]]; then
            local req_py
            req_py="$(sed -nE 's/^[[:space:]]*requires-python[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$repo_dir/pyproject.toml" 2>/dev/null | head -n 1 || true)"
            if [[ -n "$req_py" ]]; then
                has_pin=true
                versions_list+="pyproject.toml:$req_py"$'\n'
            fi
        fi

        if [[ -n "$refs" ]]; then
            while IFS= read -r rline; do
                [[ -z "$rline" ]] && continue
                local rfile="${rline%%:*}"
                if [[ "$rline" =~ (image:[[:space:]]*|FROM[[:space:]]+)[\'\"]?(python:[^\'\"[:space:]]+) ]]; then
                    local img="${BASH_REMATCH[2]}"
                    local img_tag="${img#python:}"
                    has_pin=true
                    versions_list+="${rfile}:${img}"$'\n'
                    if [[ "$(ver_cmp "$img_tag" "3.11.0")" == "-1" ]]; then
                        risks_list+="eol-version (${rfile} uses ${img} <= 3.10 EOL)"$'\n'
                    elif [[ "$(ver_cmp "$img_tag" "3.14.0")" == "-1" ]]; then
                        risks_list+="outdated-branch (${rfile} uses ${img} < 3.14)"$'\n'
                    fi
                    if [[ "$img_tag" =~ ^[0-9]+\.[0-9]+$ ]]; then
                        risks_list+="floating-image-tag (${rfile} uses ${img} without patch/slim/digest)"$'\n'
                    fi
                fi
                if [[ "$rline" =~ (https://[^\'\"[:space:]]+/archive/refs/heads/[^\'\"[:space:]]+) ]]; then
                    risks_list+="unpinned-remote-pkg (${rfile} installs mutable branch archive)"$'\n'
                fi
            done <<< "$refs"
        fi

        if [[ "$has_pin" == "false" && ( -n "$files" || -n "$refs" ) ]]; then
            versions_list+="unpinned (host default)"$'\n'
            risks_list+="unpinned-runtime (no .tool-versions, .python-version, or container image pin)"$'\n'
        fi

        if [[ -n "$third_party" ]]; then
            if ! grep -qE '(^|/)(pyproject\.toml|requirements[^/]*\.txt|Pipfile(\.lock)?|poetry\.lock|uv\.lock|setup\.(py|cfg))$' <<<"$files"; then
                risks_list+="unpinned-deps (imports 3rd-party [${third_party}] without lockfile or requirements.txt)"$'\n'
            fi
        fi
    else
        local tool_key=""
        case "$lang" in
            node)      tool_key="(nodejs|node)" ;;
            go)        tool_key="golang" ;;
            java)      tool_key="java" ;;
            rust)      tool_key="rust" ;;
            terraform) tool_key="terraform" ;;
        esac
        if [[ -n "$tool_key" && -f "$repo_dir/.tool-versions" ]]; then
            local tv
            tv="$(awk -v pat="^${tool_key}[[:space:]]+" '$0 ~ pat { print $2; exit }' "$repo_dir/.tool-versions" 2>/dev/null || true)"
            if [[ -n "$tv" ]]; then
                has_pin=true
                versions_list+=".tool-versions:$tv"$'\n'
                if [[ -n "$fleet_max" && "$tv" =~ ^[0-9]+\.[0-9]+ && "$(ver_cmp "$tv" "$fleet_max")" == "-1" ]]; then
                    risks_list+="version-drift (.tool-versions $tv lags fleet max $fleet_max)"$'\n'
                fi
            fi
        fi
        if [[ "$lang" == "node" && -f "$repo_dir/.nvmrc" ]]; then
            local nv
            nv="$(head -n 1 "$repo_dir/.nvmrc" 2>/dev/null | tr -d '[:space:]' || true)"
            [[ -n "$nv" ]] && { has_pin=true; versions_list+=".nvmrc:$nv"$'\n'; }
        fi
        if [[ "$lang" == "go" && -f "$repo_dir/go.mod" ]]; then
            local gv
            gv="$(awk '/^go[[:space:]]+[0-9]/ { print $2; exit }' "$repo_dir/go.mod" 2>/dev/null || true)"
            [[ -n "$gv" ]] && { has_pin=true; versions_list+="go.mod:$gv"$'\n'; }
        fi
    fi

    VERSIONS_OUT="$(printf '%s' "$versions_list" | sed '/^$/d' | awk '!seen[$0]++')"
    RISKS_OUT="$(printf '%s' "$risks_list" | sed '/^$/d' | awk '!seen[$0]++')"
}

py_import_to_pypi() {
    case "$1" in
        docx)       printf 'python-docx' ;;
        yaml)       printf 'PyYAML' ;;
        PIL)        printf 'Pillow' ;;
        cv2)        printf 'opencv-python' ;;
        bs4)        printf 'beautifulsoup4' ;;
        sklearn)    printf 'scikit-learn' ;;
        jwt)        printf 'PyJWT' ;;
        dotenv)     printf 'python-dotenv' ;;
        dateutil)   printf 'python-dateutil' ;;
        git)        printf 'GitPython' ;;
        Crypto|Cryptodome) printf 'pycryptodome' ;;
        *)          printf '%s' "$1" ;;
    esac
}

query_osv_pypi() {
    local pkg="$1"
    local resp
    resp="$(curl -sSf --max-time 5 -X POST "https://api.osv.dev/v1/query" \
        -H "Content-Type: application/json" \
        -d "{\"package\":{\"name\":\"${pkg}\",\"ecosystem\":\"PyPI\"}}" 2>/dev/null || echo '{}')"
    printf '%s' "$resp" | jq -r '
        if (.vulns // [] | length) == 0 then
            "⚠️ Unpinned (0 known OSV CVEs; pin in lockfile)"
        else
            (.vulns | length | tostring) as $cnt |
            (.vulns[0]) as $v |
            ([ $v.id ] + ($v.aliases // []) | map(select(startswith("CVE-") or startswith("GHSA-"))) | unique | .[0:2] | join(" / ")) as $ids |
            ($v.database_specific.severity // "ADVISORY") as $sev |
            ([ $v.affected[]?.ranges[]?.events[]? | select(.fixed) | .fixed ] | last // "") as $fix |
            "⚠️ Unpinned; " + $cnt + " historical OSV advisory(s): " + $ids + " (" + $sev + (if ($fix | length) > 0 then ", fixed >=" + $fix else "" end) + " — " + ($v.summary // "see OSV") + ")"
        end
    ' 2>/dev/null || printf '⚠️ Unpinned (OSV lookup unavailable)'
}
