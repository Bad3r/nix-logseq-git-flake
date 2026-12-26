#!/usr/bin/env bash
set -euo pipefail

git=$1
repo=$2
shift 2
command=${1:-}

refuse() {
  printf 'review-git: unsupported %s %q\n' "$1" "$2" >&2
  exit 2
}

case "$command" in
diff | show | log | blame) ;;
*) refuse command "$command" ;;
esac
shift

args=()
while (($#)); do
  arg=$1
  shift
  case "$arg" in
  --)
    for path in "$@"; do
      case "/$path/" in
      //* | */../*) refuse path "$path" ;;
      esac
    done
    args+=(-- "$@")
    break
    ;;
  --stat | --name-only | --name-status | --oneline | --no-patch | -p)
    [[ $command != blame ]] || refuse option "$arg"
    ;;
  -n)
    [[ $command == log && ${1:-} =~ ^[0-9]+$ ]] || refuse option "$arg"
    args+=("$arg" "$1")
    shift
    continue
    ;;
  -L)
    [[ $command == blame && ${1:-} =~ ^[1-9][0-9]*,[1-9][0-9]*$ ]] || refuse option "$arg"
    args+=("$arg" "$1")
    shift
    continue
    ;;
  -*)
    [[ $command =~ ^(diff|show|log)$ && $arg =~ ^-U[0-9]+$ ]] || refuse option "$arg"
    ;;
  *)
    case "/$arg/" in
    //* | */../*) refuse revision "$arg" ;;
    esac
    [[ $arg =~ ^[a-zA-Z0-9_./~^@:+-]+$ ]] || refuse revision "$arg"
    ;;
  esac
  args+=("$arg")
done

exec env -i PATH="$PATH" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_OPTIONAL_LOCKS=0 \
  "$git" -C "$repo" --no-pager --literal-pathspecs "$command" \
  --no-ext-diff --no-textconv "${args[@]}"
