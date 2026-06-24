#!/usr/bin/env bash
# Common helpers shared by the Source_Localization FreeSurfer/FSL pipeline.

set -euo pipefail

PROJECT_ROOT="${PROJECT_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
FMRI_ROOT="${FMRI_ROOT:-$PROJECT_ROOT/fMRI}"
CONFIG_ROOT="${CONFIG_ROOT:-$PROJECT_ROOT/config}"
RESULTS_ROOT="${RESULTS_ROOT:-$PROJECT_ROOT/results}"
SCRIPTS_ROOT="${SCRIPTS_ROOT:-$PROJECT_ROOT/scripts}"
DEFAULT_FREESURFER_HOME="/cvmfs/restricted.computecanada.ca/easybuild/software/2023/x86-64-v3/Core/freesurfer/8.0.0-1"
DEFAULT_FSLDIR="/cvmfs/soft.computecanada.ca/easybuild/software/2023/x86-64-v3/Core/fsl/6.0.7.18"
DEFAULT_SUBJECTS_DIR="$RESULTS_ROOT/freesurfer_subjects"

SUBJECTS_DIR="${SUBJECTS_DIR:-$DEFAULT_SUBJECTS_DIR}"
FREESURFER_LOG_ROOT="${FREESURFER_LOG_ROOT:-$RESULTS_ROOT/freesurfer_logs}"
DK_ATLAS_HIGHRES_ROOT="${DK_ATLAS_HIGHRES_ROOT:-$RESULTS_ROOT/dk_atlas_highres}"
DK_ATLAS_FUNC_ROOT="${DK_ATLAS_FUNC_ROOT:-$RESULTS_ROOT/dk_atlas_func_space}"
BOLD_RESULTS_ROOT="${BOLD_RESULTS_ROOT:-$RESULTS_ROOT/bold_timeseries}"
QC_ROOT="${QC_ROOT:-$RESULTS_ROOT/qc}"
ROI_CONFIG="${ROI_CONFIG:-$CONFIG_ROOT/dk_roi_targets.json}"

log() {
  printf '[%s] %s\n' "$(date '+%F %T')" "$*"
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

normalize_subjects_dir() {
  local desired_subjects_dir="$DEFAULT_SUBJECTS_DIR"
  local current_subjects_dir="${SUBJECTS_DIR:-}"
  local reserved_subjects_dir=""
  local candidate=""

  for candidate in \
    "$DEFAULT_FREESURFER_HOME/subjects" \
    "${FREESURFER_HOME:-}/subjects" \
    "${EBROOTFREESURFER:-}/subjects"; do
    [[ -n "$candidate" && "$candidate" != "/subjects" ]] || continue
    if [[ "$current_subjects_dir" == "$candidate" ]]; then
      reserved_subjects_dir="$candidate"
      break
    fi
  done

  if [[ -z "$current_subjects_dir" || -n "$reserved_subjects_dir" ]]; then
    SUBJECTS_DIR="$desired_subjects_dir"
  else
    SUBJECTS_DIR="$current_subjects_dir"
  fi

  export SUBJECTS_DIR
}

normalize_subjects_dir

add_path_once() {
  local candidate="$1"
  [[ -d "$candidate" ]] || return 0

  case ":$PATH:" in
    *":$candidate:"*)
      ;;
    *)
      export PATH="$candidate:$PATH"
      ;;
  esac
}

initialize_module_command() {
  if command -v module >/dev/null 2>&1; then
    return 0
  fi

  [[ -f /etc/profile ]] && source /etc/profile >/dev/null 2>&1 || true
  if ! command -v module >/dev/null 2>&1 && [[ -f /etc/profile.d/modules.sh ]]; then
    source /etc/profile.d/modules.sh >/dev/null 2>&1 || true
  fi
  if ! command -v module >/dev/null 2>&1 && [[ -f /usr/share/Modules/init/bash ]]; then
    source /usr/share/Modules/init/bash >/dev/null 2>&1 || true
  fi

  command -v module >/dev/null 2>&1
}

initialize_python_stack() {
  if command -v python3 >/dev/null 2>&1 && python3 -c 'import nibabel, numpy, pandas' >/dev/null 2>&1; then
    return 0
  fi

  if initialize_module_command; then
    module load StdEnv/2023 >/dev/null 2>&1 || true
    module load python/3.11 >/dev/null 2>&1 || true
    module load scipy-stack/2024b >/dev/null 2>&1 || true
    module load nibabel/5.2.0 >/dev/null 2>&1 || true
  fi
}

initialize_fsl_tools() {
  if command -v flirt >/dev/null 2>&1 && command -v fslmaths >/dev/null 2>&1 && command -v fslmeants >/dev/null 2>&1; then
    return 0
  fi

  if initialize_module_command; then
    module load StdEnv/2023 >/dev/null 2>&1 || true
    module load fsl >/dev/null 2>&1 || true
  fi

  if [[ -z "${FSLDIR:-}" && -d "$DEFAULT_FSLDIR" ]]; then
    export FSLDIR="$DEFAULT_FSLDIR"
  fi

  if [[ -n "${FSLDIR:-}" ]]; then
    add_path_once "$FSLDIR/share/fsl/bin"
    add_path_once "$FSLDIR/bin"
    export FSLOUTPUTTYPE="${FSLOUTPUTTYPE:-NIFTI_GZ}"
  fi
}

