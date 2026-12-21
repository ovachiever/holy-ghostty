setopt pipefail
unset TMUX TMUX_PANE
socket_name="$1"
requested_session="$2"
requested_session_id="${4:-}"
include_git_metadata="$3"
prepend_session_id="${5:-0}"
sep=$'\x1f'
rec_sep=$'\x1e'
# Characters a field may not carry into the newline- and separator-framed row.
row_breaks=$'[\n\r\x1f]'
tmux_cmd=(tmux -N)
if [[ -n "$socket_name" ]]; then
  if [[ "$socket_name" == /* ]]; then
    tmux_cmd+=(-S "$socket_name")
  else
    tmux_cmd+=(-L "$socket_name")
  fi
fi

# Sets REPLY instead of printing. Every session row trims several fields, and
# a command substitution for each would fork a shell every time.
trimmed_value() {
  REPLY="$1"
  REPLY="${REPLY#"${REPLY%%[![:space:]]*}"}"
  REPLY="${REPLY%"${REPLY##*[![:space:]]}"}"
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
  trimmed_value "$1"
  value="$REPLY"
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
  trimmed_value "$1"
  value="$REPLY"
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
  trimmed_value "$1"
  value="$REPLY"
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
  trimmed_value "$1"
  value="$REPLY"
  [[ -z "$value" ]] && return 0
  lowered="${value:l}"
  [[ "$lowered" == "shell" ]] && return 0
  [[ "$lowered" =~ '^shell[[:space:]]+[0-9]+$' ]] && return 0
  [[ "$lowered" == "claude" || "$lowered" == "codex" || "$lowered" == "opencode" || "$lowered" == "shoggoth" || "$lowered" == "holy-shoggoth" || "$lowered" == "holy shoggoth" ]] && return 0
  [[ "$lowered" == "antigravity" || "$lowered" == "agy" || "$lowered" == "droid" || "$lowered" == "factory droid" || "$lowered" == "cursor" || "$lowered" == "cursor agent" || "$lowered" == "cursor-agent" || "$lowered" == "amp" ]] && return 0
  [[ "$lowered" == "local" || "$lowered" == "mac" || "$lowered" == "local mac" || "$lowered" == "this mac" || "$lowered" == "localhost" ]] && return 0
  return 1
}

runtime_from_executable() {
  local candidate="$1" executable executable_path
  local -a words
  words=(${(z)candidate})
  (( ${#words} )) || return 1
  [[ "${(Q)words[1]}" == "exec" ]] && words=("${words[@]:1}")
  (( ${#words} )) || return 1
  executable_path=${(Q)words[1]}
  executable=${executable_path:t}
  # Native executables or the explicit node script, never arbitrary arguments.
  if [[ "$executable" == "node" || "$executable" == "bun" ]]; then
    (( ${#words} >= 2 )) || return 1
    executable_path=${(Q)words[2]}
    executable=${executable_path:t:r}
  fi
  case "$executable" in
    agy) printf antigravity ;;
    holy-shoggoth|holy-shoggoth.py|shoggoth) printf shoggoth ;;
    cursor-agent) printf cursor ;;
    agent) [[ "$executable_path" == */.local/share/cursor-agent/*/agent ]] && printf cursor || return 1 ;;
    claude|codex|opencode|droid|amp) printf '%s' "$executable" ;;
    *) return 1 ;;
  esac
}

inferred_runtime() {
  local configured="$1" pane_command="$2" process_context="$3" candidate detected
  # The closest live runtime wins over stale metadata. Names, titles and
  # arbitrary prompt arguments cannot identify a runtime.
  for candidate in "${(@f)process_context}" "$pane_command"; do
    if detected=$(runtime_from_executable "$candidate"); then
      printf '%s' "$detected"
      return
    fi
  done
  printf '%s' "$configured"
}

typeset -g process_table_loaded=0
typeset -gA proc_tree_by_root
typeset -gA repo_root_by_dir
typeset -gA git_metadata_by_root

# Loads the commands of each given pane process and four levels of descendants,
# nearest first. zsh reads a pipe one byte per system call, so the host's whole
# process table stays inside awk and only the matched trees reach this shell.
load_process_trees() {
  (( process_table_loaded )) && return 0
  process_table_loaded=1
  local tree_dump tree_line root_pid
  # Only argv[0] and a script runtime's argv[1] identify an agent, so awk keeps
  # a 512-byte command prefix rather than multi-kilobyte prompts. The C locale
  # makes arguments that are not valid UTF-8 ordinary bytes instead of errors.
  tree_dump=$(ps -axo pid=,ppid=,command= 2>/dev/null | LC_ALL=C awk -v roots="${(j:,:)@}" '
    {
      pid = $1
      children[$2] = children[$2] " " pid
      sub(/^[ \t]*[0-9]+[ \t]+[0-9]+[ \t]*/, "")
      command[pid] = substr($0, 1, 512)
    }
    END {
      root_count = split(roots, root_pids, ",")
      for (i = 1; i <= root_count; i++) {
        root = root_pids[i]
        if (root in walked) continue
        walked[root] = 1
        frontier = root
        for (depth = 0; depth <= 4 && frontier != ""; depth++) {
          next_frontier = ""
          pid_count = split(frontier, pids, " ")
          for (j = 1; j <= pid_count; j++) {
            if (command[pids[j]] != "") print root "\t" command[pids[j]]
            next_frontier = next_frontier children[pids[j]]
          }
          frontier = next_frontier
        }
      }
    }
  ')
  for tree_line in "${(@f)tree_dump}"; do
    [[ -z "$tree_line" ]] && continue
    # Unquoted on purpose: zsh reads $'..' literally inside double quotes.
    root_pid=${tree_line%%$'\t'*}
    proc_tree_by_root[$root_pid]+=${tree_line#*$'\t'}$'\n'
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
  trimmed_value "$1"
  working_directory="$REPLY"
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

resolve_repository_root() {
  REPLY=""
  local working_directory
  trimmed_value "$1"
  working_directory="$REPLY"
  [[ -z "$working_directory" ]] && return 1

  if (( ${+repo_root_by_dir[$working_directory]} )); then
    REPLY="${repo_root_by_dir[$working_directory]}"
    [[ -n "$REPLY" ]]
    return
  fi

  local repository_root
  repository_root=$(git -C "$working_directory" rev-parse --show-toplevel 2>/dev/null || true)
  trimmed_value "$repository_root"
  repo_root_by_dir[$working_directory]="$REPLY"
  [[ -n "$REPLY" ]]
}

repository_name_for_directory() {
  resolve_repository_root "$1" || return 1
  if [[ "$REPLY" == */.dev/worktrees/manna-mn-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f] ]]; then
    REPLY="${REPLY%/.dev/worktrees/manna-mn-*}"
  fi
  printf '%s' "${REPLY:t}"
}

