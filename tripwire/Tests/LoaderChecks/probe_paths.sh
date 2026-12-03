#!/bin/bash
# Reject every symlink in an absolute path before probing its metadata.
probe_path_is_safe() {
  local candidate=$1 component current=''
  local -a components
  case "$candidate" in /*) ;; *) return 1 ;; esac
  case "$candidate" in *$'\n'*) return 1 ;; esac
  IFS=/ read -r -a components <<< "$candidate"
  for component in "${components[@]}"; do
    case "$component" in '') continue ;; '.'|'..') return 1 ;; esac
    current="$current/$component"
    if [ -L "$current" ]; then return 1; fi
  done
}
