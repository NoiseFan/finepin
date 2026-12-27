#!/usr/bin/env bash

# Shared artifact path resolution for every Finepin build and test entry point.
# The output directory is a sibling of the canonical repository checkout, so a
# linked worktree never writes build state into its own working tree.

finepin_script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
finepin_project_dir=$(cd "$finepin_script_dir/.." && pwd -P)
finepin_build_root_input=${FINEPIN_BUILD_ROOT:-}
finepin_worktree_name_input=${FINEPIN_WORKTREE_NAME:-}
finepin_remaining_args=()
finepin_explicit_artifact_args=()

finepin_parse_artifact_args() {
    finepin_remaining_args=()
    finepin_explicit_artifact_args=()
    while (($# > 0)); do
        case "$1" in
            --build-root)
                if (($# < 2)) || [[ -z "$2" ]]; then
                    printf '%s\n' 'Missing value for --build-root' >&2
                    return 2
                fi
                finepin_build_root_input=$2
                finepin_explicit_artifact_args+=(--build-root "$2")
                shift 2
                ;;
            --worktree-name)
                if (($# < 2)) || [[ -z "$2" ]]; then
                    printf '%s\n' 'Missing value for --worktree-name' >&2
                    return 2
                fi
                finepin_worktree_name_input=$2
                finepin_explicit_artifact_args+=(--worktree-name "$2")
                shift 2
                ;;
            *)
                finepin_remaining_args+=("$1")
                shift
                ;;
        esac
    done
}

finepin_resolve_artifact_paths() {
    if [[ -n "$finepin_build_root_input" ]]; then
        case "$finepin_build_root_input" in
            /*) finepin_build_root="$finepin_build_root_input" ;;
            *) finepin_build_root="$finepin_project_dir/$finepin_build_root_input" ;;
        esac
        mkdir -p "$finepin_build_root"
        finepin_build_root=$(cd "$finepin_build_root" && pwd -P)
    else
        finepin_git_common_dir=$(git -C "$finepin_project_dir" rev-parse --git-common-dir 2>/dev/null || true)
        if [[ -z "$finepin_git_common_dir" ]]; then
            printf 'Unable to resolve the Finepin Git repository root from %s\n' "$finepin_project_dir" >&2
            return 2
        fi
        case "$finepin_git_common_dir" in
            /*) ;;
            *) finepin_git_common_dir="$finepin_project_dir/$finepin_git_common_dir" ;;
        esac
        finepin_git_common_dir=$(cd "$finepin_git_common_dir" && pwd -P)
        finepin_repository_root=$(cd "$finepin_git_common_dir/.." && pwd -P)
        finepin_build_root=$(cd "$finepin_repository_root/.." && pwd -P)/build
    fi

    if [[ -n "$finepin_worktree_name_input" ]]; then
        finepin_worktree_name=$finepin_worktree_name_input
    else
        finepin_git_dir=$(git -C "$finepin_project_dir" rev-parse --absolute-git-dir 2>/dev/null || true)
        case "$finepin_git_dir" in
            */.git/worktrees/*) finepin_worktree_name=$(basename "$finepin_project_dir") ;;
            *) finepin_worktree_name=finepin ;;
        esac
    fi

    if [[ "$finepin_worktree_name" == "." || "$finepin_worktree_name" == ".." || "$finepin_worktree_name" == */* || -z "$finepin_worktree_name" ]]; then
        printf 'Invalid Finepin worktree name: %s\n' "$finepin_worktree_name" >&2
        return 2
    fi

    FINEPIN_BUILD_ROOT="$finepin_build_root"
    FINEPIN_WORKTREE_NAME="$finepin_worktree_name"
    FINEPIN_APP_PATH="$finepin_build_root/$finepin_worktree_name.app"
    FINEPIN_MODULE_CACHE_PATH="$finepin_build_root/$finepin_worktree_name.module-cache"
    FINEPIN_SWIFTPM_PATH="$finepin_build_root/$finepin_worktree_name.swiftpm"
    FINEPIN_E2E_PATH="$finepin_build_root/$finepin_worktree_name.e2e"
    FINEPIN_DOCTOR_PATH="$finepin_build_root/$finepin_worktree_name.doctor"
    export FINEPIN_BUILD_ROOT FINEPIN_WORKTREE_NAME FINEPIN_APP_PATH \
        FINEPIN_MODULE_CACHE_PATH FINEPIN_SWIFTPM_PATH FINEPIN_E2E_PATH FINEPIN_DOCTOR_PATH
}
