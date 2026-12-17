#!/bin/bash
set -euo pipefail
. "$(dirname "$0")/scripts/environment.sh"

repo=MoyerZhang-Claude/link-downloader
case "${1:-check}" in
    check)
        release=$(curl -fsSL --max-time 30 "https://api.github.com/repos/$repo/releases/latest")
        tag=$(printf '%s' "$release" | plutil -extract tag_name raw -o - -)
        printf '最新上游 Release  %s\n' "$tag"
        printf '%s' "$release" | plutil -extract html_url raw -o - -
        if git rev-parse --verify --quiet "refs/tags/$tag^{commit}" >/dev/null &&
            git merge-base --is-ancestor "refs/tags/$tag" HEAD; then
            echo "当前分支已包含该版本"
        else
            echo "请同步上游分支和标签，再执行兼容性测试"
        fi
        ;;
    sync)
        [[ $(git branch --show-current) == macos ]] || { echo "请从 macos 分支运行" >&2; exit 1; }
        [[ -z $(git status --porcelain) ]] || { echo "请先提交或另存工作区更改" >&2; exit 1; }
        case "$(git remote get-url upstream)" in
            "https://github.com/$repo.git"|"https://github.com/$repo"|"git@github.com:$repo.git") ;;
            *) echo "请将 upstream 指向 $repo" >&2; exit 1 ;;
        esac
        git fetch --tags upstream main
        git merge-base --is-ancestor main upstream/main || {
            echo "main 含本地独有提交，请先核对分支历史" >&2
            exit 1
        }
        if [[ $(git rev-parse main) == "$(git rev-parse upstream/main)" ]] && git merge-base --is-ancestor main macos; then
            echo "main 和 macos 均已包含上游最新提交"
            exit 0
        fi
        git merge-tree --write-tree macos upstream/main
        git switch main
        git merge --ff-only upstream/main
        git switch macos
        git merge --no-edit main
        exec macos/test.sh
        ;;
    *) echo "用法为 macos/upstream.sh check 或 macos/upstream.sh sync" >&2; exit 2 ;;
esac