fallback_session_title() {
  local working_directory candidate raw_candidate directory_name repository_name
  local session_name="$2"
  local pane_title="$3"
  local window_name="$4"

  trimmed_value "$1"
  working_directory="$REPLY"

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
  REPLY=""
  local working_directory="$1"
  local empty_git="${sep}${sep}0${sep}0${sep}0${sep}0${sep}0${sep}0${sep}0"
  if [[ "$include_git_metadata" != "1" || -z "$working_directory" ]]; then
    REPLY="$empty_git"
    return
  fi

  local repository_root branch upstream_counts ahead_count behind_count status_output expanded_output staged_count unstaged_count untracked_count conflicted_count detached_flag has_untracked_dir normal_lines expanded_lines

  if ! resolve_repository_root "$working_directory"; then
    REPLY="$empty_git"
    return
  fi
  repository_root="$REPLY"

  if (( ${+git_metadata_by_root[$repository_root]} )); then
    REPLY="${git_metadata_by_root[$repository_root]}"
    return
  fi

  branch=$(git -C "$repository_root" symbolic-ref --short -q HEAD 2>/dev/null || true)
  detached_flag=0
  if [[ -z "$branch" ]]; then
    detached_flag=1
  fi

  upstream_counts=$(git -C "$repository_root" rev-list --left-right --count @{upstream}...HEAD 2>/dev/null || true)
  behind_count=0
  ahead_count=0
  if [[ -n "$upstream_counts" ]]; then
    read -r behind_count ahead_count <<<"$upstream_counts"
    behind_count=${behind_count:-0}
    ahead_count=${ahead_count:-0}
  fi

  staged_count=0
  unstaged_count=0
  untracked_count=0
  conflicted_count=0
  has_untracked_dir=0
  normal_lines=0

  status_output=$(git -C "$repository_root" status --porcelain=v1 --untracked-files=normal 2>/dev/null || true)
  while IFS= read -r status_line; do
    [[ -z "$status_line" ]] && continue
    ((normal_lines++))
    if [[ "$status_line" == '?? '*/ || "$status_line" == '?? '*'/\"' ]]; then
      has_untracked_dir=1
    fi
  done <<<"$status_output"

  if (( has_untracked_dir && normal_lines <= 500 )); then
    expanded_output=$(git -C "$repository_root" status --porcelain=v1 --untracked-files=all 2>/dev/null || true)
    expanded_lines=0
    while IFS= read -r status_line; do
      [[ -z "$status_line" ]] && continue
      ((expanded_lines++))
    done <<<"$expanded_output"
    if (( expanded_lines <= 500 )); then
      status_output="$expanded_output"
    fi
  fi

  local has_zpc_symlink=0
  [[ -L "$repository_root/.zpc" ]] && has_zpc_symlink=1

  while IFS= read -r status_line; do
    [[ -z "$status_line" ]] && continue

    if [[ "$status_line" == '?? '* ]]; then
      if (( has_zpc_symlink )) && [[ "$status_line" == '?? .zpc' || "$status_line" == '?? .zpc/'* ]]; then
        continue
      fi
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

  REPLY="${repository_root//$~row_breaks/ }${sep}${branch//$~row_breaks/ }${sep}${detached_flag}${sep}${ahead_count}${sep}${behind_count}${sep}${staged_count}${sep}${unstaged_count}${sep}${untracked_count}${sep}${conflicted_count}"
  git_metadata_by_root[$repository_root]="$REPLY"
}

