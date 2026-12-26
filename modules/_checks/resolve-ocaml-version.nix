{ pkgs }:
pkgs.runCommand "resolve-ocaml-version" { } ''
  resolve() {
    bash ${../../scripts/resolve-ocaml-version.sh} "$@"
  }

  dependency_block() {
    printf '%s\n' 'depends: [' "$@" ']'
  }

  expect_selection() {
    local expected="$1" actual
    shift
    actual="$(dependency_block "$@" | resolve)"
    if [ "$actual" != "$expected" ]; then
      printf 'Expected %s for %s, got %s\n' "$expected" "$*" "$actual" >&2
      exit 1
    fi
  }

  expect_rejection() {
    if resolve >version-output 2>diagnostic; then
      printf 'Expected resolver failure, got %s\n' "$(cat version-output)" >&2
      exit 1
    fi
    test ! -s version-output
    grep -qF 'Choose a compatible exact X.Y.Z pin in cli/dune-project and regenerate cli/logseq-cli.opam' diagnostic
    grep -qF 'or extend scripts/resolve-ocaml-version.sh' diagnostic
  }

  git() {
    case "$*" in
      '-C fixture ls-tree --name-only HEAD -- .github/workflows/build-desktop-release.yml')
        printf '%s\n' '.github/workflows/build-desktop-release.yml' ;;
      '-C fixture show HEAD:.github/workflows/build-desktop-release.yml')
        printf '%s\n' "$CI_WORKFLOW" ;;
      *) return 1 ;;
    esac
  }
  export -f git

  expect_ci_selection() {
    local expected="$1" dependency="$2" actual
    shift 2
    actual="$(dependency_block "$dependency" | CI_WORKFLOW="$(printf '%s\n' "$@")" resolve --git fixture)"
    if [ "$actual" != "$expected" ]; then
      printf 'Expected %s with the CI compiler, got %s\n' "$expected" "$actual" >&2
      exit 1
    fi
  }

  expect_selection 5.5.2 '"ocaml" {= "5.5.2"}'
  expect_selection 5.1.1 '"ocaml" {>= "5.1.1"}'
  expect_selection 5.5.2 '"ocaml" {>= "5.5.2" & < "5.6"}'
  expect_selection 5.5.0 '"ocaml" {>= "5.5"}'
  expect_selection 5.5.0 $'\t"ocaml"\t{ >= "5.5" & < "5.6" }\t'
  expect_selection 5.5.0 '"ocaml" {>= "5.5" & <= "5.5.0"}'
  expect_selection 5.9.0 '"ocaml" {>= "5.9" & < "5.10"}'
  expect_selection 5.5.2 '"ocaml" {>= "5.5.2" & < "5.5.12"}'
  expect_selection 5.5.2 '"ocaml" {>= "5.5.2" & < "15.0"}'
  expect_ci_selection 5.5.2 '"ocaml" {>= "5.5" & < "5.6"}' 'env:' "  OCAML_VERSION: '5.5.2'" \
    'jobs:' '  build:' '    env:' '      OCAML_VERSION: "9.0.0"'
  expect_ci_selection 5.5.0 '"ocaml" {>= "5.5" & < "5.6"}' 'env:' '  OCAML_VERSION: "5.6.0"'
  expect_ci_selection 5.5.0 '"ocaml" {>= "5.5"}' 'env:' '  OCAML_VERSION: 5.4.1'
  expect_ci_selection 5.5.2 '"ocaml" {= "5.5.2"}' 'env:' '  OCAML_VERSION: 5.5.3'
  expect_ci_selection 5.5.0 '"ocaml" {>= "5.5"}' 'env:' '  OCAML_VERSION: "$(touch executed)"'
  expect_ci_selection 5.5.0 '"ocaml" {>= "5.5"}' 'env:' '  OCAML_VERSION: 5.5.2' '  OCAML_VERSION: 5.5.3'
  test "$(printf '%s\n' 'depopts: [' '"ocaml" {= "9.9.9"}' ']' \
    'depends: [' '"ocaml" {= "5.5.2"}' ']' | resolve)" = 5.5.2

  for unsupported in \
    '"ocaml" {>= "5.5.0" & < "5.5.0"}' \
    '"ocaml" {>= "5.5.0" & <= "5.5"}' \
    '"ocaml" {>= "5.10.0" & < "5.9"}' \
    '"ocaml" {= "5.5"}' \
    '"ocaml" {> "5.5.0"}' \
    '"ocaml" {= "5.5.0" | = "5.5.2"}' \
    '"ocaml" {>= "5.5" & os = "linux"}' \
    '"ocaml" {>= "5.5.0~beta"}' \
    '"ocaml" {= "$(touch executed)"}'; do
    dependency_block "$unsupported" | expect_rejection
  done
  dependency_block '"ocaml" {= "5.5.2"}' '"ocaml" {>= "5.5"}' | expect_rejection
  dependency_block '"dune" {>= "3.23"}' | expect_rejection
  printf '%s\n' 'depends: [' '"ocaml" {= "5.5.2"}' | expect_rejection
  test ! -e executed

  touch "$out"
''
