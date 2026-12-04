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
  ${
    if expectedModel == null then
      ""
    else
      ''
        if [ "$3" != "--model" ] || [ "$4" != "${expectedModel}" ]; then
          exit 1
        fi
      ''
  }
  printf '%s\n' '{"type":"fake","ok":true}'
  exit 0
''
