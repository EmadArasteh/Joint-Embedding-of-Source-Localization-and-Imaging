#!/usr/bin/env bash
# Run FreeSurfer recon-all for each subject, preferring ses-1 T1w and falling back to ses-2.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

subject_filters=()
force_rerun=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --subject)
      subject_filters+=("$2")
      shift 2
      ;;
    --force)
      force_rerun=1
      shift
      ;;
    *)
      die "Unknown argument for run_freesurfer_recon_all.sh: $1"
      ;;
  esac
done

ensure_base_directories
initialize_freesurfer_tools
initialize_freesurfer_env
[[ -d "$FMRI_ROOT" ]] || die "fMRI root directory does not exist: $FMRI_ROOT"
command -v recon-all >/dev/null 2>&1 || die "recon-all is not available on PATH"

t1_manifest="$QC_ROOT/freesurfer_t1_selection.tsv"
tmp_manifest="$(mktemp)"
printf 'subject\tselected_session\tt1_path\tstatus\n' > "$tmp_manifest"

had_error=0
processed_subject=0
completed_subjects=0

while IFS= read -r subject_path; do
  subject="$(basename "$subject_path")"
  subject_selected "$subject" "${subject_filters[@]}" || continue
  processed_subject=1

  if ! t1_info="$(pick_t1_for_subject "$subject")"; then
    log "Skipping $subject because no ses-1 or ses-2 T1w input was found."
    printf '%s\t%s\t%s\t%s\n' "$subject" "NA" "NA" "missing_t1" >> "$tmp_manifest"
    had_error=1
    continue
  fi

  selected_session="${t1_info%%|*}"
  t1_path="${t1_info#*|}"
  subject_dir="$SUBJECTS_DIR/$subject"
  done_marker="$subject_dir/scripts/recon-all.done"
  aparc_path="$subject_dir/mri/aparc+aseg.mgz"
  log_path="$FREESURFER_LOG_ROOT/${subject}.log"

  if [[ $force_rerun -eq 0 && -f "$done_marker" && -f "$aparc_path" ]]; then
    log "Skipping completed FreeSurfer subject $subject"
    printf '%s\t%s\t%s\t%s\n' "$subject" "$selected_session" "$t1_path" "already_complete" >> "$tmp_manifest"
    completed_subjects=$((completed_subjects + 1))
    continue
  fi

  recon_cmd=(recon-all -subject "$subject" -all)
  if [[ -n "${RECON_ALL_OPENMP:-}" ]]; then
    recon_cmd+=(-openmp "$RECON_ALL_OPENMP")
  fi

  if [[ ! -d "$subject_dir" ]]; then
    recon_cmd=(recon-all -subject "$subject" -i "$t1_path" -all)
    if [[ -n "${RECON_ALL_OPENMP:-}" ]]; then
      recon_cmd+=(-openmp "$RECON_ALL_OPENMP")
    fi
    log "Starting FreeSurfer for $subject using $selected_session"
  elif [[ -f "$subject_dir/mri/orig.mgz" ]]; then
    log "Resuming FreeSurfer for $subject"
  else
    log "Skipping $subject because $subject_dir exists without mri/orig.mgz; not modifying partial state."
    printf '%s\t%s\t%s\t%s\n' "$subject" "$selected_session" "$t1_path" "partial_subject_dir_requires_manual_review" >> "$tmp_manifest"
    had_error=1
    continue
  fi

  if SUBJECTS_DIR="$SUBJECTS_DIR" "${recon_cmd[@]}" 2>&1 | tee "$log_path"; then
    printf '%s\t%s\t%s\t%s\n' "$subject" "$selected_session" "$t1_path" "success" >> "$tmp_manifest"
    completed_subjects=$((completed_subjects + 1))
  else
    log "FreeSurfer failed for $subject. See $log_path"
    printf '%s\t%s\t%s\t%s\n' "$subject" "$selected_session" "$t1_path" "failed" >> "$tmp_manifest"
    had_error=1
  fi
done < <(subject_directories)

mv "$tmp_manifest" "$t1_manifest"

[[ $processed_subject -eq 1 ]] || die "No matching subject directories were found under $FMRI_ROOT"
[[ $completed_subjects -gt 0 ]] || die "FreeSurfer did not complete successfully for any requested subject. See $t1_manifest and $FREESURFER_LOG_ROOT"

if [[ $had_error -ne 0 ]]; then
  log "FreeSurfer processing finished with warnings. Some subjects failed or were skipped. See $t1_manifest and $FREESURFER_LOG_ROOT"
else
  log "FreeSurfer processing finished successfully for all requested subjects."
fi