initialize_freesurfer_tools() {
  if [[ -z "${FREESURFER_HOME:-}" && -d "$DEFAULT_FREESURFER_HOME" ]]; then
    export FREESURFER_HOME="$DEFAULT_FREESURFER_HOME"
  fi

  if initialize_module_command; then
    module load StdEnv/2023 >/dev/null 2>&1 || true
    module load freesurfer/8.0.0-1 >/dev/null 2>&1 || true
  fi

  if [[ -z "${FREESURFER_HOME:-}" && -d "$DEFAULT_FREESURFER_HOME" ]]; then
    export FREESURFER_HOME="$DEFAULT_FREESURFER_HOME"
  fi
  if [[ -n "${FREESURFER_HOME:-}" ]]; then
    add_path_once "$FREESURFER_HOME/bin"
  fi

  normalize_subjects_dir
}

initialize_freesurfer_env() {
  [[ -n "${FREESURFER_HOME:-}" ]] || return 0
  [[ -f "${FREESURFER_HOME}/FreeSurferEnv.sh" ]] || return 0

  local desired_subjects_dir="${SUBJECTS_DIR:-$DEFAULT_SUBJECTS_DIR}"

  if [[ -n "${FS_LICENSE:-}" ]]; then
    local fs_license_entry
    IFS=':' read -r -a fs_license_parts <<< "${FS_LICENSE}"
    for fs_license_entry in "${fs_license_parts[@]}"; do
      if [[ -f "$fs_license_entry" ]]; then
        export FS_LICENSE="$fs_license_entry"
        break
      fi
    done
  fi

  if [[ -z "${FS_LICENSE:-}" && -f "${HOME}/.licenses/freesurfer.lic" ]]; then
    export FS_LICENSE="${HOME}/.licenses/freesurfer.lic"
  fi

  export NO_FSFAST=1
  export FS_FREESURFERENV_NO_OUTPUT=1

  local restore_nounset=0
  case "$-" in
    *u*)
      restore_nounset=1
      set +u
      ;;
  esac

  # shellcheck disable=SC1090
  source "${FREESURFER_HOME}/FreeSurferEnv.sh"

  if [[ $restore_nounset -eq 1 ]]; then
    set -u
  fi

  SUBJECTS_DIR="$desired_subjects_dir"
  normalize_subjects_dir
}

initialize_fir_runtime() {
  initialize_python_stack
  initialize_fsl_tools
  initialize_freesurfer_tools
  initialize_freesurfer_env
}

ensure_base_directories() {
  mkdir -p \
    "$CONFIG_ROOT" \
    "$RESULTS_ROOT" \
    "$SUBJECTS_DIR" \
    "$FREESURFER_LOG_ROOT" \
    "$DK_ATLAS_HIGHRES_ROOT" \
    "$DK_ATLAS_FUNC_ROOT" \
    "$BOLD_RESULTS_ROOT" \
    "$QC_ROOT"
}

subject_directories() {
  [[ -d "$FMRI_ROOT" ]] || return 0
  find "$FMRI_ROOT" -maxdepth 1 -mindepth 1 -type d -name 'sub-*' | sort
}

session_directories() {
  local subject="$1"
  local subject_root="$FMRI_ROOT/$subject"
  [[ -d "$subject_root" ]] || return 0
  find "$subject_root" -maxdepth 1 -mindepth 1 -type d -name 'ses-*' | sort
}

subject_selected() {
  local target="$1"
  shift || true
  [[ $# -eq 0 ]] && return 0
  local subject
  for subject in "$@"; do
    [[ "$subject" == "$target" ]] && return 0
  done
  return 1
}

session_selected() {
  local target="$1"
  shift || true
  [[ $# -eq 0 ]] && return 0
  local session
  for session in "$@"; do
    [[ "$session" == "$target" ]] && return 0
  done
  return 1
}

run_selected() {
  local target="$1"
  shift || true
  [[ $# -eq 0 ]] && return 0
  local run_name
  for run_name in "$@"; do
    [[ "$run_name" == "$target" ]] && return 0
  done
  return 1
}

pick_t1_for_subject() {
  local subject="$1"
  local session
  local extension
  local t1_path

  for session in ses-1 ses-2; do
    for extension in .nii.gz .nii; do
      t1_path="$FMRI_ROOT/$subject/$session/anat/${subject}_${session}_T1w${extension}"
      if [[ -f "$t1_path" ]]; then
        printf '%s|%s\n' "$session" "$t1_path"
        return 0
      fi
    done
  done

  return 1
}

strip_nii_extension() {
  local path="$1"
  local basename_only

  basename_only="$(basename "$path")"
  basename_only="${basename_only%.nii.gz}"
  basename_only="${basename_only%.nii}"
  printf '%s\n' "$basename_only"
}

derive_reg_run_name() {
  local run_name="$1"

  case "$run_name" in
    *_smoothed_reg_2mm)
      printf '%s\n' "${run_name%_smoothed_reg_2mm}"
      ;;
    *_reg_2mm)
      printf '%s\n' "${run_name%_reg_2mm}"
      ;;
    *)
      printf '%s\n' "$run_name"
      ;;
  esac
}

list_func_runs() {
  local subject="$1"
  local session="$2"
  local func_root="$FMRI_ROOT/$subject/$session/func"

  [[ -d "$func_root" ]] || return 0

  find "$func_root" -maxdepth 1 -type f \
    \( -name '*_bold*_reg_2mm.nii.gz' -o -name '*_bold*_reg_2mm.nii' \) \
    | sort
}

is_up_to_date() {
  local output="$1"
  shift

  [[ -f "$output" ]] || return 1

  local input
  for input in "$@"; do
    [[ -e "$input" ]] || return 1
    [[ "$output" -nt "$input" ]] || return 1
  done

  return 0
}