clean_format_prefix=$'#{s|[\n\r\x1e]| |:'
session_fields=(
  session_name session_attached session_windows session_id @holy_title @holy_runtime
  @holy_objective pane_title window_name pane_current_command pane_pid
  @holy_working_directory pane_current_path @holy_command @holy_task_title
  @holy_task_source @holy_note_v1 @holy_note_updated_at_v1 @holy_today_pin_v1
  @holy_today_pin_updated_at_v1 @holy_title_v1 @holy_title_updated_at_v1
  @holy_model_label @holy_model_source @holy_lead_v1 @holy_lead_updated_at_v1
  @holy_parent_lead_v1 @holy_parent_lead_updated_at_v1
)
session_format=""
for field in "${session_fields[@]}"; do
  session_format+="${clean_format_prefix}${field}}${rec_sep}"
done
session_format+=END

inventory=$("${tmux_cmd[@]}" list-sessions -F "$session_format" 2>&1)
inventory_status=$?
if (( inventory_status != 0 )); then
  printf '%s' "$inventory" >&2
  exit "$inventory_status"
fi

# Match before reading the process table: one session needs only its own tree,
# and a request that matches nothing needs none.
matched_rows=()
pane_pids=()
for raw_session_line in "${(@f)inventory}"; do
  row_fields=("${(@ps:\x1e:)raw_session_line}")
  (( ${#row_fields[@]} < 25 )) && continue
  [[ -z "${row_fields[1]}" ]] && continue
  [[ -n "$requested_session" && "${row_fields[1]}" != "$requested_session" ]] && continue
  [[ -n "$requested_session_id" && "${row_fields[4]}" != "$requested_session_id" ]] && continue
  matched_rows+=("$raw_session_line")
  [[ -n "${row_fields[11]}" ]] && pane_pids+=("${row_fields[11]}")
done
(( ${#matched_rows[@]} )) || exit 0
load_process_trees "${pane_pids[@]}"

for raw_session_line in "${matched_rows[@]}"; do
  row_fields=("${(@ps:\x1e:)raw_session_line}")
  session_name="${row_fields[1]}"
  attached="${row_fields[2]}"
  windows="${row_fields[3]}"
  session_id="${row_fields[4]}"
  title="${row_fields[5]}"
  runtime="${row_fields[6]}"
  objective="${row_fields[7]}"
  pane_title="${row_fields[8]}"
  window_name="${row_fields[9]}"
  pane_command="${row_fields[10]}"
  pane_pid="${row_fields[11]}"
  metadata_working_directory="${row_fields[12]}"
  working_directory="${row_fields[13]}"
  command="${row_fields[14]}"
  task_title="${row_fields[15]}"
  task_source="${row_fields[16]}"
  note_v1="${row_fields[17]}"
  note_updated_at_v1="${row_fields[18]}"
  today_pin_v1="${row_fields[19]}"
  today_pin_updated_at_v1="${row_fields[20]}"
  title_v1="${row_fields[21]}"
  title_updated_at_v1="${row_fields[22]}"
  model_label="${row_fields[23]}"
  model_source="${row_fields[24]}"
  lead_v1="${row_fields[25]}"
  lead_updated_at_v1="${row_fields[26]}"
  parent_lead_v1="${row_fields[27]}"
  parent_lead_updated_at_v1="${row_fields[28]}"

  holy_session_options=0
  [[ -n "$title$runtime$objective$metadata_working_directory" ]] && holy_session_options=1
  process_context="${proc_tree_by_root[$pane_pid]:-}"
  if [[ -n "$working_directory" ]]; then
    working_directory=$(inferred_working_directory "$working_directory" "$pane_title" "$window_name" "$session_name")
  else
    working_directory="$metadata_working_directory"
    working_directory=$(inferred_working_directory "$working_directory" "$pane_title" "$window_name" "$session_name")
  fi
  runtime=$(inferred_runtime "$runtime" "$pane_command" "$process_context")
  if generated_holy_title "$title"; then
    title=""
  fi
  if [[ -z "$title" ]]; then
    title=$(fallback_session_title "$working_directory" "$session_name" "$pane_title" "$window_name" || true)
  fi
  [[ -n "$command$task_title$task_source$note_v1$note_updated_at_v1$today_pin_v1$today_pin_updated_at_v1$lead_v1$lead_updated_at_v1$parent_lead_v1$parent_lead_updated_at_v1" ]] && holy_session_options=1
  git_metadata "$working_directory"
  git_fields="$REPLY"

  if [[ "$prepend_session_id" == "1" ]]; then
    printf '%s\t' "$session_id"
  fi
  identity_fields=("$session_name" "$attached" "$windows" "$title" "$runtime" "$objective"
    "$working_directory" "$command" "$task_title" "$task_source")
  register_fields=("$note_v1" "$note_updated_at_v1" "$today_pin_v1" "$today_pin_updated_at_v1"
    "$holy_session_options" "$title_v1" "$title_updated_at_v1" "$model_label" "$model_source"
    "$lead_v1" "$lead_updated_at_v1" "$parent_lead_v1" "$parent_lead_updated_at_v1")
  output_fields=("${(@)identity_fields//$~row_breaks/ }" "$git_fields" "${(@)register_fields//$~row_breaks/ }")
  printf '%s\n' "${(pj:\x1f:)output_fields}"
done
