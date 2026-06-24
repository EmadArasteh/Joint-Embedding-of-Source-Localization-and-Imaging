#!/usr/bin/env bash
# Convert each subject's FreeSurfer aparc+aseg.mgz atlas into NIfTI format with mri_convert.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

subject_filters=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --subject)
      subject_filters+=("$2")
      shift 2
      ;;
    *)
      die "Unknown argument for convert_aparc_aseg_to_nifti.sh: $1"
      ;;
  esac
done

ensure_base_directories
initialize_freesurfer_tools
initialize_freesurfer_env
command -v mri_convert >/dev/null 2>&1 || die "mri_convert is not available on PATH"

manifest="$QC_ROOT/aparc_aseg_conversion.tsv"
tmp_manifest="$(mktemp)"
printf 'subject\tinput_mgz\toutput_nii_gz\tstatus\n' > "$tmp_manifest"

had_error=0
processed_subject=0
converted_subjects=0

while IFS= read -r subject_path; do
  subject="$(basename "$subject_path")"
  subject_selected "$subject" "${subject_filters[@]}" || continue
  processed_subject=1

  input_mgz="$SUBJECTS_DIR/$subject/mri/aparc+aseg.mgz"
  output_dir="$DK_ATLAS_HIGHRES_ROOT/$subject"
  output_nii="$output_dir/aparc+aseg.nii.gz"

  if [[ ! -f "$input_mgz" ]]; then
    log "Skipping $subject because $input_mgz does not exist."
    printf '%s\t%s\t%s\t%s\n' "$subject" "$input_mgz" "$output_nii" "missing_input" >> "$tmp_manifest"
    had_error=1
    continue
  fi

  mkdir -p "$output_dir"

  if is_up_to_date "$output_nii" "$input_mgz"; then
    log "Skipping atlas conversion for $subject because output is current."
    printf '%s\t%s\t%s\t%s\n' "$subject" "$input_mgz" "$output_nii" "already_current" >> "$tmp_manifest"
    converted_subjects=$((converted_subjects + 1))
    continue
  fi

  log "Converting $input_mgz to $output_nii"
  if SUBJECTS_DIR="$SUBJECTS_DIR" mri_convert "$input_mgz" "$output_nii"; then
    printf '%s\t%s\t%s\t%s\n' "$subject" "$input_mgz" "$output_nii" "success" >> "$tmp_manifest"
    converted_subjects=$((converted_subjects + 1))
  else
    log "mri_convert failed for $subject"
    printf '%s\t%s\t%s\t%s\n' "$subject" "$input_mgz" "$output_nii" "failed" >> "$tmp_manifest"
    had_error=1
  fi
done < <(subject_directories)

mv "$tmp_manifest" "$manifest"

[[ $processed_subject -eq 1 ]] || die "No matching subject directories were found under $FMRI_ROOT"
[[ $converted_subjects -gt 0 ]] || die "No aparc+aseg atlases were converted or already available for the requested subjects. See $manifest"

if [[ $had_error -ne 0 ]]; then
  log "Atlas conversion finished with warnings. Some subjects were skipped or failed. See $manifest"
else
  log "Atlas conversion finished successfully for all requested subjects."
fi
