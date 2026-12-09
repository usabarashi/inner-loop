{
  expectedHome ? null,
  expectedModel ? null,
}:
''
  ${
    if expectedHome == null then
      ""
    else
      ''
        if [ "$HOME" != "${expectedHome}" ]; then
          exit 1
        fi
      ''
  }
  if [ "$1" != "--mode" ] || [ "$2" != "json" ]; then
    exit 1
  fi
  model=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --) break ;;
      --model) model="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  ${
    if expectedModel == null then
      ""
    else
      ''
        if [ "$model" != "${expectedModel}" ]; then
          exit 1
        fi
      ''
  }
  printf '%s\n' '{"type":"fake","ok":true}'
  exit 0
''
