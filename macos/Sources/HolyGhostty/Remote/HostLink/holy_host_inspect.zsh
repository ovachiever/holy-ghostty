setopt pipefail
unset TMUX TMUX_PANE
socket_name="$1"
requested_session="$2"
requested_session_id="${4:-}"
include_git_metadata="$3"
sep=$'\x1f'
tmux_cmd=(tmux)
if [[ -n "$socket_name" ]]; then
  tmux_cmd+=(-L "$socket_name")
fi

sanitize() {
  local value="$1"
  value=${value//$'\n'/ }
  value=${value//$'\r'/ }
  value=${value//$'\x1f'/ }
  printf '%s' "$value"
}

trimmed_value() {
  local value="$1"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s' "$value"
}

option_value() {
  local session_name="$1"
  local option_name="$2"
  "${tmux_cmd[@]}" show-options -qv -t "$session_name" "$option_name" 2>/dev/null || true
}

pane_value() {
  local session_name="$1"
  local format="$2"
  "${tmux_cmd[@]}" display-message -p -t "$session_name" "$format" 2>/dev/null || true
}

project_candidate() {
  local value lowered
  value=$(trimmed_value "$1")
  [[ -z "$value" ]] && return 1
  [[ "$value" == */* ]] && return 1
  live_agent_status_title "$value" && return 1

  lowered="${value:l}"
  [[ "$lowered" =~ '^[0-9]+$' ]] && return 1
  [[ "$lowered" == *"claude code"* ]] && return 1
  [[ "$lowered" == *"codex cli"* ]] && return 1

  case "$lowered" in
    zsh|bash|sh|fish|tmux|"[tmux]"|node|python|python[0-9]*|*.exe|*.local|localhost|holy-*|ai|coding|custom-coding|custom_coding|projects|repos|repositories|workspace|workspaces)
      return 1
      ;;
  esac

  printf '%s' "$value"
}

live_agent_status_title() {
  local value first
  value=$(trimmed_value "$1")
  [[ -z "$value" ]] && return 1

  first="${value[1,1]}"
  case "$first" in
    ✱|✳|✻|✽|✢|⏺|●|○|◐|◓|◑|◒|•|·|⠂|⠄|⠆|⠇|⠋|⠐|⠴|⠼|⠿)
      return 0
      ;;
  esac

  return 1
}

generic_directory_name() {
  local value lowered
  value=$(trimmed_value "$1")
  lowered="${value:l}"
  case "$lowered" in
    custom-coding|custom_coding|projects|repos|repositories|workspace|workspaces)
      return 0
      ;;
  esac
  return 1
}

generated_holy_title() {
  local value lowered
  value=$(trimmed_value "$1")
  [[ -z "$value" ]] && return 0
  lowered="${value:l}"
  [[ "$lowered" == "shell" ]] && return 0
  [[ "$lowered" =~ '^shell[[:space:]]+[0-9]+$' ]] && return 0
  [[ "$lowered" == "claude" || "$lowered" == "codex" || "$lowered" == "opencode" ]] && return 0
  [[ "$lowered" == "local" || "$lowered" == "mac" || "$lowered" == "local mac" || "$lowered" == "this mac" || "$lowered" == "localhost" ]] && return 0
  return 1
}

inferred_runtime() {
  local configured lowered candidate
  configured=$(trimmed_value "$1")
  shift

  if [[ -n "$configured" && "$configured" != "shell" ]]; then
    printf '%s' "$configured"
    return
  fi

  for candidate in "$@"; do
    lowered="$(trimmed_value "$candidate")"
    lowered="${lowered:l}"
    [[ -z "$lowered" ]] && continue

    if [[ "$lowered" == *"opencode"* || "$lowered" == *"open code"* ]]; then
      printf '%s' "opencode"
      return
    fi

    if [[ "$lowered" == *"codex"* || "$lowered" == *"openai codex"* ]]; then
      printf '%s' "codex"
      return
    fi

    if [[ "$lowered" == *"claude"* ]]; then
      printf '%s' "claude"
      return
    fi
  done

  printf '%s' "$configured"
}

process_tree_commands() {
  local root_pid="$1"
  local -a frontier next_frontier children
  local pid child command depth

  [[ -z "$root_pid" ]] && return 0
  frontier=("$root_pid")

  for depth in 1 2 3 4; do
    next_frontier=()

    for pid in "${frontier[@]}"; do
      children=($(pgrep -P "$pid" 2>/dev/null || true))
      for child in "${children[@]}"; do
        command=$(ps -p "$child" -o command= 2>/dev/null | head -n 1)
        command=$(trimmed_value "$command")
        [[ -n "$command" ]] && printf '%s
' "$command"
        next_frontier+=("$child")
      done
    done

    (( ${#next_frontier[@]} == 0 )) && break
    frontier=("${next_frontier[@]}")
  done
}

# A pane title or window name is screen text, not a path. It may only
# narrow a generic pane directory (custom-coding, projects, ...) to a
# child that already exists on this host; otherwise the pane's real
# path stands. This script runs on the host itself (locally, or over
# the owned Host Link worker), so `-d` is the host's own answer.
path_component_candidate() {
  local value
  value=$(project_candidate "$1") || return 1
  # Status lines carry spinner/status glyphs and "|" separators. An
  # ASCII allowlist rejects them in any locale, including C over SSH.
  [[ "$value" == *[^A-Za-z0-9._+\ -]* ]] && return 1
  [[ "$value" == .* ]] && return 1
  printf '%s' "$value"
}

inferred_working_directory() {
  local working_directory directory_name candidate raw_candidate base_directory
  working_directory=$(trimmed_value "$1")
  shift

  directory_name="${working_directory:t}"
  if ! generic_directory_name "$directory_name"; then
    printf '%s' "$working_directory"
    return
  fi

  base_directory="${working_directory%/}"
  [[ -z "$base_directory" ]] && base_directory="$working_directory"
  for raw_candidate in "$@"; do
    candidate=$(path_component_candidate "$raw_candidate") || continue
    if [[ -d "$base_directory/$candidate" ]]; then
      printf '%s/%s' "$base_directory" "$candidate"
      return
    fi
  done

  printf '%s' "$working_directory"
}

repository_name_for_directory() {
  local working_directory repository_root
  working_directory=$(trimmed_value "$1")
  [[ -z "$working_directory" ]] && return 1

  repository_root=$(git -C "$working_directory" rev-parse --show-toplevel 2>/dev/null) || return 1
  repository_root=$(trimmed_value "$repository_root")
  [[ -z "$repository_root" ]] && return 1

  printf '%s' "${repository_root:t}"
}

fallback_session_title() {
  local working_directory candidate raw_candidate directory_name repository_name
  local session_name="$2"
  local pane_title="$3"
  local window_name="$4"

  working_directory=$(trimmed_value "$1")

  if repository_name=$(repository_name_for_directory "$working_directory"); then
    printf '%s' "$repository_name"
    return
  fi

  directory_name="${working_directory:t}"
  if candidate=$(project_candidate "$directory_name"); then
    printf '%s' "$candidate"
    return
  fi

  if candidate=$(project_candidate "$session_name"); then
    printf '%s' "$candidate"
    return
  fi

  # Intentionally NOT falling back to pane_title / window_name: those
  # reflect the live foreground command or an agent's per-task status
  # line (e.g. "✱ Verify auto-commit"), which would churn and pollute
  # the persistent session name. A session with no stable identity is
  # left untitled rather than named after transient screen content.
  return 1
}

git_metadata() {
  local working_directory="$1"
  if [[ "$include_git_metadata" != "1" || -z "$working_directory" ]]; then
    printf '%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s'       "" "$sep"       "" "$sep"       0 "$sep"       0 "$sep"       0 "$sep"       0 "$sep"       0 "$sep"       0 "$sep"       0
    return
  fi

  local repository_root branch upstream_counts ahead_count behind_count status_output staged_count unstaged_count untracked_count conflicted_count detached_flag

  repository_root=$(git -C "$working_directory" rev-parse --show-toplevel 2>/dev/null) || {
    printf '%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s'       "" "$sep"       "" "$sep"       0 "$sep"       0 "$sep"       0 "$sep"       0 "$sep"       0 "$sep"       0 "$sep"       0
    return
  }

  branch=$(git -C "$working_directory" symbolic-ref --short -q HEAD 2>/dev/null || true)
  detached_flag=0
  if [[ -z "$branch" ]]; then
    detached_flag=1
  fi

  upstream_counts=$(git -C "$working_directory" rev-list --left-right --count @{upstream}...HEAD 2>/dev/null || true)
  behind_count=$(awk '{print $1}' <<<"$upstream_counts")
  ahead_count=$(awk '{print $2}' <<<"$upstream_counts")
  behind_count=${behind_count:-0}
  ahead_count=${ahead_count:-0}

  staged_count=0
  unstaged_count=0
  untracked_count=0
  conflicted_count=0

  status_output=$(git -C "$working_directory" status --porcelain=v1 --untracked-files=all 2>/dev/null || true)
  while IFS= read -r status_line; do
    [[ -z "$status_line" ]] && continue

    if [[ "$status_line" == '?? '* ]]; then
      ((untracked_count++))
      continue
    fi

    local staged_status="${status_line[1,1]}"
    local unstaged_status="${status_line[2,2]}"

    if [[ "$staged_status" == U || "$staged_status" == A || "$staged_status" == D || "$unstaged_status" == U || "$unstaged_status" == A || "$unstaged_status" == D ]]; then
      ((conflicted_count++))
      continue
    fi

    if [[ "$staged_status" != ' ' ]]; then
      ((staged_count++))
    fi

    if [[ "$unstaged_status" != ' ' ]]; then
      ((unstaged_count++))
    fi
  done <<<"$status_output"

  printf '%s%s%s%s%s%s%s%s%s'     "$(sanitize "$repository_root")" "$sep"     "$(sanitize "$branch")" "$sep"     "$(sanitize "$detached_flag")" "$sep"     "$(sanitize "$ahead_count")" "$sep"     "$(sanitize "$behind_count")" "$sep"     "$(sanitize "$staged_count")" "$sep"     "$(sanitize "$unstaged_count")" "$sep"     "$(sanitize "$untracked_count")" "$sep"     "$(sanitize "$conflicted_count")"
}

inventory=$("${tmux_cmd[@]}" list-sessions -F $'#{session_name}\t#{session_attached}\t#{session_windows}\t#{session_id}' 2>&1)
inventory_status=$?
if (( inventory_status != 0 )); then
  printf '%s' "$inventory" >&2
  exit "$inventory_status"
fi

while IFS=$'\t' read -r session_name attached windows session_id; do
  [[ -z "$session_name" ]] && continue
  [[ -n "$requested_session" && "$session_name" != "$requested_session" ]] && continue
  [[ -n "$requested_session_id" && "$session_id" != "$requested_session_id" ]] && continue
  session_target="$session_id:"
  title=$(option_value "$session_target" @holy_title)
  runtime=$(option_value "$session_target" @holy_runtime)
  objective=$(option_value "$session_target" @holy_objective)
  holy_session_options=0
  [[ -n "$title$runtime$objective" ]] && holy_session_options=1
  pane_title=$(pane_value "$session_target" '#{pane_title}')
  window_name=$(pane_value "$session_target" '#{window_name}')
  pane_command=$(pane_value "$session_target" '#{pane_current_command}')
  pane_pid=$(pane_value "$session_target" '#{pane_pid}')
  process_context=$(process_tree_commands "$pane_pid" | tr '
' ' ')
  metadata_working_directory=$(option_value "$session_target" @holy_working_directory)
  [[ -n "$metadata_working_directory" ]] && holy_session_options=1
  working_directory=$(pane_value "$session_target" '#{pane_current_path}')
  if [[ -n "$working_directory" ]]; then
    working_directory=$(inferred_working_directory "$working_directory" "$pane_title" "$window_name" "$session_name")
  else
    working_directory="$metadata_working_directory"
    working_directory=$(inferred_working_directory "$working_directory" "$pane_title" "$window_name" "$session_name")
  fi
  command=$(option_value "$session_target" @holy_command)
  runtime=$(inferred_runtime "$runtime" "$pane_command" "$process_context" "$window_name" "$pane_title" "$title" "$command" "$session_name")
  if generated_holy_title "$title"; then
    title=""
  fi
  if [[ -z "$title" ]]; then
    title=$(fallback_session_title "$working_directory" "$session_name" "$pane_title" "$window_name")
  fi
  task_title=$(option_value "$session_target" @holy_task_title)
  task_source=$(option_value "$session_target" @holy_task_source)
  note_v1=$(option_value "$session_target" @holy_note_v1)
  note_updated_at_v1=$(option_value "$session_target" @holy_note_updated_at_v1)
  today_pin_v1=$(option_value "$session_target" @holy_today_pin_v1)
  today_pin_updated_at_v1=$(option_value "$session_target" @holy_today_pin_updated_at_v1)
  title_v1=$(option_value "$session_target" @holy_title_v1)
  title_updated_at_v1=$(option_value "$session_target" @holy_title_updated_at_v1)
  [[ -n "$command$task_title$task_source$note_v1$note_updated_at_v1$today_pin_v1$today_pin_updated_at_v1" ]] && holy_session_options=1
  git_fields=$(git_metadata "$working_directory")

  printf '%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s'     "$(sanitize "$session_name")" "$sep"     "$(sanitize "$attached")" "$sep"     "$(sanitize "$windows")" "$sep"     "$(sanitize "$title")" "$sep"     "$(sanitize "$runtime")" "$sep"     "$(sanitize "$objective")" "$sep"     "$(sanitize "$working_directory")" "$sep"     "$(sanitize "$command")" "$sep"     "$(sanitize "$task_title")" "$sep"     "$(sanitize "$task_source")" "$sep"     "$git_fields"
  printf '%s%s%s%s%s%s%s%s%s%s%s%s%s%s\n'     "$sep" "$(sanitize "$note_v1")"     "$sep" "$(sanitize "$note_updated_at_v1")"     "$sep" "$(sanitize "$today_pin_v1")"     "$sep" "$(sanitize "$today_pin_updated_at_v1")"     "$sep" "$holy_session_options"     "$sep" "$(sanitize "$title_v1")"     "$sep" "$(sanitize "$title_updated_at_v1")"
done <<<"$inventory"
